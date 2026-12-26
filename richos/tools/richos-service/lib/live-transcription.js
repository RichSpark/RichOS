import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { setTimeout as delay } from 'node:timers/promises';
import { Worker } from 'node:worker_threads';
import { ffmpegBin, resolveModel, whisperArgs } from './config.js';
import { CHANNEL_FILES, cutSpan, listAudioParts, normalizeSession, stereoNormalizationArgs } from './normalize.js';
import { log } from './log.js';
import { checkToolchain, transcribeChannel, transcribeSession } from './transcribe.js';
import { privateDirectory, privateFile, withPrivateOutputs, writePrivateFile } from './private-files.js';

const SOURCE = 'desktop-companion-macos';
const AUDIO = 'audio-part-00.wav';
const HEADER_BYTES = 44;
const FRAME_BYTES = 4;
const CORE_SECONDS = 24;
const CUT_SEARCH_SECONDS = 3;
const MAX_WINDOW_SECONDS = 120;
const CHECKPOINTS = '.live-transcription';
const NORMALIZED_AUDIO = 'normalized-audio';
// What a stored recording keeps of its verified checkpoints once its WAV is gone (`sealLiveCheckpoints`).
const SEALED = 'sealed.json';
const NORMALIZATION_RECEIPT = 'source.json';
const NORMALIZE_BLOCK_FRAMES = 256 * 1024;

function readHeader(fd) {
  // The native WavWriter uses this fixed PCM layout. The data length is rewritten on
  // each flush, so bytes still being appended beyond that length are left for a later pass.
  const header = Buffer.alloc(HEADER_BYTES);
  if (fs.readSync(fd, header, 0, header.length, 0) !== header.length
    || header.toString('ascii', 0, 4) !== 'RIFF'
    || header.toString('ascii', 8, 16) !== 'WAVEfmt '
    || header.readUInt32LE(16) !== 16
    || header.readUInt16LE(20) !== 1
    || header.readUInt16LE(22) !== 2
    || header.readUInt16LE(32) !== FRAME_BYTES
    || header.readUInt16LE(34) !== 16
    || header.toString('ascii', 36, 40) !== 'data') {
    throw new Error('unsupported native WAV layout');
  }
  const rate = header.readUInt32LE(24);
  const bytes = header.readUInt32LE(40);
  if (rate < 8_000 || rate > 192_000 || header.readUInt32LE(28) !== rate * FRAME_BYTES
    || bytes % FRAME_BYTES !== 0 || bytes + HEADER_BYTES > fs.fstatSync(fd).size) {
    throw new Error('invalid native WAV length or sample rate');
  }
  return { header, rate, frames: bytes / FRAME_BYTES };
}

function readPcm(fd, from, to) {
  const pcm = Buffer.allocUnsafe((to - from) * FRAME_BYTES);
  let read = 0;
  while (read < pcm.length) {
    const n = fs.readSync(fd, pcm, read, pcm.length - read, HEADER_BYTES + from * FRAME_BYTES + read);
    if (n === 0) throw new Error('native audio changed while reading a chunk');
    read += n;
  }
  return pcm;
}

function readWindow(fd, header, from, to) {
  const pcm = readPcm(fd, from, to);
  const wav = Buffer.from(header);
  wav.writeUInt32LE(HEADER_BYTES - 8 + pcm.length, 4);
  wav.writeUInt32LE(pcm.length, 40);
  return Buffer.concat([wav, pcm]);
}

function cutNear(fd, nominal, rate) {
  const radius = CUT_SEARCH_SECONDS * rate;
  const start = nominal - radius;
  const pcm = readPcm(fd, start, nominal + radius);
  const block = Math.round(rate / 50);
  const margin = block * 4;
  let best = null;
  let bestDistance = Infinity;
  let quietStart = 0;
  for (let frame = 0; frame + block <= radius * 2; frame += block) {
    let left = 0;
    let right = 0;
    for (let i = frame * FRAME_BYTES; i < (frame + block) * FRAME_BYTES; i += FRAME_BYTES) {
      left += pcm.readInt16LE(i) ** 2;
      right += pcm.readInt16LE(i + 2) ** 2;
    }
    // A cut needs quiet on both sides and on both channels.
    const end = frame + block;
    if (Math.max(left, right) > block * 64 ** 2) {
      quietStart = end;
    } else if (end - quietStart >= margin * 2) {
      const candidate = Math.max(start + quietStart + margin, Math.min(nominal, start + end - margin));
      const distance = Math.abs(candidate - nominal);
      if (distance < bestDistance) {
        best = candidate;
        bestDistance = distance;
      }
    }
  }
  return best;
}

function scanForQuietCut(fd, nominal, available, rate) {
  const radius = CUT_SEARCH_SECONDS * rate;
  for (; nominal + radius <= available; nominal += radius) {
    const cut = cutNear(fd, nominal, rate);
    if (cut !== null) return { cut, next: nominal };
  }
  return { cut: null, next: nominal };
}

// Whisper can start its first segment at zero even when the channel was quiet
// for seconds. Find the first sustained audible block on that channel.
function firstAudibleMs(wav, channelOffset, rate) {
  const block = Math.round(rate / 50);
  const bytes = block * FRAME_BYTES;
  let previousAudible = false;
  for (let from = HEADER_BYTES; from + bytes <= wav.length; from += bytes) {
    let power = 0;
    for (let i = from + channelOffset; i < from + bytes; i += FRAME_BYTES) {
      power += wav.readInt16LE(i) ** 2;
    }
    const audible = power > block * 64 ** 2;
    if (audible && previousAudible) return (from - HEADER_BYTES - bytes) * 1_000 / (rate * FRAME_BYTES);
    previousAudible = audible;
  }
  return null;
}

function absoluteSegments(segments, from, to, rate, firstAudible) {
  const offset = from * 1_000 / rate;
  const limit = to * 1_000 / rate;
  return segments.map((segment) => {
    const startMs = Math.max(offset, Math.min(limit, segment.startMs + offset));
    const endMs = Math.max(startMs, Math.min(limit, segment.endMs + offset));
    const result = { ...segment, startMs, endMs };
    if (firstAudible !== null) {
      const audibleStartMs = firstAudible + offset;
      if (startMs + 1_000 <= audibleStartMs && audibleStartMs < endMs) {
        // Use the measured onset for display and keep Whisper's original times
        // for the existing transcription guards.
        result.displayStartMs = audibleStartMs;
      }
    }
    if (segment.wordTimesMs) {
      result.wordTimesMs = segment.wordTimesMs.map((ms) => ms + offset).filter((ms) => ms >= offset && ms <= limit);
    }
    return result;
  });
}

function decodeWindow(cache, wav, options, knownToolchain) {
  let me = false;
  let others = false;
  for (let i = HEADER_BYTES; i < wav.length && !(me && others); i += FRAME_BYTES) {
    me ||= wav.readInt16LE(i) !== 0;
    others ||= wav.readInt16LE(i + 2) !== 0;
  }
  const toolchain = knownToolchain ?? checkToolchain(resolveModel(options.model), options.model);
  const result = { me: [], others: [], toolchain, skippedSilentChannels: Number(!me) + Number(!others) };
  // Only digital zero is safe to skip. Keep even the quietest nonzero audio.
  if (!me && !others) return result;
  const work = fs.mkdtempSync(path.join(cache, 'decode-'));
  try {
    writePrivateFile(path.join(work, AUDIO), wav, work);
    const channels = normalizeSession(work);
    for (const speaker of ['me', 'others']) {
      if (speaker === 'me' ? !me : !others) continue;
      const decoded = transcribeChannel(channels[speaker], speaker, {
        ...options, outDir: work, timeoutMs: 90_000, quiet: true,
      });
      if (decoded.toolchain?.provenance !== toolchain.provenance) {
        throw new Error('native decoder changed while transcribing a chunk');
      }
      result[speaker] = decoded.segments;
    }
    return result;
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

// The normalizer has already created the two 16 kHz files at close. Recover a
// long uninterrupted stretch from those files without allocating its raw WAV.
export function decodeLongWindow(cache, channels, fromMs, toMs, options) {
  const work = fs.mkdtempSync(path.join(cache, 'decode-'));
  try {
    const span = { startMs: fromMs, endMs: toMs };
    const clips = Object.fromEntries(['me', 'others'].map((speaker) => [
      speaker, cutSpan(channels[speaker], span, path.join(work, `${speaker}-gap.wav`), { padSec: 0 }),
    ]));
    return transcribeSession(clips, { ...options, outDir: work, quiet: true });
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

function validCheckpointRows(rows, fromMs, toMs) {
  const inWindow = (time) => Number.isFinite(time) && time >= fromMs && time <= toMs;
  return Array.isArray(rows) && rows.every((row) => row && typeof row.text === 'string'
    && inWindow(row.startMs) && inWindow(row.endMs) && row.startMs <= row.endMs
    && (row.displayStartMs === undefined
      || (inWindow(row.displayStartMs) && row.startMs <= row.displayStartMs && row.displayStartMs <= row.endMs))
    && (row.wordTimesMs === undefined || (Array.isArray(row.wordTimesMs) && row.wordTimesMs.every(inWindow))));
}

function readCheckpoint(file, key, fromMs, toMs) {
  try {
    const value = JSON.parse(fs.readFileSync(privateFile(file), 'utf8'));
    if (value?.key === key && validCheckpointRows(value.me, fromMs, toMs)
      && validCheckpointRows(value.others, fromMs, toMs)) return value;
  } catch (error) {
    if (!(error instanceof SyntaxError) && error.code !== 'ENOENT') throw error;
  }
  return null;
}

/** The decoder settings a checkpoint was made with: the model, its arguments and the toolchain. */
function decoderSettings(options, toolchain) {
  return [options.model, whisperArgs(options), toolchain.provenance];
}

function readerSettings(options, knownToolchain) {
  return decoderSettings(options, knownToolchain ?? checkToolchain(resolveModel(options.model), options.model));
}

function checkpointKey(wav, from, to, settings) {
  return createHash('sha256')
    .update(JSON.stringify([5, from, to, ...settings]))
    .update(wav)
    .digest('hex');
}

/**
 * Decode contiguous windows ending at quiet points in the durable audio.
 * Keep listening across a nominal boundary when speech is still in progress.
 */
export function advanceLiveTranscription(dir, options, {
  closed = false, cursor = 0, scanFrom, decode = decodeWindow, recover,
  recorderIsRunning = () => true,
  toolchain = checkToolchain(resolveModel(options.model), options.model),
} = {}) {
  const cache = privateDirectory(path.join(dir, CHECKPOINTS), dir);
  const fd = fs.openSync(privateFile(path.join(dir, AUDIO), dir), 'r');
  try {
    const { header, frames, rate } = readHeader(fd);
    const output = { me: [], others: [], model: options.model, toolchain, whisper: toolchain.provenance };
    let reused = 0;
    let decoded = 0;
    let skippedSilentChannels = 0;
    let longWindows = 0;
    while (cursor < frames && recorderIsRunning()) {
      const boundary = scanForQuietCut(fd, scanFrom ?? cursor + CORE_SECONDS * rate, frames, rate);
      const to = boundary.cut ?? (closed ? frames : null);
      scanFrom = boundary.next;
      if (to === null) break;
      if (to - cursor > MAX_WINDOW_SECONDS * rate) {
        // Resume after a genuinely quiet point. The closed pass alone recovers
        // the uncheckpointed stretch, so live work never cuts through speech.
        if (closed) {
          if (!recover) throw new Error('no quiet meeting boundary within two minutes');
          const segments = recover(cache, cursor * 1_000 / rate, to * 1_000 / rate, options);
          if (segments.toolchain?.provenance !== toolchain.provenance) {
            throw new Error('native decoder changed while recovering a long chunk');
          }
          output.me.push(...absoluteSegments(segments.me, cursor, to, rate, null));
          output.others.push(...absoluteSegments(segments.others, cursor, to, rate, null));
        }
        longWindows += 1;
        cursor = to;
        scanFrom = undefined;
        continue;
      }
      const wav = readWindow(fd, header, cursor, to);
      const settings = decoderSettings(options, toolchain);
      const key = checkpointKey(wav, cursor, to, settings);
      const file = path.join(cache, `${cursor}.json`);
      let result = readCheckpoint(file, key, cursor * 1_000 / rate, to * 1_000 / rate);
      if (result) {
        reused += 1;
      } else {
        // A busy machine can lose one decoder process. Retry that same immutable
        // window once, before advancing the cursor or publishing any passages.
        // Leave a stopped recorder to the final pass. Never retry validation errors.
        let segments;
        try {
          segments = decode(cache, wav, options, toolchain);
        } catch (error) {
          const transient = error.code === 'ETIMEDOUT' || error.code === 'EAGAIN' || error.signal || Number.isInteger(error.status);
          if (closed || !transient || !recorderIsRunning()) throw error;
          log.warn('live transcription retrying one window', {
            timeout: error.code === 'ETIMEDOUT', status: error.status, signal: error.signal,
          });
          segments = decode(cache, wav, options, toolchain);
        }
        if (segments.toolchain?.provenance !== toolchain.provenance) {
          throw new Error('native decoder changed while transcribing a chunk');
        }
        result = {
          key,
          // Named beside the key so the recording's stored copy can keep this checkpoint verified.
          settings,
          me: absoluteSegments(segments.me, cursor, to, rate, firstAudibleMs(wav, 0, rate)),
          others: absoluteSegments(segments.others, cursor, to, rate, firstAudibleMs(wav, 2, rate)),
        };
        withPrivateOutputs([file], ([temp]) => writePrivateFile(temp, JSON.stringify(result)));
        skippedSilentChannels += segments.skippedSilentChannels ?? 0;
        decoded += 1;
      }
      output.me.push(...result.me);
      output.others.push(...result.others);
      cursor = to;
      scanFrom = undefined;
    }
    return { asr: output, cursor, scanFrom, reused, decoded, skippedSilentChannels, longWindows };
  } finally {
    fs.closeSync(fd);
  }
}

export function supportsLiveTranscription(dir, record) {
  if (record?.capture?.source !== SOURCE) return false;
  const parts = listAudioParts(dir);
  return parts.length === 1 && parts[0] === AUDIO;
}

export function recorderIsRunning(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

function fileIdentity(stat) {
  return [stat.dev, stat.ino, stat.size, stat.mtimeNs, stat.ctimeNs].join(':');
}

function identifyFile(file) {
  return fileIdentity(fs.statSync(file, { bigint: true }));
}

// Native capture appends PCM and only rewrites the RIFF header. Give the existing
// normalizer the flushed samples in order, with one resampler for the whole call.
export async function prepareLiveNormalization(dir, isRecording, signal) {
  const audio = privateFile(path.join(dir, AUDIO), dir);
  const fd = fs.openSync(audio, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
  let work;
  let child;
  let stopped;
  try {
    const { rate } = readHeader(fd);
    const ffmpeg = ffmpegBin();
    const converter = identifyFile(ffmpeg);
    const cache = privateDirectory(path.join(dir, CHECKPOINTS), dir);
    work = fs.mkdtempSync(path.join(cache, 'decode-'));
    const outputs = Object.values(CHANNEL_FILES).map((name) => path.join(work, name));
    child = spawn(ffmpeg, stereoNormalizationArgs(
      ['-f', 's16le', '-ar', String(rate), '-ac', '2', '-i', 'pipe:0'], ...outputs,
    ), { stdio: ['pipe', 'ignore', 'ignore'] });
    stopped = new Promise((resolve) => {
      child.once('error', () => resolve(false));
      child.once('close', (code) => resolve(code === 0));
    });
    let source;
    async function* flushedAudio() {
      let cursor = 0;
      for (;;) {
        signal.throwIfAborted();
        const running = isRecording();
        const header = readHeader(fd);
        if (header.rate !== rate || header.frames < cursor) throw new Error('native audio changed while normalizing');
        while (cursor < header.frames) {
          const to = Math.min(cursor + NORMALIZE_BLOCK_FRAMES, header.frames);
          yield readPcm(fd, cursor, to);
          cursor = to;
        }
        if (!running) {
          const stat = fs.fstatSync(fd, { bigint: true });
          if (stat.size !== BigInt(HEADER_BYTES + cursor * FRAME_BYTES)) {
            throw new Error('native audio was not fully flushed');
          }
          source = fileIdentity(stat);
          return;
        }
        await delay(500, undefined, { signal });
      }
    }
    await pipeline(Readable.from(flushedAudio()), child.stdin, { signal });
    if (!(await stopped)) throw new Error('the live audio converter failed');
    const record = JSON.parse(fs.readFileSync(privateFile(path.join(dir, 'session.json'), dir), 'utf8'));
    if (record.status !== 'closed' || !supportsLiveTranscription(dir, record)
      || source !== identifyFile(audio) || converter !== identifyFile(ffmpegBin())) return;
    const tracks = outputs.map((file) => identifyFile(privateFile(file, work)));
    const readyAt = Date.now();
    writePrivateFile(path.join(work, NORMALIZATION_RECEIPT), JSON.stringify({ source, converter, tracks, readyAt }), work);
    fs.renameSync(work, path.join(cache, NORMALIZED_AUDIO));
  } finally {
    fs.closeSync(fd);
    if (child && child.exitCode === null && child.signalCode === null) {
      child.kill();
      await stopped;
    }
    if (work) fs.rmSync(work, { recursive: true, force: true });
  }
}

/** Consume only a complete conversion of this closed native recording. */
export function takeLiveNormalization(dir) {
  const prepared = path.join(dir, CHECKPOINTS, NORMALIZED_AUDIO);
  const names = Object.values(CHANNEL_FILES);
  let cache;
  try {
    if (!fs.lstatSync(prepared, { throwIfNoEntry: false })?.isDirectory()) return null;
    cache = privateDirectory(prepared, dir);
    const { source, converter, tracks, readyAt } = JSON.parse(fs.readFileSync(
      privateFile(path.join(cache, NORMALIZATION_RECEIPT), dir), 'utf8',
    ));
    const files = names.map((name) => privateFile(path.join(cache, name), dir));
    if (source !== identifyFile(privateFile(path.join(dir, AUDIO), dir)) || converter !== identifyFile(ffmpegBin())
      || !files.every((file, index) => identifyFile(file) === tracks?.[index])) return null;
    const outputs = names.map((name) => privateFile(path.join(dir, name), dir));
    withPrivateOutputs(outputs, (staging) => {
      for (const [index, file] of files.entries()) fs.renameSync(file, staging[index]);
    });
    return { me: outputs[0], others: outputs[1], parts: [AUDIO], stereo: true, ffmpeg: null, readyAt };
  } catch {
    return null;
  } finally {
    if (cache) {
      try {
        for (const name of [...names, NORMALIZATION_RECEIPT]) fs.rmSync(path.join(cache, name), { force: true });
        fs.rmdirSync(cache);
      } catch {
        // The retained recording can still be processed.
      }
    }
  }
}

/** Remove staging left by a worker terminated before its cleanup could run. */
export function removeLiveTranscriptionScratch(dir, { keepPrepared = false } = {}) {
  const candidate = path.join(dir, CHECKPOINTS);
  if (!fs.lstatSync(candidate, { throwIfNoEntry: false })) return;
  const cache = privateDirectory(candidate, dir);
  for (const entry of fs.readdirSync(cache, { withFileTypes: true })) {
    if (entry.isDirectory() && (/^(?:decode-|\.richos-output-)[a-zA-Z0-9]{6}$/.test(entry.name)
      || (entry.name === NORMALIZED_AUDIO && !keepPrepared))) {
      fs.rmSync(path.join(cache, entry.name), { recursive: true, force: true });
    }
  }
}

// The checkpoints saved beside a recording's WAV. Each is verified against the WAV's own bytes
// and a reader's decoder settings; where a window ends is found in the audio itself.
function wavCheckpoints(dir, fd, { header, frames, rate }, settingsOf) {
  const candidate = path.join(dir, CHECKPOINTS);
  if (!fs.lstatSync(candidate, { throwIfNoEntry: false })) return null;
  const cache = privateDirectory(candidate, dir);
  const starts = fs.readdirSync(cache).filter(name => /^\d+\.json$/.test(name)).map(name => Number.parseInt(name, 10));
  const readWith = settingsOf();
  return {
    rate, frames, starts,
    end(start) {
      const bound = Math.min(frames, start + (MAX_WINDOW_SECONDS + CUT_SEARCH_SECONDS) * rate);
      return scanForQuietCut(fd, start + CORE_SECONDS * rate, bound, rate).cut;
    },
    rows(start, to, settings = readWith) {
      const wav = readWindow(fd, header, start, to);
      const saved = readCheckpoint(path.join(cache, `${start}.json`), checkpointKey(wav, start, to, settings),
        start * 1_000 / rate, to * 1_000 / rate);
      if (!saved) return null;
      return {
        me: firstAudibleMs(wav, 0, rate) === null ? [] : saved.me,
        others: firstAudibleMs(wav, 2, rate) === null ? [] : saved.others,
      };
    },
  };
}

/**
 * Before a processed recording's WAV is replaced by its stored copy (`audio-storage.js`), keep
 * every checkpoint that verifies against that WAV, with the window end and the per-channel
 * silence the WAV showed, so a rejoin reads the same passages afterwards. Each checkpoint is
 * verified with the decoder settings it names; one made before checkpoints named them, with
 * `options` (the settings this host reads with), when given. Returns the number kept, or null
 * when the recording has no checkpoints.
 */
export function sealLiveCheckpoints(dir, options, knownToolchain) {
  const candidate = path.join(dir, CHECKPOINTS);
  if (!fs.lstatSync(candidate, { throwIfNoEntry: false })) return null;
  const cache = privateDirectory(candidate, dir);
  const starts = fs.readdirSync(cache).filter(name => /^\d+\.json$/.test(name))
    .map(name => Number.parseInt(name, 10)).sort((a, b) => a - b);
  if (!starts.length) return null;
  const fd = fs.openSync(privateFile(path.join(dir, AUDIO), dir), 'r');
  try {
    const audio = readHeader(fd);
    const source = wavCheckpoints(dir, fd, audio, () => null);
    let hostSettings;
    const windows = [];
    for (const start of starts) {
      let named;
      try {
        named = JSON.parse(fs.readFileSync(privateFile(path.join(cache, `${start}.json`), dir), 'utf8'))?.settings;
      } catch (error) {
        if (!(error instanceof SyntaxError) && error.code !== 'ENOENT') throw error;
        continue;
      }
      let settings = Array.isArray(named) && named.length === 3 ? named : null;
      if (!settings && options) {
        hostSettings ??= readerSettings(options, knownToolchain);
        settings = hostSettings;
      }
      if (!settings) continue;
      const to = source.end(start);
      if (to === null || to - start > MAX_WINDOW_SECONDS * audio.rate) continue;
      const rows = source.rows(start, to, settings);
      if (rows) windows.push({ start, to, settings: JSON.stringify(settings), ...rows });
    }
    writePrivateFile(path.join(cache, SEALED),
      JSON.stringify({ version: 1, rate: audio.rate, frames: audio.frames, windows }), dir);
    return windows.length;
  } finally {
    fs.closeSync(fd);
  }
}

// A stored recording's checkpoints: what `sealLiveCheckpoints` verified against the WAV, offered
// only to a reader with the same decoder settings, as the WAV's checkpoint keys were.
function sealedCheckpoints(dir, options, knownToolchain) {
  const candidate = path.join(dir, CHECKPOINTS);
  if (!fs.lstatSync(candidate, { throwIfNoEntry: false })) return null;
  const sealed = storedJson(privateDirectory(candidate, dir), SEALED);
  const { rate, frames } = sealed ?? {};
  if (sealed?.version !== 1 || !Number.isSafeInteger(rate) || rate <= 0 || !Number.isSafeInteger(frames)
    || !Array.isArray(sealed.windows)) return null;
  const settings = sealed.windows.length ? JSON.stringify(readerSettings(options, knownToolchain)) : null;
  const windows = new Map(sealed.windows.filter(row => row && row.settings === settings
    && Number.isSafeInteger(row.start) && Number.isSafeInteger(row.to) && row.start < row.to
    && validCheckpointRows(row.me, row.start * 1_000 / rate, row.to * 1_000 / rate)
    && validCheckpointRows(row.others, row.start * 1_000 / rate, row.to * 1_000 / rate))
    .map(row => [row.start, row]));
  return {
    rate, frames, starts: [...windows.keys()],
    end: start => windows.get(start).to,
    rows: start => windows.get(start),
  };
}

// Keep each verified island. One damaged checkpoint must not hide a later decision.
// Frame intervals are half open. Never decode a hole older than the live minute.
function savedWindows(source, from, through) {
  if (!source) return [];
  const { rate } = source;
  const starts = source.starts
    .filter(start => start < through && start + MAX_WINDOW_SECONDS * rate > from)
    .sort((a, b) => a - b);
  const windows = [];
  for (const start of starts) {
    if (start < (windows.at(-1)?.to ?? 0)) continue;
    const to = source.end(start);
    if (to === null || to <= from || to > through || to - start > MAX_WINDOW_SECONDS * rate) continue;
    const saved = source.rows(start, to);
    if (!saved) continue;
    const { me, others } = saved;
    const begins = row => (row.displayStartMs ?? row.startMs) >= from * 1_000 / rate;
    // Never quote across the cutoff. Only the omitted utterance is missing.
    // Keep other complete passages, including an overlapping second speaker.
    let covered = Math.max(start, from);
    for (const row of [...me, ...others]) {
      if (!begins(row)) covered = Math.max(covered, Math.ceil(row.endMs * rate / 1_000));
    }
    windows.push({ audioStart: start, start: Math.min(covered, to), to, me: me.filter(begins), others: others.filter(begins) });
  }
  return windows;
}

function windowEvidence(parts, from, requested, rate) {
  const ms = frame => frame * 1_000 / rate;
  const gaps = [], passages = [];
  let cursor = from;
  for (const part of parts) {
    if (part.start > cursor) gaps.push([ms(cursor), ms(part.start)]);
    cursor = part.to;
    for (const [speaker, rows] of [['Me', part.me], ['Them', part.others]]) {
      for (const row of rows) passages.push({ speaker, atMs: row.displayStartMs ?? row.startMs, text: row.text });
    }
  }
  if (cursor < requested) gaps.push([ms(cursor), ms(requested)]);
  return { gaps, passages: passages.sort((a, b) => a.atMs - b.atMs) };
}

function storedJson(folder, name) {
  try {
    const file = privateFile(path.join(folder, name), folder);
    if (fs.statSync(file).size <= 16_000_000) return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch { /* Missing, unreadable or still being written. */ }
  return null;
}

// Only the desktop can grant earlier parts of this same occurrence. Keep each
// citation on its own recording clock. Coverage uses one elapsed timeline.
function earlierSegments(dir, grant, start, from, options, toolchain) {
  if (from >= start || ![grant?.entity, grant?.thread, grant?.event, grant?.first]
    .every(value => typeof value === 'string' && value.length)) return [];
  const zone = path.dirname(dir);
  const linked = (facts, name) => facts?.eventId === grant.event && (Array.isArray(grant.recordings)
    ? grant.recordings.includes(name)
    : facts.entity === grant.entity && facts.thread === grant.thread);
  const active = storedJson(dir, 'meeting.json');
  if (!linked(active, path.basename(dir)) || active.continues !== grant.first) return [];
  const parts = [];
  let preceding;
  for (const entry of fs.readdirSync(zone, { withFileTypes: true })) {
    if (!entry.isDirectory() || entry.name === path.basename(dir)) continue;
    const folder = path.join(zone, entry.name);
    const facts = storedJson(folder, 'meeting.json');
    if (!linked(facts, entry.name) || (entry.name === grant.first ? facts.continues != null : facts.continues !== grant.first)) continue;
    const record = storedJson(folder, 'session.json');
    if (record?.status !== 'closed') continue;
    const { startedAt, endedAt } = record;
    if (!Number.isSafeInteger(startedAt) || !Number.isSafeInteger(endedAt)
      || endedAt <= startedAt || startedAt >= start) continue;
    if (endedAt <= from) {
      // The request may start inside a break. Retain its clock, never its speech.
      if (!preceding || startedAt > preceding.startedAt) preceding = { recording: entry.name, startedAt };
      continue;
    }
    const lo = Math.max(0, from - startedAt), hi = Math.min(start, endedAt) - startedAt;
    const part = { recording: entry.name, startedAt, fromMs: lo, throughMs: hi, gaps: [[lo, hi]], passages: [] };
    // A rejoin can precede final notes. Reuse verified checkpoints without
    // launching another decoder or waiting for the previous notes worker.
    // A processed recording whose WAV was stored compressed reads the checkpoints kept for it.
    let fd;
    try {
      try {
        fd = fs.openSync(privateFile(path.join(folder, AUDIO), folder), 'r');
      } catch (error) {
        if (error.code !== 'ENOENT') throw error;
      }
      const audio = fd === undefined ? null : readHeader(fd);
      const source = audio ? wavCheckpoints(folder, fd, audio, () => readerSettings(options, toolchain))
        : sealedCheckpoints(folder, options, toolchain);
      if (audio || source) {
        const { rate, frames } = audio ?? source;
        const first = Math.ceil(lo * rate / 1000), last = Math.min(frames, Math.floor(hi * rate / 1000));
        Object.assign(part, windowEvidence(savedWindows(source, first, last), first, hi * rate / 1000, rate));
      }
    } catch { /* Keep missing intervals visible if a recording is unavailable. */ }
    finally { if (fd !== undefined) fs.closeSync(fd); }
    try { fillFinalPassages(folder, part); } catch { /* Final notes may still be in progress. */ }
    parts.push(part);
  }
  parts.sort((a, b) => a.startedAt - b.startedAt);
  if (preceding && (!parts.length || parts[0].startedAt > from)) {
    const boundary = from - preceding.startedAt;
    parts.unshift({ ...preceding, fromMs: boundary, throughMs: boundary, gaps: [], passages: [] });
  }
  return parts;
}

// A closed recording can have speech beyond its last checkpoint. Only fill
// holes with complete measured rows from the matching final transcript.
function fillFinalPassages(folder, part) {
  const transcript = privateFile(path.join(folder, 'transcript.md'), folder);
  if (!part.gaps.length || fs.statSync(transcript).size > 16_000_000) return;
  const text = fs.readFileSync(transcript, 'utf8');
  const timing = storedJson(folder, 'verification.json')?.passageTiming;
  if (timing?.transcriptSha256 !== createHash('sha256').update(text).digest('hex')) return;
  const lines = text.split('\n'), missing = part.gaps;
  for (const [line, pair] of Object.entries(timing.intervals)) {
    const [a, b] = pair;
    if (!Number.isSafeInteger(a) || !Number.isSafeInteger(b) || b <= a || a < part.fromMs || b > part.throughMs
      || !missing.some(([x, y]) => a < y && b > x)) continue;
    const row = /^\*\*\[[\d:]+\] (.*?):\*\* (.+)$/.exec(lines[Number(line) - 1]);
    if (!row) continue;
    part.passages.push({ speaker: row[1], atMs: a, text: row[2] });
    part.gaps = part.gaps.flatMap(([x, y]) => b <= x || a >= y ? [[x, y]] :
      [[x, Math.min(a, y)], [Math.max(b, x), y]].filter(([u, v]) => u < v));
  }
  part.passages.sort((a, b) => a.atMs - b.atMs);
}

function acrossRejoin(active, earlier, from) {
  if (!earlier.length) return active;
  const startedAt = earlier[0].startedAt, gaps = [], breaks = [], passages = [], segments = [];
  let cursor = Math.max(0, from - startedAt);
  for (const part of [...earlier, active]) {
    const offset = part.startedAt - startedAt;
    segments.push({ recording: part.recording, offsetMs: offset });
    if (offset + part.fromMs > cursor) {
      const gap = [cursor, offset + part.fromMs];
      gaps.push(gap);
      breaks.push(gap);
    }
    for (const [a, b] of part.gaps) gaps.push([offset + a, offset + b]);
    for (const row of part.passages) passages.push({ ...row, recording: part.recording });
    cursor = offset + part.throughMs;
  }
  return { ...active, startedAt, segments, gaps, breaks, passages, beforeRecording: from < startedAt,
    fromMs: Math.max(0, from - startedAt), throughMs: cursor };
}

// The desktop gives each request its own private directory. Publish only
// complete snapshots, including if the deadline stops the next decode.
export function liveProgressWriter(dir) {
  const file = path.join(dir, 'partial.json'), next = file + '.next';
  let published = false;
  return excerpt => {
    fs.writeFileSync(next, JSON.stringify(excerpt), { flag: 'wx', mode: 0o600 });
    if (published) {
      fs.renameSync(next, file);
    } else {
      // Preserve exclusive creation on the first write.
      try { fs.linkSync(next, file); } finally { fs.unlinkSync(next); }
      published = true;
    }
  };
}

export function recentLiveExcerpt(dir, options, at, decode = decodeWindow, knownToolchain, seconds = 60, onSaved, rejoin) {
  const record = JSON.parse(fs.readFileSync(privateFile(path.join(dir, 'session.json'), dir), 'utf8'));
  if (record.status !== 'open' || !supportsLiveTranscription(dir, record)
    || !Number.isSafeInteger(seconds) || seconds < 1 || !Number.isSafeInteger(at)
    || !Number.isSafeInteger(record.startedAt) || at <= record.startedAt) return null;
  const fd = fs.openSync(privateFile(path.join(dir, AUDIO), dir), 'r');
  try {
    const audio = readHeader(fd);
    const { header, frames, rate } = audio;
    const requested = Math.floor((at - record.startedAt) * rate / 1_000);
    const through = Math.min(frames, requested);
    const from = Math.max(0, requested - Math.min(seconds, 900) * rate);
    const ms = frame => frame * 1_000 / rate;
    const windows = through > from
      ? savedWindows(wavCheckpoints(dir, fd, audio, () => readerSettings(options, knownToolchain)), from, through) : [];
    const lower = at - Math.min(seconds, 900) * 1000;
    const previous = earlierSegments(dir, rejoin, record.startedAt, lower, options, knownToolchain);
    function result(parts) {
      return acrossRejoin({ recording: path.basename(dir), provisional: true, startedAt: record.startedAt,
        requestedSeconds: seconds, limited: seconds > 900, beforeRecording: seconds * rate > requested,
        fromMs: ms(from), throughMs: ms(requested), ...windowEvidence(parts, from, requested, rate) }, previous, lower);
    }
    let latest = result(windows);
    onSaved?.(latest);
    // Fill only within the live minute. Split at saved speech so a missing
    // earlier checkpoint can be read without replacing a verified decision.
    const missing = [];
    let tail = Math.max(from, requested - 60 * rate);
    for (const part of windows) {
      if (part.start <= tail) tail = Math.max(tail, part.to);
      else if (part.me.length || part.others.length) {
        // A cut through a saved utterance is still a gap. Do not decode
        // that fragment over another speaker in the same checkpoint.
        if (tail < part.audioStart) missing.push([tail, part.audioStart]);
        tail = part.to;
      }
    }
    if (tail < through) missing.push([tail, through]);

    // Spend the deadline on the newest speech first. Before starting a
    // slower recovery, leave the desktop everything already available.
    let parts = windows;
    for (const [start, to] of missing.reverse()) {
      const wav = readWindow(fd, header, start, to);
      const me = firstAudibleMs(wav, 0, rate), others = firstAudibleMs(wav, 2, rate);
      const part = { start, to, me: [], others: [] };
      if (me !== null || others !== null) {
        const work = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-excerpt-'));
        try {
          const decoded = decode(work, wav, options, knownToolchain);
          if (me !== null) part.me = absoluteSegments(decoded.me, start, to, rate, me);
          if (others !== null) part.others = absoluteSegments(decoded.others, start, to, rate, others);
        } catch {
          continue;
        } finally {
          fs.rmSync(work, { recursive: true, force: true });
        }
      }
      // A successful read may span saved silence. Keep it on failure.
      parts = parts.filter(w => w.start < start || w.to > to);
      parts.push(part);
      parts.sort((a, b) => a.start - b.start);
      latest = result(parts);
      onSaved?.(latest);
    }
    return latest;
  } finally {
    fs.closeSync(fd);
  }
}

export async function watchLiveTranscription(dir, options, recorderPid, onChunk) {
  let cursor = 0;
  let scanFrom;
  const toolchain = checkToolchain(resolveModel(options.model), options.model);
  const isRecording = () => recorderIsRunning(recorderPid);
  let normalizer;
  let preparing;
  try {
    while (isRecording()) {
      const record = JSON.parse(fs.readFileSync(privateFile(path.join(dir, 'session.json'), dir), 'utf8'));
      if (record.status !== 'open' || !supportsLiveTranscription(dir, record)) {
        if (record.status !== 'closed') normalizer?.postMessage('abort');
        break;
      }
      if (!preparing) {
        try {
          // Whisper decodes synchronously. Keep the PCM feed running while it decodes.
          normalizer = new Worker(new URL('./live-normalization-worker.js', import.meta.url), {
            workerData: { dir, recorderPid },
          });
          preparing = new Promise((resolve) => {
            normalizer.once('error', () => log.warn('live audio normalization could not finish; using the retained WAV'));
            normalizer.once('exit', resolve);
          });
        } catch {
          preparing = Promise.resolve();
          log.warn('live audio normalization could not start; using the retained WAV');
        }
      }
      const start = performance.now();
      const result = advanceLiveTranscription(dir, options, { cursor, scanFrom, toolchain, recorderIsRunning: isRecording });
      cursor = result.cursor;
      scanFrom = result.scanFrom;
      if (result.decoded || result.reused || result.longWindows) {
        onChunk({
          decoded: result.decoded, reused: result.reused, skippedSilentChannels: result.skippedSilentChannels,
          longWindows: result.longWindows,
          elapsedMs: Math.round(performance.now() - start),
        }, result.asr);
      }
      await delay(1_000);
    }
  } catch (error) {
    normalizer?.postMessage('abort');
    throw error;
  } finally {
    await preparing;
  }
}
