/**
 * RichOS local service — what a PROCESSED call keeps of its audio.
 *
 * The capture surfaces write uncompressed WAV on purpose (the Mac companion since 2026-08-24:
 * Core Audio has no native Opus encoder, and the old multi-part join only handled WebM), and the
 * pipeline adds two 16 kHz mono working copies beside it (`normalize.js#CHANNEL_FILES`). A
 * 53-minute call left 821 MB that way. Once the call's transcript is made (session.json
 * `pipeline.status` = ready and `transcript.md` present), none of those bytes are needed in that
 * shape, so each WAV part is replaced by ONE compressed copy and the working copies are removed:
 *
 *   audio-part-NN.wav  ->  audio-part-NN.m4a   (AAC-LC, the part's own channels and rate)
 *   me.wav, others.wav ->  removed             (any re-run makes them again from the parts)
 *
 * What still reads the audio afterwards keeps working from the compressed part: replaying the
 * quoted words (the app's `meetings/source.rs`, which plays `.m4a` as audio), re-transcription
 * (`normalizeSession` decodes any part format ffmpeg reads) and a rejoin's excerpt of an earlier
 * recording (`live-transcription.js#earlierSegments`): before the WAV goes, the live checkpoints
 * that verify against it are kept with what the WAV showed (`sealLiveCheckpoints`), so the excerpt
 * quotes the same passages afterwards.
 *
 * Why AAC in M4A and these settings (every one is set here, none left to the encoder's defaults):
 *   - M4A is the audio container the app's player already serves (`output.rs#kind_of`,
 *     `audio/mp4`) and WebKit and Core Audio decode; ffmpeg's native `aac` encoder is in every
 *     ffmpeg build, the one the app ships included. Opus would need WebM (shown as video) or Ogg
 *     (not served at all).
 *   - 48 kbit/s per channel: 96 kbit/s for the 2-channel contract, the bitrate the browser
 *     capture has recorded every call at since it shipped (`call-capture/constants.js`
 *     `audioBitsPerSecond`), the audio this pipeline already transcribes.
 *   - No mid/side, intensity stereo or noise substitution: the two channels are two different
 *     sides of the call (left = me, right = others), so each is coded on its own and never
 *     rebuilt from the other or from synthesized noise.
 *   - 12 kHz bandwidth: every speech sound, and above the 8 kHz the 16 kHz transcriber hears.
 *   - The index at the front of the file (`faststart`), so playback from the middle of a call
 *     starts without reading its end first.
 *
 * A part is replaced only after its copy decodes to the same length with the same channels and
 * rate; until then the WAV stays. Every removal is logged with its size.
 */

import fs from 'node:fs';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { ffmpegBin } from './config.js';
import { PIPELINE_STATUS } from './contract.js';
import { CHANNEL_FILES, listAudioParts, parseChannels } from './normalize.js';
import { sealLiveCheckpoints } from './live-transcription.js';
import { privateDirectory, privateFile, withPrivateOutputs } from './private-files.js';
import { log } from './log.js';

export const STORED_EXTENSION = 'm4a';
export const BITS_PER_CHANNEL = 48_000;
export const BANDWIDTH_HZ = 12_000;
/** How far the copy's decoded length may differ from the WAV's: under one 1024-sample AAC frame. */
export const LENGTH_TOLERANCE_SEC = 0.02;

/** ffmpeg's arguments for one part's stored copy. */
export function storageArgs(input, output, { rate, channels }) {
  return [
    '-y', '-v', 'error', '-nostdin',
    '-i', input,
    '-map', '0:a:0', '-vn',
    '-c:a', 'aac', '-profile:a', 'aac_low', '-aac_coder', 'twoloop',
    '-aac_ms', '0', '-aac_is', '0', '-aac_pns', '0',
    '-b:a', String(BITS_PER_CHANNEL * channels),
    '-ar', String(rate), '-ac', String(channels),
    '-cutoff', String(Math.min(BANDWIDTH_HZ, Math.floor(rate / 2))),
    '-movflags', '+faststart',
    '-f', 'ipod', output,
  ];
}

/** The sample rate on ffmpeg's `Audio:` banner line, or 0. */
export function parseSampleRate(ffmpegStderr) {
  const m = String(ffmpegStderr).match(/Audio:.*?,\s*(\d+)\s*Hz/i);
  return m ? Number(m[1]) : 0;
}

/** Channels and rate of the first audio stream, from ffmpeg's banner (ffprobe may be absent). */
export function audioFormat(file) {
  const res = spawnSync(ffmpegBin(), ['-hide_banner', '-nostdin', '-i', file], { encoding: 'utf8' });
  const banner = String(res.stderr || '');
  return { channels: parseChannels(banner), rate: parseSampleRate(banner) };
}

/** Seconds of audio a full decode produces; throws if any of it fails to decode. */
export function decodedSeconds(file) {
  const out = execFileSync(ffmpegBin(), [
    '-v', 'error', '-xerror', '-nostdin', '-nostats', '-progress', 'pipe:1',
    '-i', file, '-map', '0:a:0', '-f', 'null', '-',
  ],{ encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  const times = [...out.matchAll(/^out_time_us=(\d+)$/gm)];
  if (!times.length) throw new Error('audio storage: the decode reported no length');
  return Number(times.at(-1)[1]) / 1e6;
}

function readRecord(sessionDir) {
  try {
    return JSON.parse(fs.readFileSync(path.join(sessionDir, 'session.json'), 'utf8'));
  } catch {
    return null;
  }
}

const mb = (bytes) => `${(bytes / 1e6).toFixed(1)} MB`;

/**
 * Replace a processed session's WAV audio with its stored copy. Idempotent: a session with no
 * WAV left is untouched, and a session whose transcript is not made yet is refused.
 *
 * @param {string} sessionDir
 * @param {{model: string}} [decodeOptions] the decoder settings this host reads live checkpoints
 *   with, for checkpoints made before they named their own (`sealLiveCheckpoints`)
 * @param {{provenance: string}} [knownToolchain] those settings' toolchain, when already checked
 * @returns {{stored: boolean, reason?: string, kept?: string[], removed?: {file: string, bytes: number}[],
 *            bytesBefore?: number, bytesAfter?: number}}
 */
export function storeProcessedAudio(sessionDir, decodeOptions, knownToolchain) {
  const dir = privateDirectory(sessionDir);
  const record = readRecord(dir);
  const sessionId = record?.sessionId || path.basename(dir);
  if (record?.status !== 'closed' || record?.pipeline?.status !== PIPELINE_STATUS.ready
    || !fs.existsSync(path.join(dir, 'transcript.md'))) {
    return { stored: false, reason: 'the call is not processed yet' };
  }
  const wavParts = listAudioParts(dir).filter((f) => /\.wav$/i.test(f));
  const working = Object.values(CHANNEL_FILES).filter((f) => fs.existsSync(path.join(dir, f)));
  if (!wavParts.length && !working.length) return { stored: false, reason: 'already stored' };

  // A run of a native tool that was killed leaves its private staging folder behind
  // (`withPrivateOutputs`); in a processed session nothing is running, so any is garbage.
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.isDirectory() && entry.name.startsWith('.richos-output-')) {
      fs.rmSync(path.join(dir, entry.name), { recursive: true, force: true });
    }
  }
  if (wavParts.length) {
    const sealed = sealLiveCheckpoints(dir, decodeOptions, knownToolchain);
    if (sealed !== null) log.info(`${sessionId} — ${sealed} live checkpoint(s) kept for a rejoin before the WAV is stored`);
  }

  const kept = [];
  const removed = [];
  let bytesBefore = 0;
  let bytesAfter = 0;
  for (const part of wavParts) {
    const source = privateFile(path.join(dir, part), dir);
    const target = path.join(dir, part.replace(/\.wav$/i, `.${STORED_EXTENSION}`));
    const format = audioFormat(source);
    if (!format.channels || !format.rate) throw new Error(`audio storage: ${part} is not readable audio`);
    withPrivateOutputs([target], ([output]) => {
      execFileSync(ffmpegBin(), storageArgs(source, output, format));
      const copy = audioFormat(output);
      if (copy.channels !== format.channels || copy.rate !== format.rate) {
        throw new Error(`audio storage: the copy of ${part} changed its channels or rate`);
      }
      const want = decodedSeconds(source);
      const got = decodedSeconds(output);
      if (Math.abs(want - got) > LENGTH_TOLERANCE_SEC) {
        throw new Error(`audio storage: the copy of ${part} decodes to ${got} s, the original to ${want} s`);
      }
    });
    const size = fs.statSync(source).size;
    fs.rmSync(source);
    bytesBefore += size;
    bytesAfter += fs.statSync(target).size;
    kept.push(path.basename(target));
    removed.push({ file: part, bytes: size });
  }
  // Only once no WAV part is left: the working copies are derived from the parts.
  if (!listAudioParts(dir).some((f) => /\.wav$/i.test(f))) {
    for (const name of working) {
      const file = privateFile(path.join(dir, name), dir);
      const size = fs.statSync(file).size;
      fs.rmSync(file);
      bytesBefore += size;
      removed.push({ file: name, bytes: size });
    }
  }
  log.info(`${sessionId} — audio stored${kept.length ? ` as ${kept.join(', ')} (${mb(bytesAfter)})` : ''}; removed `
    + `${removed.map((r) => `${r.file} (${mb(r.bytes)})`).join(', ')}: the transcript is made and the stored `
    + 'copy serves playback and re-transcription');
  return { stored: true, kept, removed, bytesBefore, bytesAfter };
}
