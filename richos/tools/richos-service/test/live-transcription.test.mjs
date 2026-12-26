import assert from 'node:assert/strict';
import { once } from 'node:events';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { Worker } from 'node:worker_threads';
import { advanceLiveTranscription, liveProgressWriter, prepareLiveNormalization, recentLiveExcerpt, removeLiveTranscriptionScratch, supportsLiveTranscription, takeLiveNormalization } from '../lib/live-transcription.js';
import { mergeTranscript, renderMarkdown } from '../lib/merge.js';
import { normalizeSession } from '../lib/normalize.js';
import { runPipeline } from '../lib/pipeline.js';
import { log } from '../lib/log.js';
import { storeProcessedAudio } from '../lib/audio-storage.js';
import { assertPrivateTree } from '../lib/private-files.js';

function nativeHeader(rate, dataBytes = 0) {
  const header = Buffer.alloc(44);
  header.write('RIFF', 0);
  header.writeUInt32LE(36 + dataBytes, 4);
  header.write('WAVEfmt ', 8);
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(2, 22);
  header.writeUInt32LE(rate, 24);
  header.writeUInt32LE(rate * 4, 28);
  header.writeUInt16LE(4, 32);
  header.writeUInt16LE(16, 34);
  header.write('data', 36);
  header.writeUInt32LE(dataBytes, 40);
  return header;
}

test('the engine archive verifier can import the live normalization worker', async () => {
  await import('../lib/live-normalization-worker.js');
});

test('the live normalization worker reads the session passed by its parent', async (t) => {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-worker-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const worker = new Worker(new URL('../lib/live-normalization-worker.js', import.meta.url), {
    workerData: { dir, recorderPid: process.pid },
  });
  // This empty session reaches the normalizer and fails at its first audio read.
  await assert.rejects(once(worker, 'exit'), {
    code: 'ENOENT', path: path.join(dir, 'audio-part-00.wav'),
  });
});

test('live normalization uses flushed native audio and refuses a changed recording', async (t) => {
  for (const changed of [false, true]) {
    await t.test(changed ? 'changed retained audio' : 'complete conversion', async (subtest) => {
      const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-normalize-'));
      subtest.after(() => fs.rmSync(dir, { recursive: true, force: true }));
      const audio = path.join(dir, 'audio-part-00.wav');
      const rate = 48_000;
      const pcm = Buffer.alloc(rate * 4);
      for (let offset = 0; offset < pcm.length; offset += 4) {
        pcm.writeInt16LE(Math.round(2_000 * Math.sin(offset / 70)), offset);
        pcm.writeInt16LE(Math.round(7_000 * Math.cos(offset / 50)), offset + 2);
      }
      const record = { status: 'open', capture: { source: 'desktop-companion-macos' } };
      const recordPath = path.join(dir, 'session.json');
      fs.writeFileSync(recordPath, JSON.stringify(record));
      fs.writeFileSync(audio, Buffer.concat([nativeHeader(rate, pcm.length / 2), pcm]));

      let running = true;
      const { promise: firstRead, resolve: notifyRead } = Promise.withResolvers();
      const preparing = prepareLiveNormalization(dir, () => {
        notifyRead();
        return running;
      }, new AbortController().signal);
      await Promise.race([firstRead, preparing]);
      assert.equal(takeLiveNormalization(dir), null, 'Unfinished output is unavailable');
      const fd = fs.openSync(audio, 'r+');
      fs.writeSync(fd, nativeHeader(rate, pcm.length), 0, 44, 0);
      fs.closeSync(fd);
      record.status = 'closed';
      fs.writeFileSync(recordPath, JSON.stringify(record));
      running = false;
      await preparing;

      if (changed) {
        const changedAudio = fs.readFileSync(audio);
        changedAudio.writeInt16LE(24_000, 44);
        fs.writeFileSync(audio, changedAudio);
        assert.equal(takeLiveNormalization(dir), null, 'Old tracks cannot describe changed audio');
      } else {
        const expected = normalizeSession(dir, { workDir: path.join(dir, 'reference') });
        const actual = takeLiveNormalization(dir);
        assert.ok(actual, 'Both converted tracks are ready after recorder close');
        assert.deepEqual(fs.readFileSync(actual.me), fs.readFileSync(expected.me));
        assert.deepEqual(fs.readFileSync(actual.others), fs.readFileSync(expected.others));
      }
      assert.equal(takeLiveNormalization(dir), null, 'The one-use preparation was cleared');
    });
  }
});

test('a lost live decoder gets one attempt to recover the same audio, without a duplicate passage', (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-recovery-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const pcm = Buffer.alloc(30 * 8000 * 4);
  pcm.writeInt16LE(17, 0);
  fs.writeFileSync(path.join(dir, 'audio-part-00.wav'), Buffer.concat([nativeHeader(8000, pcm.length), pcm]));
  const toolchain = { provenance: 'test-decoder' };
  const timeout = Object.assign(new Error('decoder timeout'), { code: 'ETIMEDOUT' });
  let attempts = 0;
  const fail = () => { attempts++; throw timeout; };
  const advance = options => advanceLiveTranscription(dir, { model: 'test' }, { toolchain, decode: fail, ...options });
  assert.throws(() => advance({ closed: true }), /decoder timeout/);
  assert.equal(attempts, 1);
  attempts = 0;
  assert.throws(() => advance({ recorderIsRunning: () => !attempts }), /decoder timeout/);
  assert.equal(attempts, 1);
  attempts = 0;
  assert.throws(() => advance({}), /decoder timeout/);
  assert.equal(attempts, 2);
  attempts = 0;
  let original;
  const recovered = advance({ decode: (_cache, wav) => {
    if (!attempts) { original = wav; return fail(); }
    assert.deepEqual(wav, original);
    return { me: [{ text: 'Recovered', startMs: 0, endMs: 500, wordTimesMs: [0] }], others: [], toolchain };
  } });
  assert.deepEqual(recovered.asr.me.map(row => row.text), ['Recovered']);
  assert.equal(recovered.decoded, 1);
  assert.equal(advance({}).reused, 1);
});

test('live transcription checkpoints the flushed prefix and only decodes the tail after close', (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-live-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const audio = path.join(dir, 'audio-part-00.wav');
  const rate = 8_000;
  const bytesPerSecond = rate * 4;
  const header = nativeHeader(rate);
  const pcm = Buffer.alloc(170 * bytesPerSecond);
  pcm.writeInt16LE(17, 24 * bytesPerSecond);
  pcm.writeInt16LE(-31, 24 * bytesPerSecond + 2);
  const flush = (seconds) => {
    header.writeUInt32LE(36 + seconds * bytesPerSecond, 4);
    header.writeUInt32LE(seconds * bytesPerSecond, 40);
    fs.writeFileSync(audio, Buffer.concat([header, pcm]));
  };

  const requests = [];
  const toolchain = { provenance: 'test-decoder' };
  const segment = (text, startMs, endMs) => ({ text, startMs, endMs, wordTimesMs: [startMs] });
  const decode = (_cache, wav) => {
    requests.push(wav.readUInt32LE(40) / bytesPerSecond);
    if (requests.at(-1) === 24) {
      return {
        me: [segment('First', 23_000, 23_900)],
        others: [segment('Other channel', 500, 1_000)],
        toolchain,
      };
    }
    assert.equal(wav.readInt16LE(44), 17);
    assert.equal(wav.readInt16LE(46), -31);
    return { me: [segment('Next', 100, 1_000)], others: [], toolchain };
  };
  const options = { model: 'large-v3-turbo-q5_0' };
  const advance = (state) => advanceLiveTranscription(dir, options, { decode, toolchain, ...state });

  flush(26);
  assert.equal(supportsLiveTranscription(dir, { capture: { source: 'desktop-companion-macos' } }), true);
  assert.equal(supportsLiveTranscription(dir, { capture: { source: 'chrome' } }), false);
  assert.equal(advance().decoded, 0, 'Unflushed bytes cannot establish a quiet boundary');
  flush(27);
  const live = advance();
  assert.equal(live.decoded, 1);
  assert.equal(live.asr.me[0].text, 'First');
  assert.equal(live.asr.others[0].text, 'Other channel');
  assert.equal(advance({ cursor: live.cursor }).decoded, 0);

  flush(30);
  const finished = advance({ closed: true });
  assert.equal(finished.reused, 1);
  assert.equal(finished.decoded, 1);
  assert.deepEqual(finished.asr.me, [segment('First', 23_000, 23_900), segment('Next', 24_100, 25_000)]);
  assert.deepEqual(requests, [24, 6]);

  const checkpoint = path.join(dir, '.live-transcription', '0.json');
  fs.writeFileSync(checkpoint, 'truncated');
  const recovered = advance({ closed: true });
  assert.equal(recovered.reused, 1);
  assert.equal(recovered.decoded, 1);
  assert.deepEqual(recovered.asr.me, finished.asr.me);

  const saved = JSON.parse(fs.readFileSync(checkpoint, 'utf8'));
  for (const me of [[null], [{ ...saved.me[0], startMs: 4_000_000 }], [{ ...saved.me[0], wordTimesMs: [null] }]]) {
    fs.writeFileSync(checkpoint, JSON.stringify({ ...saved, me }));
    const repaired = advance({ closed: true });
    assert.equal(repaired.reused, 1);
    assert.equal(repaired.decoded, 1);
    assert.deepEqual(repaired.asr.me, finished.asr.me);
  }

  assert.throws(
    () => advance({ closed: true, toolchain: { provenance: 'different-decoder' } }),
    /decoder changed/,
  );
  assert.equal(advance({ closed: true }).reused, 2, 'A mismatched decoder cannot replace valid checkpoints');

  // A jointly quiet gap moves the cut out of a sentence and requires no overlap.
  pcm.fill(0);
  pcm.fill(Buffer.from([0, 8, 0, 0]), 23 * bytesPerSecond, 25 * bytesPerSecond);
  flush(30);
  const cutLengths = [];
  const quiet = advance({
    closed: true,
    decode: (_cache, wav) => {
      cutLengths.push(wav.readUInt32LE(40) / bytesPerSecond);
      return { me: [], others: [], toolchain };
    },
  });
  assert.equal(quiet.decoded, 2);
  assert.deepEqual(cutLengths, [22.92, 7.08]);

  pcm.fill(0);
  pcm.fill(Buffer.from([0, 8, 0, 0]), 4 * bytesPerSecond, 5 * bytesPerSecond);
  pcm.fill(Buffer.from([0, 0, 0, 8]), 16 * bytesPerSecond, 17 * bytesPerSecond);
  flush(20);
  const timed = advance({
    closed: true,
    decode: () => ({
      me: [segment('Local phrase.', 0, 5_000)],
      others: [segment('Remote phrase.', 0, 17_000)],
      toolchain,
    }),
  }).asr;
  assert.equal(timed.me[0].startMs, 0);
  assert.deepEqual(timed.me[0].wordTimesMs, [0]);
  const transcript = renderMarkdown(mergeTranscript(timed));
  assert.match(transcript, /\[00:04\] Me:[\s\S]*\[00:16\] Them:/);

  // Both sides are active across the nominal cut. Wait for the next pause and
  // send the sentence to Whisper in one window instead of trimming overlapping decodes.
  pcm.fill(0);
  pcm.fill(Buffer.from([0, 8]), 21 * bytesPerSecond, 32 * bytesPerSecond);
  flush(30);
  assert.equal(advance({ decode: () => assert.fail('continuous speech was cut') }).decoded, 0);
  flush(40);
  const continuous = advance({
    decode: (_cache, wav) => {
      assert.equal(wav.readUInt32LE(40) / bytesPerSecond, 32.08);
      return { me: [segment('Read the whole sentence once.', 23_000, 28_000)], others: [], toolchain };
    },
  });
  assert.deepEqual(continuous.asr.me.map((s) => s.text), ['Read the whole sentence once.']);
  assert.equal(advance({
    cursor: continuous.cursor, closed: true,
    decode: (_cache, wav) => {
      assert.equal(wav.readUInt32LE(40) / bytesPerSecond, 7.92);
      return { me: [], others: [], toolchain };
    },
  }).decoded, 1);

  pcm.fill(Buffer.from([0, 8]));
  flush(121);
  assert.equal(advance({
    recorderIsRunning: () => false, decode: () => assert.fail('the recorder had already exited'),
  }).decoded, 0);
  assert.throws(() => advance({
    closed: true, decode: () => assert.fail('unbounded audio was decoded as a chunk'),
  }), /no quiet meeting boundary/);

  const waiting = advance({ decode: () => assert.fail('continuous speech was cut during capture') });
  assert.equal(waiting.cursor, 0);
  assert.equal(waiting.scanFrom, 120 * rate);
  pcm.fill(0, 122 * bytesPerSecond);
  pcm.fill(Buffer.from([0, 0, 0, 8]), 130 * bytesPerSecond, 131 * bytesPerSecond);
  flush(154);
  const resumed = advance({
    scanFrom: waiting.scanFrom,
    decode: (_cache, wav) => {
      assert.equal(wav.readUInt32LE(40) / bytesPerSecond, 24);
      return { me: [], others: [segment('Later fact.', 7_920, 8_920)], toolchain };
    },
  });
  assert.equal(resumed.longWindows, 1);
  assert.equal(resumed.decoded, 1);
  assert.equal(resumed.cursor, 146.08 * rate);
  const caughtUp = advance({
    closed: true,
    recover: (_cache, from, to) => {
      assert.deepEqual([from, to], [0, 122_080]);
      return { me: [segment('Unbroken statement.', 100, 122_000)], others: [], toolchain };
    },
    decode: (_cache, wav) => {
      assert.equal(wav.readUInt32LE(40) / bytesPerSecond, 7.92);
      return { me: [], others: [], toolchain };
    },
  });
  assert.equal(caughtUp.longWindows, 1);
  assert.equal(caughtUp.reused, 1);
  assert.deepEqual(caughtUp.asr.me, [segment('Unbroken statement.', 100, 122_000)]);
  assert.deepEqual(caughtUp.asr.others, [segment('Later fact.', 130_000, 131_000)]);

  // A handoff may arrive before the worker checkpoints the sentence just spoken.
  pcm.fill(0);
  pcm.fill(Buffer.from([0, 0, 0, 8]), 16 * bytesPerSecond, 17 * bytesPerSecond);
  pcm.fill(Buffer.from([0, 8, 0, 0]), 68 * bytesPerSecond, 69 * bytesPerSecond);
  pcm.fill(Buffer.from([0, 8, 0, 0]), 72 * bytesPerSecond, 73 * bytesPerSecond);
  flush(75);
  const record = path.join(dir, 'session.json');
  const capture = { source: 'desktop-companion-macos' };
  const startedAt = 1_000_000;
  const requestedAt = startedAt + 70_000;
  fs.writeFileSync(record, JSON.stringify({ status: 'open', capture, startedAt }));
  let excerptScratch;
  const fresh = recentLiveExcerpt(dir, options, requestedAt, (scratch, wav) => {
    excerptScratch = scratch;
    assert.equal(wav.readUInt32LE(40) / bytesPerSecond, 60);
    return {
      me: [{ ...segment('The new decision.', 58_000, 59_000), speaker: 'me' }],
      others: [{ ...segment('An earlier fact.', 6_000, 7_000), speaker: 'others' }],
    };
  }, toolchain);
  assert.deepEqual(fresh, {
    recording: path.basename(dir), provisional: true, startedAt, requestedSeconds: 60,
    limited: false, beforeRecording: false, gaps: [], fromMs: 10_000, throughMs: 70_000,
    passages: [
      { speaker: 'Them', atMs: 16_000, text: 'An earlier fact.' },
      { speaker: 'Me', atMs: 68_000, text: 'The new decision.' },
    ],
  });
  assert(!fs.existsSync(excerptScratch), 'a completed excerpt keeps no audio copy');
  let windows = 0;
  advance({ decode: () => ({
    me: [],
    others: windows++ === 0 ? [segment('An earlier fact.', 16_000, 17_000)] : [],
    toolchain,
  }) });
  const reused = recentLiveExcerpt(dir, options, requestedAt, (_scratch, wav) => {
    assert.equal(wav.readUInt32LE(40) / bytesPerSecond, 22);
    return { me: [segment('The new decision.', 20_000, 21_000)], others: [] };
  }, toolchain);
  assert.deepEqual(reused, fresh, 'cached text and a newly decoded tail respect the same cutoff');
  const partial = recentLiveExcerpt(dir, options, requestedAt, () => { throw Error('tail unavailable'); }, toolchain, 720);
  assert.equal(partial.beforeRecording, true);
  assert.deepEqual(partial.gaps, [[48_000, 70_000]]);
  assert.equal(partial.passages[0].text, 'An earlier fact.');
  const limited = recentLiveExcerpt(dir, options, startedAt + 930_000, () => assert.fail('no audio in tail'), toolchain, 1200);
  assert.equal(limited.fromMs, 30_000);
  assert.equal(limited.limited, true);
  assert.deepEqual(limited.gaps, [[71_920, 930_000]]);
  const crossing = JSON.parse(fs.readFileSync(checkpoint, 'utf8'));
  crossing.others = [segment('Words that continue after the cutoff.', 8_000, 12_000)];
  fs.writeFileSync(checkpoint, JSON.stringify(crossing));
  const clipped = recentLiveExcerpt(dir, options, requestedAt, (_scratch, wav) => {
    assert.equal(wav.readUInt32LE(40) / bytesPerSecond, 60);
    return { me: [], others: [segment('After the cutoff.', 100, 300)] };
  }, toolchain);
  assert.equal(clipped.passages[0].text, 'After the cutoff.', 'a cut through a sentence decodes the leading continuation');
  crossing.others.push(segment('The pilot needs approval.', 16_000, 19_000));
  fs.writeFileSync(checkpoint, JSON.stringify(crossing));
  const inside = recentLiveExcerpt(dir, options, startedAt + 100_000,
    () => { throw Error('no tail'); }, toolchain, 90);
  assert.deepEqual(inside.gaps[0], [10_000, 12_000]);
  assert.deepEqual(inside.passages, [{ speaker: 'Them', atMs: 16_000, text: 'The pilot needs approval.' }]);
  const short = recentLiveExcerpt(dir, options, requestedAt, () => ({ me: [], others: [] }), toolchain);
  assert.deepEqual(short.gaps[0], [10_000,12_000], 'a clipped utterance beside saved speech remains explicit');
  assert.deepEqual(short.passages, inside.passages, 'a tail decode cannot replace a saved decision');
  assert.equal(recentLiveExcerpt(dir, options, startedAt - 1, () => assert.fail('future recording decoded')), null);
  fs.writeFileSync(record, JSON.stringify({ status: 'closed', capture, startedAt }));
  assert.equal(recentLiveExcerpt(dir, options, requestedAt, () => assert.fail('closed recording decoded')), null);

  pcm.fill(0);
  flush(24);
  const silence = advanceLiveTranscription(dir, options, { closed: true, toolchain });
  assert.equal(silence.decoded, 1);
  assert.equal(silence.skippedSilentChannels, 2);
  assert.deepEqual([silence.asr.me, silence.asr.others], [[], []]);
});

test('private session validation tolerates a live worker removing its staging', (t) => {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-resume-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const staging = path.join(dir, '.live-transcription', 'decode-finished');
  fs.mkdirSync(staging, { recursive: true });
  const read = fs.readdirSync;
  t.mock.method(fs, 'readdirSync', (file, ...args) => {
    if (file === staging) fs.rmdirSync(staging);
    return read(file, ...args);
  });
  assert.equal(assertPrivateTree(dir), dir);
  const retained = path.join(dir, 'recording.wav');
  fs.writeFileSync(retained, '');
  fs.symlinkSync(retained, path.join(dir, 'alias.wav'));
  assert.throws(() => assertPrivateTree(dir), /regular unlinked file/);
});

test('finalization clears abandoned live decoder copies and keeps checkpoints', (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-drain-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const cache = path.join(dir, '.live-transcription');
  for (const name of ['decode-A1b2c3', '.richos-output-d4E5f6', 'excerpt-Abcd12', 'normalized-audio']) {
    const staging = path.join(cache, name);
    fs.mkdirSync(staging, { recursive: true });
    fs.writeFileSync(path.join(staging, 'audio-part-00.wav'), 'audio');
  }
  fs.writeFileSync(path.join(cache, '0.json'), '{}');
  removeLiveTranscriptionScratch(dir, { keepPrepared: true });
  assert.deepEqual(fs.readdirSync(cache).sort(), ['0.json', 'excerpt-Abcd12', 'normalized-audio']);
  removeLiveTranscriptionScratch(dir);
  assert.deepEqual(fs.readdirSync(cache).sort(), ['0.json', 'excerpt-Abcd12']);
});

test('the final pipeline clears prepared tracks when it skips conversion', async (t) => {
  for (const ready of [false, true]) {
    await t.test(ready ? 'already ready' : 'no usable audio', (subtest) => {
      const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-unused-normalize-'));
      subtest.after(() => fs.rmSync(dir, { recursive: true, force: true }));
      const prepared = path.join(dir, '.live-transcription', 'normalized-audio');
      fs.mkdirSync(prepared, { recursive: true });
      fs.writeFileSync(path.join(prepared, 'source.json'), '{}');
      const status = ready ? 'ready' : 'anomaly';
      fs.writeFileSync(path.join(dir, 'session.json'), JSON.stringify({
        status: 'closed', capture: { source: 'desktop-companion-macos' },
        audio: ready ? { parts: [{ bytes: 48 }], bytesTotal: 48 } : {}, pipeline: { status },
      }));
      if (ready) {
        fs.writeFileSync(path.join(dir, 'audio-part-00.wav'), Buffer.concat([nativeHeader(48_000, 4), Buffer.alloc(4)]));
        fs.writeFileSync(path.join(dir, 'transcript.md'), 'Existing transcript.');
      }
      assert.equal(runPipeline(dir).status, status);
      assert.equal(fs.existsSync(prepared), false);
    });
  }
});

test('live normalization reuse logs the interval from the app recording end', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-normalize-timing-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const rate = 48_000;
  const pcm = Buffer.alloc(rate * 4);
  const wav = Buffer.concat([nativeHeader(rate, pcm.length), pcm]);
  fs.writeFileSync(path.join(dir, 'audio-part-00.wav'), wav);
  fs.writeFileSync(path.join(dir, 'session.json'), JSON.stringify({
    status: 'closed', capture: { source: 'desktop-companion-macos' },
    audio: { parts: [{ bytes: wav.length }], bytesTotal: wav.length },
  }));
  await prepareLiveNormalization(dir, () => false, new AbortController().signal);
  const receipt = path.join(dir, '.live-transcription', 'normalized-audio', 'source.json');
  const { readyAt } = JSON.parse(fs.readFileSync(receipt, 'utf8'));
  fs.writeFileSync(path.join(dir, 'meeting.json'), JSON.stringify({ endedAt: readyAt - 25 }));
  const info = t.mock.method(log, 'info', () => {});
  assert.equal(runPipeline(dir).status, 'anomaly', 'Silence never reaches the speech decoder');
  const reuse = info.mock.calls.find(({ arguments: args }) => args[0] === 'live audio normalization reused');
  assert.deepEqual(reuse?.arguments[1], { readyAt, afterRecordedEndMs: 25 });
});

test('twelve minutes retain both sides of a missing checkpoint and stop at the request', t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-interval-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const rate = 8000, pcm = Buffer.alloc(750 * rate * 4);
  for (let second = 1; second < 750; second += 24) {
    pcm.fill(Buffer.from([0, 8, 0, 0]), second * rate * 4, (second + 1) * rate * 4);
  }
  const header = nativeHeader(rate, pcm.length);
  header.writeUInt32LE(pcm.length + 36, 4);
  header.writeUInt32LE(pcm.length, 40);
  fs.writeFileSync(path.join(dir, 'audio-part-00.wav'), Buffer.concat([header, pcm]));
  fs.writeFileSync(path.join(dir, 'session.json'), JSON.stringify({
    status: 'open', capture: { source: 'desktop-companion-macos' }, startedAt: 1000,
  }));
  const options = { model: 'large-v3-turbo-q5_0' }, toolchain = { provenance: 'fixture' };
  let n = 0;
  advanceLiveTranscription(dir, options, { toolchain, decode: () => ({
    toolchain, me: [{ text: String(++n), startMs: 1000, endMs: 2000 }], others: [],
  }) });
  fs.unlinkSync(path.join(dir, '.live-transcription', String(120 * rate) + '.json'));
  let decodes = 0;
  const result = recentLiveExcerpt(dir, options, 721000, () => { decodes++; }, toolchain, 720);
  assert.equal(decodes, 0);
  assert.deepEqual(result.gaps, [[120000, 144000]]);
  assert.equal(result.passages[0].text, '1');
  assert.equal(result.passages.at(-1).text, '30');
  assert.equal(result.passages.length, 29);

  // Lose a second checkpoint inside the live minute, before saved speech.
  fs.unlinkSync(path.join(dir, '.live-transcription', String(672 * rate) + '.json'));
  const failed = recentLiveExcerpt(dir, options, 721000, () => { throw Error('unavailable'); }, toolchain, 720);
  assert.deepEqual(failed.gaps, [[120000,144000],[672000,696000]]);
  assert.equal(failed.passages.at(-1).text, '30');
  const lengths = [];
  const repaired = recentLiveExcerpt(dir, options, 721000, (_scratch, wav) => {
    lengths.push(wav.readUInt32LE(40) / (rate * 4));
    return { me: [{ text: 'Recovered decision', startMs: 1000, endMs: 2000 }], others: [] };
  }, toolchain, 720);
  assert.deepEqual(lengths, [24], 'only the recent missing audio needs decoding');
  assert.deepEqual(repaired.gaps, [[120000,144000]]);
  assert.deepEqual(repaired.passages.slice(-2).map(p => [p.atMs,p.text]),
    [[673000,'Recovered decision'],[697000,'30']]);

  // A deadline during the older recovery must leave the newest decision
  // readable on disk. Inspect the actual fallback before that decode returns.
  const partial = path.join(dir, 'partial.json'), order = [];
  let atDeadline;
  const latest = recentLiveExcerpt(dir, options, 731000, (_scratch, wav) => {
    const seconds = wav.readUInt32LE(40) / (rate * 4);
    order.push(seconds);
    if (seconds === 24) {
      atDeadline = JSON.parse(fs.readFileSync(partial, 'utf8'));
      throw Error('older audio unavailable');
    }
    return { me: [{ text: 'Newest decision', startMs: 1000, endMs: 2000 }], others: [] };
  }, toolchain, 720, liveProgressWriter(dir));
  assert.deepEqual(order, [10,24]);
  assert.deepEqual(atDeadline, latest);
  assert.deepEqual(latest.gaps, [[120000,144000],[672000,696000]]);
  assert.deepEqual(latest.passages.slice(-2).map(p => p.text), ['30','Newest decision']);
  assert.throws(() => liveProgressWriter(dir)({}), { code: 'EEXIST' });
  assert.deepEqual(JSON.parse(fs.readFileSync(partial, 'utf8')), latest);
});

test('the cited condition continues through a listener interruption', () => {
  const verification = {};
  const text = renderMarkdown({ segments: [
    { startMs: 10120, endMs: 15020, label: 'Them', text: 'Only if you commit to ten thousand.' },
    { startMs: 12000, endMs: 12800, label: 'Me', text: 'Right.' },
  ] }, {}, verification);
  const row = text.split('\n').findIndex(line => line.includes('Only if')) + 1;
  assert.deepEqual(verification.passageTiming.intervals[row], [10120, 15020]);
  assert.deepEqual(verification.passageTiming.intervals[row + 2], [12000, 12800]);
  assert.match(verification.passageTiming.transcriptSha256, /^[0-9a-f]{64}$/);
});

test('a granted rejoin reads earlier checkpoints before notes, keeps local citations and measures the break', t => {
  const zone = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-rejoin-'));
  t.after(() => fs.rmSync(zone, { recursive: true, force: true }));
  const options = { model: 'fixture' }, toolchain = { provenance: 'fixture' };
  const grant = { first: 'first', entity: 'alder', thread: 'original', event: 'review' };
  const rate = 8000, capture = { source: 'desktop-companion-macos' };
  const put = (dir, file, value) => fs.writeFileSync(path.join(dir,file), JSON.stringify(value));
  function recording(name, start, duration, status, thread = grant.thread) {
    const dir = path.join(zone,name);
    fs.mkdirSync(dir);
    const pcm = Buffer.alloc(duration * rate * 4);
    if (name !== 'active') pcm.fill(Buffer.from([0,8,0,0]),16*rate*4,19*rate*4);
    const header = nativeHeader(rate,pcm.length);
    header.writeUInt32LE(pcm.length+36,4);
    header.writeUInt32LE(pcm.length,40);
    fs.writeFileSync(path.join(dir,'audio-part-00.wav'),Buffer.concat([header,pcm]));
    put(dir,'session.json',{status,capture,startedAt:start,endedAt:start+duration*1000});
    put(dir,'meeting.json',{entity:grant.entity,thread,eventId:grant.event,continues:name==='first'?null:'first'});
    return dir;
  }
  const first = recording('first',1000,73,'closed');
  recording('foreign',1000,73,'closed','different');
  const active = recording('active',84000,25,'open');
  const decision = 'The pilot needs your approval.';
  let n = 0;
  advanceLiveTranscription(first,options,{toolchain,decode:()=>({
    toolchain,others:[],me:n++ ? [] : [{text:decision,startMs:16000,endMs:19000}],
  })});
  const read = (scope, seconds = 90) => recentLiveExcerpt(active,options,104000,
    () => assert.fail('no new decode of an earlier recording'),toolchain,seconds,undefined,scope);
  assert.deepEqual(read(undefined).passages,[]);
  assert.deepEqual(read({...grant,thread:'different'}).passages,[]);
  assert.deepEqual(read(grant,10).passages,[]);
  const result = read(grant);
  const picked = { ...grant, entity: 'acme', thread: 'new', recordings: ['first', 'active'] };
  assert.deepEqual(read(picked).passages, result.passages);
  assert.deepEqual(read({ ...picked, recordings: ['active'] }).passages, []);
  assert.deepEqual(read({ ...picked, event: 'another' }).passages, []);
  assert.deepEqual(result.segments,[{recording:'first',offsetMs:0},{recording:'active',offsetMs:83000}]);
  assert.equal(result.fromMs,13000);
  assert.equal(result.throughMs,103000);
  assert.equal(result.beforeRecording,false);
  assert.deepEqual(result.breaks, [[73000,83000]]);
  assert.ok(result.gaps.some(([a,b]) => a===73000 && b===83000));
  const duringBreak = read(grant,25);
  assert.deepEqual(duringBreak.gaps, [[78000,83000]]);
  assert.deepEqual(duringBreak.passages, []);
  assert.deepEqual(result.passages,[{speaker:'Me',atMs:16000,text:decision,recording:'first'}]);

  // Final speech that had no checkpoint can fill only its own measured span.
  const verification = {};
  const text = renderMarkdown({segments:[{startMs:72000,endMs:72800,label:'Them',text:'Approved.'}]},{},verification);
  fs.writeFileSync(path.join(first,'transcript.md'),text);
  put(first,'verification.json',verification);
  assert.equal(read(grant).passages.at(-1).text,'Approved.');
  fs.appendFileSync(path.join(first,'transcript.md'),'changed');
  assert.deepEqual(read(grant).passages,result.passages);
});

test('a rejoin reads a processed earlier recording the same after its WAV is stored compressed', t => {
  const zone = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-rejoin-stored-'));
  t.after(() => fs.rmSync(zone, { recursive: true, force: true }));
  const options = { model: 'fixture' }, toolchain = { provenance: 'fixture' };
  const grant = { first: 'first', entity: 'alder', thread: 'original', event: 'review' };
  const rate = 8000, capture = { source: 'desktop-companion-macos' };
  const put = (dir, file, value) => fs.writeFileSync(path.join(dir,file), JSON.stringify(value));
  function recording(name, start, duration, status) {
    const dir = path.join(zone,name);
    fs.mkdirSync(dir);
    const pcm = Buffer.alloc(duration * rate * 4);
    pcm.fill(Buffer.from([0,8,0,0]),16*rate*4,19*rate*4);
    fs.writeFileSync(path.join(dir,'audio-part-00.wav'),Buffer.concat([nativeHeader(rate,pcm.length),pcm]));
    put(dir,'session.json',{status,capture,startedAt:start,endedAt:start+duration*1000,pipeline:{status:'ready'}});
    put(dir,'meeting.json',{entity:grant.entity,thread:grant.thread,eventId:grant.event,continues:name==='first'?null:'first'});
    return dir;
  }
  const first = recording('first',1000,73,'closed');
  const active = recording('active',84000,25,'open');
  // Processed: the final transcript is made and the pipeline cleared the live checkpoints.
  const verification = {};
  const text = renderMarkdown({segments:[
    {startMs:16000,endMs:19000,label:'Me',text:'The pilot needs your approval.'},
    {startMs:72000,endMs:72800,label:'Them',text:'Approved.'},
  ]},{},verification);
  fs.writeFileSync(path.join(first,'transcript.md'),text);
  put(first,'verification.json',verification);
  const read = () => recentLiveExcerpt(active,options,104000,
    () => assert.fail('no new decode of an earlier recording'),toolchain,90,undefined,grant);
  const withWav = read();
  assert.deepEqual(withWav.passages.map(p => p.text),['The pilot needs your approval.','Approved.']);

  assert.equal(storeProcessedAudio(first).stored,true);
  assert.ok(!fs.existsSync(path.join(first,'audio-part-00.wav')));
  assert.ok(fs.existsSync(path.join(first,'audio-part-00.m4a')));
  assert.deepEqual(read(),withWav);
});

test('a rejoin keeps a checkpoint passage inside an earlier paragraph after that recording is stored', t => {
  // Handover review rv-20261213T234623Z-dff8a5c2-bc7e #1: the verified checkpoint quoted the
  // decision, the final transcript joins it into a paragraph that starts before the cutoff, and
  // storing the recording dropped the decision ("Approved." alone).
  const zone = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-rejoin-sealed-'));
  t.after(() => fs.rmSync(zone, { recursive: true, force: true }));
  const options = { model: 'fixture' }, toolchain = { provenance: 'fixture' };
  const grant = { first: 'first', entity: 'alder', thread: 'original', event: 'review' };
  const rate = 48000, capture = { source: 'desktop-companion-macos' };
  const put = (dir, file, value) => fs.writeFileSync(path.join(dir,file), JSON.stringify(value));
  function recording(name, start, duration, status) {
    const dir = path.join(zone,name);
    fs.mkdirSync(dir);
    const pcm = Buffer.alloc(duration * rate * 4);
    if (name === 'first') {
      pcm.fill(Buffer.from([0,8,0,0]),40.5*rate*4,42.5*rate*4);
      pcm.fill(Buffer.from([0,8,0,0]),44*rate*4,46*rate*4);
    }
    fs.writeFileSync(path.join(dir,'audio-part-00.wav'),Buffer.concat([nativeHeader(rate,pcm.length),pcm]));
    put(dir,'session.json',{status,capture,startedAt:start,endedAt:start+duration*1000,
      pipeline:{status:status==='closed'?'ready':'pending'}});
    put(dir,'meeting.json',{entity:grant.entity,thread:grant.thread,eventId:grant.event,continues:name==='first'?null:'first'});
    return dir;
  }
  const first = recording('first',1000,73,'closed');
  const active = recording('active',84000,25,'open');
  const statements = [
    {text:'We reviewed the timing and',startMs:40500,endMs:42500,label:'Me'},
    {text:'the pilot needs your approval.',startMs:44000,endMs:46000,label:'Me'},
  ];
  let windows = 0;
  advanceLiveTranscription(first,options,{toolchain,decode:() => ({toolchain,others:[],
    me:windows++ === 1 ? statements.map(row => ({...row,startMs:row.startMs-24000,endMs:row.endMs-24000})) : []})});
  const verification = {};
  const text = renderMarkdown({segments:[...statements,{startMs:72000,endMs:72800,label:'Them',text:'Approved.'}]},{},verification);
  fs.writeFileSync(path.join(first,'transcript.md'),text);
  put(first,'verification.json',verification);
  const read = () => recentLiveExcerpt(active,options,104000,
    () => assert.fail('no new decode of an earlier recording'),toolchain,60,undefined,grant);
  const withWav = read();
  assert.deepEqual(withWav.passages.map(p => p.text),['the pilot needs your approval.','Approved.']);

  const legacy = path.join(zone,'legacy');
  fs.cpSync(first,legacy,{recursive:true});

  assert.equal(storeProcessedAudio(first).stored,true);
  assert.ok(!fs.existsSync(path.join(first,'audio-part-00.wav')));
  assert.equal(fs.readFileSync(path.join(first,'transcript.md'),'utf8'),text);
  assert.deepEqual(read(),withWav);

  // A checkpoint saved before checkpoints named their decoder settings is kept with the host's.
  for (const name of fs.readdirSync(path.join(legacy,'.live-transcription'))) {
    const file = path.join(legacy,'.live-transcription',name);
    const { settings, ...rest } = JSON.parse(fs.readFileSync(file,'utf8'));
    assert.ok(settings);
    fs.writeFileSync(file,JSON.stringify(rest));
  }
  assert.equal(storeProcessedAudio(legacy,options,toolchain).stored,true);
  const sealed = path.join('.live-transcription','sealed.json');
  assert.deepEqual(fs.readFileSync(path.join(legacy,sealed),'utf8'),fs.readFileSync(path.join(first,sealed),'utf8'));
  // Another decoder's reader verifies nothing from the stored record, as it verified nothing from the WAV.
  const other = () => recentLiveExcerpt(active,{model:'other'},104000,
    () => assert.fail('no new decode of an earlier recording'),toolchain,60,undefined,grant);
  assert.ok(!other().passages.some(p => p.text === 'the pilot needs your approval.'));
});
