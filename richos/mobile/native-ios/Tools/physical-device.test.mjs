import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';
import { ADHOC_SUFFIXES, CEO_BUNDLE, KEEP, TEST_BUNDLE, TEST_COPY_ENTITLEMENTS, adhocExportOptions, allowanceSeconds, bundleIdOf, buildTree, ceoAppOnPhone, ceoDataKept, ceoOrder, testCopyOnly, configuration, deviceArgs, deviceToolSources, hardwareUdid, main, plan, prebuilt, prepareSpec, prune, releaseOnly, resolveProducts, pushMode, sameTree, storeKey, verifyPushEnvironment } from './physical-device.mjs';

test('only verify may reuse an earlier build, and only when asked', () => {
  assert.equal(prebuilt({ RICHOS_PHYSICAL_PREBUILT: '1' }, 'verify'), true);
  assert.equal(prebuilt({ RICHOS_PHYSICAL_PREBUILT: '1' }, 'build'), false);
  assert.equal(prebuilt({}, 'verify'), false);
  assert.equal(prebuilt({ RICHOS_PHYSICAL_PREBUILT: 'yes' }, 'verify'), false);
});

const env = { RICHOS_IOS_DEVICE: '00000000-0000000000000000', RICHOS_APPLE_TEAM: 'ABCDEFGHIJ' };
test('physical checks require a named device, team and single supported selection', () => {
  assert.throws(() => configuration({}, 'verify', 'recording'), /physical UDID/);
  assert.throws(() => configuration({ ...env, RICHOS_APPLE_TEAM: '' }, 'verify', 'recording'), /signing team/);
  assert.throws(() => configuration(env, 'verify', 'all'), /one named/);
  assert.throws(() => configuration(env, 'erase', 'recording'), /device build/);
  assert.equal(configuration(env, 'verify', 'recording').test, 'testActualMicrophonePreservesUnsentAudioAfterHomeAndTermination');
});

test('the device tools build, install and verify only the test copy, never the CEO\'s own RichConnect', () => {
  assert.equal(TEST_BUNDLE, 'dev.richos.connect.perf');
  assert.equal(testCopyOnly(TEST_BUNDLE), TEST_BUNDLE);
  assert.throws(() => testCopyOnly(CEO_BUNDLE), /CEO's own RichConnect.*he handles it himself/);
  assert.throws(() => testCopyOnly('com.example.other'), /not the test copy/);
  // a built app's own Info.plist decides: the run is injected so no Xcode or phone is needed
  assert.equal(bundleIdOf('/some/App.app', () => `${TEST_BUNDLE}\n`), TEST_BUNDLE);
  assert.throws(() => testCopyOnly(bundleIdOf('/some/App.app', () => `${CEO_BUNDLE}\n`)), /CEO's own/);
  // an entry stored before the test copy existed (the CEO's ID) is a different key, so it is never reused
  const key = { tree: 'a'.repeat(40), team: 'ABCDEFGHIJ', xcode: 'Xcode 26' };
  assert.notEqual(storeKey(key), storeKey({ ...key, bundle: CEO_BUNDLE }));
  assert.equal(storeKey(key), storeKey({ ...key, bundle: TEST_BUNDLE }));
});

test('the test copy is signed with entitlements that carry no App Group, and the CEO\'s files keep theirs', () => {
  const here = dirname(fileURLToPath(import.meta.url));
  const where = { 'RICHOS_APP_ENTITLEMENTS': 'Release', 'RICHOS_SHARE_ENTITLEMENTS': 'ShareExtension' };
  for (const setting of TEST_COPY_ENTITLEMENTS) {
    const [key, file] = setting.split('=');
    const text = readFileSync(join(here, '..', where[key], file), 'utf8');
    assert.doesNotMatch(text, /application-groups/);
    assert.match(text, /keychain-access-groups/);
  }
  const yml = readFileSync(join(here, '..', 'Release/platform.yml'), 'utf8');
  assert.match(yml, /RICHOS_APP_ENTITLEMENTS: RichOSNative\.entitlements/);
  assert.match(yml, /RICHOS_SHARE_ENTITLEMENTS: ShareExtension\.entitlements/);
});

test('APNs registration must match actual signing regardless of Release optimization', () => {
  assert.throws(() => verifyPushEnvironment('production', 'development'), /must match/);
  assert.throws(() => verifyPushEnvironment(undefined, 'development'), /must match/);
  assert.doesNotThrow(() => verifyPushEnvironment('development', 'development'));
  assert.doesNotThrow(() => verifyPushEnvironment('production', 'production'));
});

test('a walker script is one named selection with a bounded time allowance', () => {
  assert.equal(configuration(env, 'verify', 'script').test, 'testScript');
  assert.equal(allowanceSeconds({}), 240);
  assert.equal(allowanceSeconds({ allowanceSeconds: '900' }), 900);
  for (const bad of ['59', '1801', '12.5', 'forever']) assert.throws(() => allowanceSeconds({ allowanceSeconds: bad }), /60 to 1800/);
});

// --- The test phone keeps its runner: nothing rebuilt, re-signed or reinstalled when nothing changed.

const TREE = 'a'.repeat(40);
function hashDir(path) {
  if (!existsSync(path)) return 'absent';
  const h = createHash('sha256');
  const walk = dir => {
    for (const name of readdirSync(dir).sort()) {
      const full = join(dir, name);
      if (statSync(full).isDirectory()) walk(full);
      else h.update(full.slice(path.length) + '\0').update(readFileSync(full));
    }
  };
  walk(path);
  return h.digest('hex');
}

// A checkout on this Mac: its own derived directory, and a "build" that signs differently every
// time it runs (as a real automatic-signing build does), so any rebuild shows up as new bytes.
function checkout(world, name, source = { tree: TREE, commit: 'c'.repeat(40), dirty: false }) {
  const derived = join(world, name, 'derived');
  const deps = {
    builds: 0,
    source: () => source,
    xcode: () => 'Xcode 26.3 Build version 17C529',
    hash: hashDir,
    copy: (from, to) => cpSync(from, to, { recursive: true }),
    build: async () => {
      deps.builds += 1;
      for (const app of ['RichOSNative.app', 'RichOSNativeUITests-Runner.app']) {
        const dir = join(derived, 'Build/Products/Release-iphoneos', app);
        mkdirSync(dir, { recursive: true });
        writeFileSync(join(dir, '_CodeSignature'), randomBytes(16));
      }
      writeFileSync(join(derived, 'Build/Products/RichOSPhysical_iphoneos26.2-arm64.xctestrun'), 'spec');
    },
  };
  return { derived, deps };
}
const runner = products => hashDir(join(products, 'Release-iphoneos/RichOSNativeUITests-Runner.app'));

test('an unchanged committed tree is built and signed ONCE; every later build or walk, from any checkout, installs the same runner bytes', async () => {
  const world = mkdtempSync(join(tmpdir(), 'physical-store-'));
  try {
    const store = join(world, 'store');
    const first = checkout(world, 'quint');
    const a = await resolveProducts({ command: 'verify', env: {}, team: 'ABCDEFGHIJ', derived: first.derived, store }, first.deps);
    assert.equal(a.mode, 'publish');
    assert.equal(first.deps.builds, 1);

    // The same checkout walks again: no build, no signing, the same runner.
    const again = await resolveProducts({ command: 'verify', env: {}, team: 'ABCDEFGHIJ', derived: first.derived, store }, first.deps);
    assert.equal(again.mode, 'store');
    assert.equal(first.deps.builds, 1, 'a second walk of unchanged source must not build or sign again');
    assert.equal(runner(again.products), runner(a.products));

    // A NEW checkout (a new agent's worktree) at the same tree: still no build, the same runner.
    const second = checkout(world, 'isaac');
    for (const command of ['build', 'verify']) {
      const b = await resolveProducts({ command, env: {}, team: 'ABCDEFGHIJ', derived: second.derived, store }, second.deps);
      assert.equal(b.mode, 'store', `${command} of an unchanged tree must reuse the stored build`);
      assert.equal(b.products, a.products);
      assert.equal(runner(b.products), runner(a.products), `${command} must hand the phone the same signed runner`);
    }
    assert.equal(second.deps.builds, 0, 'a new checkout of an unchanged tree must not build or sign');
  } finally { rmSync(world, { recursive: true, force: true }); }
});

test('changed source builds; uncommitted source is never published; a store entry whose bytes changed is refused', async () => {
  const world = mkdtempSync(join(tmpdir(), 'physical-store-'));
  try {
    const store = join(world, 'store');
    const base = checkout(world, 'one');
    await resolveProducts({ command: 'verify', env: {}, team: 'ABCDEFGHIJ', derived: base.derived, store }, base.deps);

    const changed = checkout(world, 'two', { tree: 'b'.repeat(40), commit: 'd'.repeat(40), dirty: false });
    const c = await resolveProducts({ command: 'verify', env: {}, team: 'ABCDEFGHIJ', derived: changed.derived, store }, changed.deps);
    assert.equal(c.mode, 'publish');
    assert.equal(changed.deps.builds, 1);

    const dirty = checkout(world, 'three', { tree: TREE, commit: 'c'.repeat(40), dirty: true });
    const d = await resolveProducts({ command: 'verify', env: {}, team: 'ABCDEFGHIJ', derived: dirty.derived, store }, dirty.deps);
    assert.equal(d.mode, 'local');
    assert.equal(d.products, join(dirty.derived, 'Build/Products'));
    assert.equal(readdirSync(store).filter(n => !n.startsWith('.')).length, 2, 'uncommitted source never enters the store');

    const key = storeKey({ tree: TREE, team: 'ABCDEFGHIJ', xcode: base.deps.xcode() });
    writeFileSync(join(store, key, 'Products/Release-iphoneos/RichOSNativeUITests-Runner.app/_CodeSignature'), 'tampered');
    const later = checkout(world, 'four');
    await assert.rejects(resolveProducts({ command: 'verify', env: {}, team: 'ABCDEFGHIJ', derived: later.derived, store }, later.deps), /freshness mismatch/);
    assert.equal(later.deps.builds, 0, 'a changed store entry is refused, never silently rebuilt over');
  } finally { rmSync(world, { recursive: true, force: true }); }
});

test('a prebuilt run hands the phone the products its stamp named: a store entry is used as it is, never rebuilt', async () => {
  const world = mkdtempSync(join(tmpdir(), 'physical-store-'));
  try {
    const store = join(world, 'store');
    const publisher = checkout(world, 'publisher');
    const stored = await resolveProducts({ command: 'verify', env: {}, team: 'ABCDEFGHIJ', derived: publisher.derived, store }, publisher.deps);
    // Another checkout whose own tree differs (a perf tool branch) walks the measured build's products.
    const other = checkout(world, 'perf', { tree: 'b'.repeat(40), commit: 'd'.repeat(40), dirty: false });
    const env = { RICHOS_PHYSICAL_PREBUILT: '1', RICHOS_PHYSICAL_PRODUCTS: stored.products };
    const r = await resolveProducts({ command: 'verify', env, team: 'ABCDEFGHIJ', derived: other.derived, store }, other.deps);
    assert.equal(r.mode, 'checkout');
    assert.equal(r.products, stored.products);
    assert.equal(runner(r.products), runner(stored.products));
    assert.equal(other.deps.builds, 0, 'the named products are used as they are');
    // Without the name, a prebuilt run is this checkout's own build, as before.
    await assert.rejects(resolveProducts({ command: 'verify', env: { RICHOS_PHYSICAL_PREBUILT: '1' }, team: 'ABCDEFGHIJ',
      derived: other.derived, store }, other.deps), /no earlier build/);
    // A named directory without the runner is refused rather than half-installed.
    rmSync(join(world, 'publisher', 'derived', 'Build/Products/Release-iphoneos/RichOSNativeUITests-Runner.app'), { recursive: true });
    await assert.rejects(resolveProducts({ command: 'verify', env: { ...env, RICHOS_PHYSICAL_PRODUCTS: join(world, 'publisher', 'derived', 'Build/Products') },
      team: 'ABCDEFGHIJ', derived: other.derived, store }, other.deps), /has no Release-iphoneos\/RichOSNativeUITests-Runner\.app/);
  } finally { rmSync(world, { recursive: true, force: true }); }
});

test('the store key changes with the tree, the team or Xcode, and with nothing else', () => {
  const k = storeKey({ tree: TREE, team: 'ABCDEFGHIJ', xcode: 'Xcode 26.3' });
  assert.equal(k, storeKey({ tree: TREE, team: 'ABCDEFGHIJ', xcode: 'Xcode 26.3' }));
  assert.notEqual(k, storeKey({ tree: 'b'.repeat(40), team: 'ABCDEFGHIJ', xcode: 'Xcode 26.3' }));
  assert.notEqual(k, storeKey({ tree: TREE, team: 'KLMNOPQRST', xcode: 'Xcode 26.3' }));
  assert.notEqual(k, storeKey({ tree: TREE, team: 'ABCDEFGHIJ', xcode: 'Xcode 26.4' }));
  assert.throws(() => storeKey({ tree: 'HEAD', team: 'ABCDEFGHIJ', xcode: 'x' }), /git tree id/);
  assert.equal(plan({ command: 'build', env: { RICHOS_PHYSICAL_PREBUILT: '1' }, source: { dirty: false }, stored: {} }), 'store');
  assert.equal(plan({ command: 'verify', env: { RICHOS_PHYSICAL_PREBUILT: '1' }, source: { dirty: false }, stored: {} }), 'checkout');
});

test('a change to the tooling or prose beside the app keeps the same build; a change to the app does not', () => {
  const tree = names => names.map((name, i) => `040000 tree ${String(i).repeat(40).slice(0, 40)}\t${name}`).join('\n');
  const base = ['App', 'Core', 'Release', 'Tools', 'UITests', 'README.md', 'bin', 'docs'];
  const before = buildTree(tree(base));
  const toolsChanged = tree(base).replace(/^040000 tree \S+\tTools$/m, `040000 tree ${'f'.repeat(40)}\tTools`);
  const appChanged = tree(base).replace(/^040000 tree \S+\tApp$/m, `040000 tree ${'f'.repeat(40)}\tApp`);
  assert.equal(buildTree(toolsChanged), before, 'a Tools/ change must not re-sign or reinstall the app');
  assert.notEqual(buildTree(appChanged), before, 'an App/ change must build');
  assert.match(before, /^[0-9a-f]{64}$/);
});

test('the store stays bounded without removing a recent entry or the one in use', () => {
  const store = mkdtempSync(join(tmpdir(), 'physical-prune-'));
  try {
    const old = (Date.now() - 3 * 86400000) / 1000;
    const names = Array.from({ length: KEEP + 3 }, (_, i) => i.toString(16).padStart(24, '0'));
    names.forEach((name, i) => {
      mkdirSync(join(store, name));
      writeFileSync(join(store, name, 'identity.json'), '{}');
      if (i < 3) utimesSync(join(store, name, 'identity.json'), old - i, old - i);
    });
    const removed = prune(store, names[0]);
    assert.deepEqual(removed.sort(), [names[1], names[2]].sort(), 'only day-old entries past the newest KEEP, never the entry in use');
    assert.ok(existsSync(join(store, names[0])));
  } finally { rmSync(store, { recursive: true, force: true }); }
});

// CEO, 2026-10-01: the phone is dedicated to testing; its app and runner stay installed for good.
const REMOVES_AN_APP = /(['"])(uninstall|erase)\1|devicectl[^\n]*\buninstall\b|\buninstall_app\b|ideviceinstaller|simctl[^\n]*\b(uninstall|erase)\b/i;
test('no device tool can uninstall or wipe an app on the phone', () => {
  for (const bad of ["['device', 'uninstall', 'app']", 'xcrun devicectl device uninstall app --device x', 'ideviceinstaller -U dev.richos.connect']) {  // device-cli-exempt: planted commands that prove the never-uninstall pattern catches them
    assert.match(bad, REMOVES_AN_APP, `the check must catch: ${bad}`);
  }
  const sources = deviceToolSources();
  assert.ok(sources.length >= 4);
  for (const file of sources) {
    readFileSync(file, 'utf8').split('\n').forEach((line, i) => {
      assert.doesNotMatch(line, REMOVES_AN_APP, `${file}:${i + 1} would remove an app from the test phone: ${line.trim()}`);
    });
  }
});

// CEO, 2026-10-02: only the build users get (Release) goes on the phone, and only through `rios device`.
test('only `rios device` reaches the phone: started any other way, nothing is configured, built or installed', async () => {
  await assert.rejects(main(['install'], { ...env }), /only through `rios device/);
  await assert.rejects(main(['verify', 'script'], { ...env, RICHOS_DEVICE_VERB: 'randroid' }), /only through `rios device/);
  assert.equal(configuration(env, 'install').device, env.RICHOS_IOS_DEVICE);
});

// The development markers `rios sim check-release` proves: every Debug bundle carries all, Release none.
const MARKERS = ['rios-commands', 'rios-fixture', 'rios-interactive-fixture', 'rios-appearance', 'rios-notifications',
  'rios-cards', 'compose-draft', 'Henderson proposal'];
test('a Debug bundle is refused before it reaches the phone; a Release bundle passes', () => {
  const dir = mkdtempSync(join(tmpdir(), 'release-only-'));
  try {
    const debug = join(dir, 'Debug-iphoneos', 'RichOSNative.app');  // device-cli-exempt: a synthetic Debug bundle the refusal must catch
    const release = join(dir, 'Release-iphoneos', 'RichOSNative.app');
    mkdirSync(debug, { recursive: true });
    mkdirSync(release, { recursive: true });
    writeFileSync(join(debug, 'RichOSNative'), `binary ${MARKERS.join(' ')} bytes`);
    writeFileSync(join(release, 'RichOSNative'), 'binary bytes with no development code');
    assert.throws(() => releaseOnly(debug), /Refused: .*a Debug bundle.*only the build users get/);
    assert.deepEqual(releaseOnly(release), { app: release, configuration: 'release' });
    writeFileSync(join(release, 'Partial'), MARKERS[0]);
    assert.throws(() => releaseOnly(release), /not a Release bundle/, 'some markers, not all: neither build, refused');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

// richos/mobile/perf/watch.py calls `rios device install --device ID --expect-commit SHA`.
test('--device and --expect-commit are read wherever they stand; the rest is the command', () => {
  const parsed = deviceArgs(['install', '--device', 'a'.repeat(40), '--expect-commit', 'abc1234'], { RICHOS_APPLE_TEAM: 'ABCDEFGHIJ' });
  assert.deepEqual(parsed.args, ['install']);
  assert.equal(parsed.env.RICHOS_IOS_DEVICE, 'a'.repeat(40));
  assert.equal(parsed.expect, 'abc1234');
  assert.equal(deviceArgs(['build'], env).env.RICHOS_IOS_DEVICE, env.RICHOS_IOS_DEVICE);
});

test('--expect-commit compares build trees, never commit names: same tree passes, another tree or uncommitted sources are refused', () => {
  assert.doesNotThrow(() => sameTree({ expect: 'later', wanted: 't1', head: { tree: 't1', dirty: false } }));
  assert.throws(() => sameTree({ expect: 'other', wanted: 't2', head: { tree: 't1', dirty: false } }), /freshness mismatch.*nothing was built or installed/);
  assert.throws(() => sameTree({ expect: 'x', wanted: 't1', head: { tree: 't1', dirty: true } }), /uncommitted changes/);
});

// xcodebuild finds a phone only by its hardware UDID; watch.py names it by its CoreDevice identifier.
test('the phone is handed to xcodebuild by its hardware UDID, whichever spelling named it', () => {
  const core = '11111111-2222-3333-4444-555555555555', udid = '00001111-0000222233334444';
  const devices = [{ identifier: 'AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE', hardwareProperties: { udid: '00009999-0000888877776666' } },
    { identifier: core, hardwareProperties: { udid } }];
  assert.equal(hardwareUdid(core, devices), udid, 'the CoreDevice identifier becomes the hardware UDID');
  assert.equal(hardwareUdid(core.toLowerCase(), devices), udid);
  assert.equal(hardwareUdid(udid, devices), udid, 'a hardware UDID stays itself');
  assert.equal(hardwareUdid(udid, []), udid, 'a hardware UDID devicectl did not list is still a valid destination');
  assert.throws(() => hardwareUdid(core, []), /not in `xcrun devicectl list devices`/);
});

test('a runner-only script session names the runner as its target and RichConnect nowhere, so xcodebuild hands the phone the runner alone (CEO 2026-10-03: his app is his)', () => {
  const dir = mkdtempSync(join(tmpdir(), 'xctestrun-'));
  try {
    const plist = `import plistlib,sys
t={'TestHostPath':'__TESTROOT__/Release-iphoneos/RichOSNativeUITests-Runner.app','UITargetAppPath':'__TESTROOT__/Release-iphoneos/RichOSNative.app',
'DependentProductPaths':['__TESTROOT__/Release-iphoneos/RichOSNative.app','__TESTROOT__/Release-iphoneos/RichOSNativeUITests-Runner.app'],
'EnvironmentVariables':{}}
open(sys.argv[1],'wb').write(plistlib.dumps({'RichOSNativeUITests':t}))`;
    execFileSync('python3', ['-c', plist, join(dir, 'RichOSPhysical_iphoneos26.0-arm64.xctestrun')]);
    const read = spec => JSON.parse(execFileSync('python3', ['-c',
      'import plistlib,json,sys; print(json.dumps(plistlib.loads(open(sys.argv[1],"rb").read())["RichOSNativeUITests"]))', spec], { encoding: 'utf8' }));
    const config = { isolatedLab: 'true', steps: '[]' };
    prepareSpec({ products: dir, spec: join(dir, 'full.xctestrun'), test: 'testScript', record: false, runnerOnly: false, config, env: process.env });
    const full = read(join(dir, 'full.xctestrun'));
    assert.equal(full.UITargetAppPath, `${dir}/Release-iphoneos/RichOSNative.app`);
    assert.ok(full.DependentProductPaths.some(p => p.endsWith('/RichOSNative.app')));
    prepareSpec({ products: dir, spec: join(dir, 'runner.xctestrun'), test: 'testScript', record: false, runnerOnly: true, config, env: process.env });
    const runner = read(join(dir, 'runner.xctestrun'));
    assert.equal(runner.UITargetAppPath, `${dir}/Release-iphoneos/RichOSNativeUITests-Runner.app`);
    assert.deepEqual(runner.DependentProductPaths, [`${dir}/Release-iphoneos/RichOSNativeUITests-Runner.app`]);
    assert.equal(runner.TestHostPath, `${dir}/Release-iphoneos/RichOSNativeUITests-Runner.app`);
    assert.deepEqual(runner.OnlyTestIdentifiers, ['PhysicalDeviceTests/testScript']);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

// 2026-10-04: every UI-test session left iOS's AutomationModeUI holding one stuck input client; 23 of them made
// the test iPhone stutter and fail the speed check. Each session now ends with AutomationModeUI ended, however
// the session itself ended, and a session after which it could not be ended does not pass.
test('every UI-test session on the phone ends with AutomationModeUI ended, however it ends, and fails when it cannot be', async () => {
  const mod = await import('./physical-device.mjs');
  assert.equal(typeof mod.endedSession, 'function', 'the session end exists');
  assert.equal(typeof mod.endAutomationUI, 'function', 'the AutomationModeUI end exists');
  let ends = 0;
  const end = () => { ends += 1; return { ended: [555] }; };
  // passed
  assert.deepEqual(await mod.endedSession(async () => ({ status: 0, signal: null }), end), { status: 0, signal: null, automationUI: { ended: [555] } });
  // failed (xcodebuild exit 65): still ended, and the status is the caller's to judge
  assert.equal((await mod.endedSession(async () => ({ status: 65 }), end)).status, 65);
  // timed out or interrupted (runDeviceProcess rejects): still ended, and the session's own error stands
  await assert.rejects(mod.endedSession(async () => { throw Error('Device test exceeded its time limit'); }, end), /exceeded its time limit/);
  await assert.rejects(mod.endedSession(async () => { throw Error('Device test interrupted'); }, end), /interrupted/);
  assert.equal(ends, 4, 'AutomationModeUI is ended after every one of the four sessions');
  // a passed session after which AutomationModeUI could not be ended does not pass
  const cannot = () => { throw Error("iOS's AutomationModeUI could not be ended: still running"); };
  await assert.rejects(mod.endedSession(async () => ({ status: 0 }), cannot), /could not be ended/);
  await assert.rejects(mod.endedSession(async () => { throw Error('Device test interrupted'); }, cannot), /interrupted; and after it: .*could not be ended/);

  // The one place that ends it is physical.py ios-automation-end, and its line goes into the session's log.
  const dir = mkdtempSync(join(tmpdir(), 'automation-end-'));
  try {
    const log = join(dir, 'test.log');
    writeFileSync(log, '');
    const calls = [];
    const ok = (cmd, args) => { calls.push([cmd, ...args]); return { status: 0, stdout: JSON.stringify({ ok: true, result: { ended: [555] } }), stderr: '' }; };
    assert.deepEqual(mod.endAutomationUI('00008030-000A1234', {}, log, ok), { ended: [555] });
    assert.equal(calls[0][0], 'python3');
    assert.ok(calls[0][2].endsWith('/richos/mobile/physical.py'), calls[0][2]);
    assert.deepEqual(calls[0].slice(3), ['ios-automation-end', '--device', '00008030-000A1234']);
    assert.match(readFileSync(log, 'utf8'), /AutomationModeUI ended \(pid 555\)/);
    const refused = () => ({ status: 2, stdout: '', stderr: JSON.stringify({ ok: false, error: 'AutomationModeUI (pid 555) is still running after SIGKILL' }) });
    assert.throws(() => mod.endAutomationUI('00008030-000A1234', {}, log, refused), /could not be ended: AutomationModeUI \(pid 555\) is still running/);
    assert.match(readFileSync(log, 'utf8'), /could not be ended/);
  } finally { rmSync(dir, { recursive: true, force: true }); }

  // main's one UI-test session (xcodebuild test-without-building) runs inside endedSession.
  const source = readFileSync(fileURLToPath(new URL('./physical-device.mjs', import.meta.url)), 'utf8');
  const sessions = source.match(/'test-without-building'/g) || [];
  assert.equal(sessions.length, 1, 'one place starts a UI-test session');
  assert.match(source, /endedSession\(\(\) => runDeviceProcess\('python3', \['-B', native, '--', 'xcodebuild', 'test-without-building'/);
});

test('install --push production: only on install, only production', () => {
  assert.equal(deviceArgs(['install', '--push', 'production'], env).push, 'production');
  assert.deepEqual(deviceArgs(['install', '--push', 'production'], env).args, ['install']);
  assert.equal(deviceArgs(['install'], env).push, null);
  assert.equal(pushMode('install', null), null);
  assert.equal(pushMode('install', 'production'), 'production');
  assert.throws(() => pushMode('verify', 'production'), /only for `device install`/);
  assert.throws(() => pushMode('install', 'development'), /only production/);
});

test('the ad hoc export signs the test copy and both extensions with their named profiles, manually', () => {
  const profiles = Object.fromEntries(ADHOC_SUFFIXES.map(s => [TEST_BUNDLE + s, { name: `RichOS ad hoc ${TEST_BUNDLE}${s}` }]));
  const options = adhocExportOptions('ABCDEFGHIJ', profiles);
  assert.equal(options.method, 'release-testing');
  assert.equal(options.signingStyle, 'manual');
  assert.equal(options.signingCertificate, 'Apple Distribution');
  assert.equal(options.teamID, 'ABCDEFGHIJ');
  assert.deepEqual(Object.keys(options.provisioningProfiles), [TEST_BUNDLE, `${TEST_BUNDLE}.notification-service`, `${TEST_BUNDLE}.share`]);
  assert.ok(!Object.keys(options.provisioningProfiles).includes(CEO_BUNDLE));
  delete profiles[`${TEST_BUNDLE}.share`];
  assert.throws(() => adhocExportOptions('ABCDEFGHIJ', profiles), /no ad hoc profile for dev.richos.connect.perf.share/);
});

// CEO 2026-12-13: "get the most up-to-date version installed on both of my phones". His own app is reached by one
// verb only, and only with his words.
const ORDER = 'get the most up-to-date version installed on both of my phones';
test('install-ceo-app needs his words; no other command takes them; refused before anything is configured or touched', async () => {
  assert.equal(ceoOrder('install-ceo-app', `  ${ORDER} `), ORDER);
  assert.throws(() => ceoOrder('install-ceo-app', null), /only on his order/);
  assert.throws(() => ceoOrder('install-ceo-app', 'yes'), /only on his order/);
  assert.equal(ceoOrder('install', null), null);
  for (const command of ['install', 'build', 'verify', 'stamp']) assert.throws(() => ceoOrder(command, ORDER), /only for `device install-ceo-app`/);
  assert.equal(deviceArgs(['install-ceo-app', '--ceo-order', ORDER, '--device', 'X'], env).order, ORDER);
  assert.deepEqual(deviceArgs(['install-ceo-app', '--ceo-order', ORDER], env).args, ['install-ceo-app']);
  assert.equal(configuration(env, 'install-ceo-app').device, env.RICHOS_IOS_DEVICE);
  // No RICHOS_APPLE_TEAM: had the order check not come first, the refusal would name the team instead.
  await assert.rejects(main(['install-ceo-app'], { RICHOS_DEVICE_VERB: 'rios' }), /only on his order/);
  await assert.rejects(main(['install-ceo-app', '--ceo-order', ORDER], { ...env }), /only through `rios device/);
  await assert.rejects(main(['install', '--ceo-order', ORDER], { ...env, RICHOS_DEVICE_VERB: 'rios' }), /only for `device install-ceo-app`/);
  await assert.rejects(main(['install-ceo-app', '--ceo-order', ORDER, '--push', 'production'], { ...env, RICHOS_DEVICE_VERB: 'rios' }), /only for `device install`/);
});

// A stand-in devicectl: writes the JSON each read asks for, and records every call.
function fakePhone({ app, files, filesFail = false }) {
  const calls = [];
  const run = (tool, args) => {
    calls.push([tool, ...args].join(' '));
    const out = args[args.indexOf('--json-output') + 1];
    if (args[3] === 'apps') writeFileSync(out, JSON.stringify({ result: { apps: app ? [app] : [] } }));
    else if (filesFail) throw Error('ERROR: The specified domain is not available\nmore');
    else writeFileSync(out, JSON.stringify({ result: { files } }));
  };
  return { run, calls };
}
const file = (relativePath, size, lastModDate, type = 'file') => ({ relativePath, metadata: { size, lastModDate }, resources: { isDirectory: type === 'directory' } });

test('his app is read back by version, build number and the names, sizes and times of his data files; nothing is opened', () => {
  const app = { bundleIdentifier: CEO_BUNDLE, version: '1.0.0', bundleVersion: '1', builtByDeveloper: true };
  const files = [file('.', 0, '2026-10-01T00:00:00Z', 'directory'), file('Library', 0, '2026-10-01T00:00:00Z', 'directory'),
    file('.com.apple.mobile_container_manager.metadata.plist', 598, '2026-10-03T07:42:55.000Z'),
    file('Library/SplashBoard/Snapshots/dev.richos.connect - {DEFAULT GROUP}/4619@2x.ktx', 40000, '2026-12-12T20:00:00Z'),
    file('Library/state.json', 2048, '2026-12-12T20:00:00Z'), file('Documents/a', 100, '2026-12-01T00:00:00Z')];
  const phone = fakePhone({ app, files });
  const read = ceoAppOnPhone('DEV', phone.run);
  assert.deepEqual([read.installed, read.version, read.build, read.developerSigned, read.dataFiles, read.dataBytes], [true, '1.0.0', '1', true, 2, 2148]);
  assert.equal(read.files.length, 3, "the container itself, iOS's own metadata file and its launch snapshots are not his files");
  assert.equal(phone.calls.length, 2);
  assert.ok(phone.calls.every(c => c.startsWith('xcrun devicectl device info ') && c.includes(`--device DEV`) && c.includes(CEO_BUNDLE)), phone.calls);
  assert.ok(!phone.calls.some(c => /\b(launch|install|uninstall|copy|process)\b/.test(c)), phone.calls);
  const absent = ceoAppOnPhone('DEV', fakePhone({ app: null }).run);
  assert.deepEqual(absent, { bundle: CEO_BUNDLE, installed: false });
  const unlisted = ceoAppOnPhone('DEV', fakePhone({ app, filesFail: true }).run);
  assert.equal(unlisted.files, null);
  assert.equal(unlisted.filesUnreadable, 'ERROR: The specified domain is not available');
});

test('his data counts as kept only when his files are all still there and some predate the install', () => {
  const at = Date.parse('2026-12-13T14:00:00Z');
  const old = [{ path: 'Library/state.json', bytes: 2048, modified: '2026-12-12T20:00:00Z', directory: false }];
  const before = { files: old };
  assert.equal(ceoDataKept(before, { files: old }, at).kept, true);
  assert.match(ceoDataKept(before, { files: old }, at).why, /1 of his files predate the install; all 1 files listed before are still there/);
  // listed only after (the phone would not list it before): the older files are still the proof
  assert.equal(ceoDataKept({ files: null }, { files: old }, at).kept, true);
  // a fresh container: only files the install's moment wrote
  const fresh = [{ path: 'Library/Preferences/x.plist', bytes: 10, modified: '2026-12-13T14:00:05Z', directory: false }];
  assert.match(ceoDataKept({ files: null }, { files: fresh }, at).why, /no file in his data container is older than the install/);
  assert.match(ceoDataKept(before, { files: fresh }, at).why, /1 of his files are gone after the install: Library\/state\.json/);
  assert.match(ceoDataKept(before, { files: null, filesUnreadable: 'denied' }, at).why, /could not be listed after the install \(denied\)/);
});

test('the build of his app uses the project\'s own identity; the test copy\'s identity is used everywhere else', () => {
  const source = readFileSync(fileURLToPath(new URL('./physical-device.mjs', import.meta.url)), 'utf8');
  assert.match(source, /const identity = own \? \[\] : \[`RICHOS_BUNDLE_ID=\$\{TEST_BUNDLE\}`, `RICHOS_APP_DISPLAY_NAME=\$\{TEST_NAME\}`, \.\.\.TEST_COPY_ENTITLEMENTS\];/);
  assert.match(source, /bundle: own \? CEO_BUNDLE : TEST_BUNDLE/);
  assert.match(source, /\} else testCopyOnly\(bundleIdOf\(app\)\);/);
  // `own` comes from his words alone
  assert.match(source, /const order = ceoOrder\(command, parsed\.order\);[^\n]*\n  const own = order !== null;/);
  const rios = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'bin/rios'), 'utf8');
  const verb = rios.slice(rios.indexOf('    install-ceo-app)'), rios.indexOf('    *) exec "${HOLD[@]}"'));
  assert.match(verb, /--ceo-order/);
  assert.match(verb, /shipgate\.py" check --platform ios --checkout "\$HERE"/);
  assert.ok(verb.indexOf('shipgate.py') < verb.indexOf('exec "${HOLD[@]}"'), 'the speed gate runs before the phone is held');
});
