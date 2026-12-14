// A processed call keeps one compressed copy of its audio (CEO, 2026-12-13: "once a WAV file is
// processed and no longer needed, that large file should be replaced with something that's
// sensible for storage"). Real ffmpeg, a few seconds of synthetic audio.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { audioFormat, decodedSeconds, LENGTH_TOLERANCE_SEC, storeProcessedAudio } from '../lib/audio-storage.js';
import { ffmpegBin } from '../lib/config.js';
import { measureSpanVolume, normalizeSession, SILENCE_MAX_DB } from '../lib/normalize.js';

const RATE = 48_000;
const SECONDS = 4;

/** Stereo 16-bit WAV: a tone on the left for the first half only, another on the right for the second half only. */
function callWav(file) {
  const frames = RATE * SECONDS;
  const pcm = Buffer.alloc(frames * 4);
  for (let i = 0; i < frames; i += 1) {
    const first = i < frames / 2;
    pcm.writeInt16LE(first ? Math.round(9_000 * Math.sin((2 * Math.PI * 440 * i) / RATE)) : 0, i * 4);
    pcm.writeInt16LE(first ? 0 : Math.round(9_000 * Math.sin((2 * Math.PI * 660 * i) / RATE)), i * 4 + 2);
  }
  const header = Buffer.alloc(44);
  header.write('RIFF', 0);
  header.writeUInt32LE(36 + pcm.length, 4);
  header.write('WAVEfmt ', 8);
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(2, 22);
  header.writeUInt32LE(RATE, 24);
  header.writeUInt32LE(RATE * 4, 28);
  header.writeUInt16LE(4, 32);
  header.writeUInt16LE(16, 34);
  header.write('data', 36);
  header.writeUInt32LE(pcm.length, 40);
  fs.writeFileSync(file, Buffer.concat([header, pcm]));
}

function session(t, pipelineStatus) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-store-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  callWav(path.join(dir, 'audio-part-00.wav'));
  // The pipeline's 16 kHz working copies, made the way the pipeline makes them.
  normalizeSession(dir, { workDir: dir });
  fs.writeFileSync(path.join(dir, 'session.json'), JSON.stringify({
    sessionId: 'store-fixture', status: 'closed', pipeline: { status: pipelineStatus },
    audio: { parts: [{ part: 0, file: 'audio-part-00.wav' }], bytesTotal: RATE * SECONDS * 4 + 44 },
  }));
  if (pipelineStatus === 'ready') fs.writeFileSync(path.join(dir, 'transcript.md'), '**[00:00] Me:** Hello.\n');
  return dir;
}

test('a processed call keeps one compressed copy, each side of the call on its own channel', (t) => {
  const dir = session(t, 'ready');
  const transcript = fs.readFileSync(path.join(dir, 'transcript.md'));
  const wavBytes = fs.statSync(path.join(dir, 'audio-part-00.wav')).size;
  fs.mkdirSync(path.join(dir, '.richos-output-killed'));
  fs.writeFileSync(path.join(dir, '.richos-output-killed', '0-audio-part-00.m4a'), 'half a file');

  const result = storeProcessedAudio(dir);
  assert.equal(result.stored, true);
  assert.deepEqual(result.kept, ['audio-part-00.m4a']);
  assert.deepEqual(result.removed.map((r) => r.file), ['audio-part-00.wav', 'me.wav', 'others.wav']);
  assert.deepEqual(fs.readdirSync(dir).sort(), ['audio-part-00.m4a', 'session.json', 'transcript.md']);
  assert.deepEqual(fs.readFileSync(path.join(dir, 'transcript.md')), transcript, 'the transcript is untouched');

  const stored = path.join(dir, 'audio-part-00.m4a');
  assert.ok(fs.statSync(stored).size < wavBytes / 10, 'the copy is a small fraction of the WAV');
  assert.deepEqual(audioFormat(stored), { channels: 2, rate: RATE });
  assert.ok(Math.abs(decodedSeconds(stored) - SECONDS) <= LENGTH_TOLERANCE_SEC);

  assert.deepEqual(storeProcessedAudio(dir), { stored: false, reason: 'already stored' });

  // Re-transcription's input is made again from the stored copy, and neither side carries the other.
  const again = normalizeSession(dir, { workDir: dir });
  assert.deepEqual(again.parts, ['audio-part-00.m4a']);
  assert.equal(again.stereo, true);
  const firstHalf = { startMs: 200, endMs: 1800 };
  const secondHalf = { startMs: 2200, endMs: 3800 };
  assert.ok(measureSpanVolume(again.me, firstHalf).maxDb > -20, 'my side is still there');
  assert.ok(measureSpanVolume(again.others, secondHalf).maxDb > -20, 'their side is still there');
  assert.ok(measureSpanVolume(again.me, secondHalf).maxDb <= SILENCE_MAX_DB, 'their side never enters mine');
  assert.ok(measureSpanVolume(again.others, firstHalf).maxDb <= SILENCE_MAX_DB, 'my side never enters theirs');
});

test('a call whose transcript is not made yet keeps its WAV audio', (t) => {
  for (const status of ['pending', 'failed', 'anomaly']) {
    const dir = session(t, status);
    const before = fs.readdirSync(dir).sort();
    assert.deepEqual(storeProcessedAudio(dir), { stored: false, reason: 'the call is not processed yet' });
    assert.deepEqual(fs.readdirSync(dir).sort(), before);
  }
});

test('a call filed into another folder while its audio is encoded still finishes storage there', (t) => {
  // Handover review rv-20261213T234623Z-dff8a5c2-bc7e #2: filing renames the call's folder
  // (`call_filing.rs#move_recordings`) while storage runs; storage failed and left the WAV and a
  // stranded staging folder. The rename here happens while the encoder is running.
  const dir = session(t, 'ready');
  const filed = `${dir}-filed`;
  t.after(() => fs.rmSync(filed, { recursive: true, force: true }));
  const tools = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-filing-ffmpeg-'));
  t.after(() => fs.rmSync(tools, { recursive: true, force: true }));
  const wrapper = path.join(tools, 'ffmpeg');
  fs.writeFileSync(wrapper, [
    '#!/bin/sh',
    `"${ffmpegBin()}" "$@" &`,
    'encoder=$!',
    `case " $* " in *" aac_low "*) [ -d "${dir}" ] && mv "${dir}" "${filed}";; esac`,
    'wait $encoder',
    '',
  ].join('\n'), { mode: 0o755 });
  const was = process.env.RICHOS_FFMPEG_BIN;
  process.env.RICHOS_FFMPEG_BIN = wrapper;
  try {
    assert.equal(storeProcessedAudio(dir).stored, true);
  } finally {
    if (was === undefined) delete process.env.RICHOS_FFMPEG_BIN;
    else process.env.RICHOS_FFMPEG_BIN = was;
  }
  assert.ok(!fs.existsSync(dir), 'the call was filed during the encode');
  assert.deepEqual(fs.readdirSync(filed).sort(), ['audio-part-00.m4a', 'session.json', 'transcript.md']);
  assert.ok(Math.abs(decodedSeconds(path.join(filed, 'audio-part-00.m4a')) - SECONDS) <= LENGTH_TOLERANCE_SEC);
});
