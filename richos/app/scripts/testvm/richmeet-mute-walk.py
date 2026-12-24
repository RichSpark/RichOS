#!/usr/bin/env python3
"""Measure the packaged microphone watcher's view of a muted RichMeet track.

Run with run-walk.py --bundle ZIP --no-audio ... -- richmeet-mute-walk.py
--media-js PATH/TO/media.js --out DIR. Use a copy of the released browser
module. BlackHole, the loopback page and the browsers run only in this guest.
No meeting, remote peer, physical inputs or recording are needed.
"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from relaunch import guest  # noqa: E402

PAGE = r"""<!doctype html><title>Microphone input check</title>
<script type="module">
import {Devices} from './media.js'
const report = state => fetch('/probe-' + state, {cache:'no-store'})
const delay = ms => new Promise(resolve=>setTimeout(resolve,ms))
async function run(warm = false) {
  const devices = new Devices(()=>{},()=>{})
  const local = new RTCPeerConnection(), remote = new RTCPeerConnection()
  const playback = new Audio()
  remote.ontrack = ({track}) => { playback.srcObject = new MediaStream([track]) }
  try {
    await devices.enable('mic')
    const mic = devices.real.mic
    if (!mic || !mic.enabled || !mic.label.includes('BlackHole')) throw Error('input')
    local.addTrack(mic, devices.stream)
    // Exchange complete descriptions. A slow receiver can otherwise drop
    // every trickled candidate before it has a remote description.
    async function collect(peer, description) {
      await peer.setLocalDescription(description)
      for(let i=0;i<80 && peer.iceGatheringState!=='complete';i++) await delay(100)
      if (peer.iceGatheringState!=='complete') throw Error('gather')
      return peer.localDescription
    }
    const offer = await collect(local, await local.createOffer())
    await remote.setRemoteDescription(offer)
    const answer = await collect(remote, await remote.createAnswer())
    await local.setRemoteDescription(answer)
    for(let n=0;n<100 && local.connectionState!=='connected';n++) await delay(150)
    if (local.connectionState!=='connected') {
      const describe = peer => [
        peer.iceConnectionState,peer.connectionState,
        (peer.localDescription.sdp.match(/^a=candidate:/gm)||[]).length,
        (peer.localDescription.sdp.match(/\.local /g)||[]).length
      ].join('-')
      await report('diagnosis-'+describe(local)+'-'+describe(remote))
      throw Error('connect')
    }
    await playback.play()
    if(warm)return
    for(const phase of ['live','muted','resumed']) {
      if(playback.paused || !playback.srcObject?.active)throw Error('playback')
      if (phase !== 'live') devices.toggle('mic')
      if (local.connectionState!=='connected' || mic.readyState!=='live' ||
          mic.enabled !== (phase!=='muted')) throw Error('track')
      await report(phase)
      for(let n=0;n<240;n++){
        const advance=await fetch('/next-'+phase,{cache:'no-store'})
        if(advance.ok)break
        if(n===239) throw Error('timeout')
        await delay(500)
      }
      if (local.connectionState!=='connected' || mic.readyState!=='live' ||
          mic.enabled !== (phase!=='muted')) throw Error('track')
    }
  } finally {
    playback.pause()
    playback.srcObject=null
    local.close()
    remote.close()
    devices.close()
  }
  await report('ended')
}
async function start() {
  if(location.search==='?prepared'){
    await run(true)
    await report('armed')
    const start = await fetch('/next-armed',{cache:'no-store'})
    if(!start.ok)throw Error('timeout')
  }
  await run()
}
start().catch(e=>report('failed-'+(['input','gather','connect','track','timeout','playback'].includes(e.message)?e.message:'browser')))
</script>"""


# This guest-only server exposes a single bit. It cannot serve the receipt.
WAIT_FOR_PREPARED = """
import http.server, sys, time
from pathlib import Path
class CallPage(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path != '/next-armed':
            return super().do_GET()
        end = time.monotonic() + 120
        while not Path(sys.argv[1]).is_file():
            if time.monotonic() >= end:
                return self.send_error(504)
            time.sleep(0.04)
        self.send_response(204)
        self.end_headers()
http.server.ThreadingHTTPServer(('127.0.0.1',18791),CallPage).serve_forever()
"""


def checked_inputs(info):
    if info.get('before') != [] or info.get('ended') != []:
        raise RuntimeError('Unexpected capture before or after the test')
    live = info.get('live')
    if not live or 'unattributed' in live or info.get('muted') != live or info.get('resumed') != live:
        raise RuntimeError('The same browser must keep input active through mute and unmute')


def bundle_identity(g, path):
    quoted = shlex.quote(path)
    version = g('/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" '
                + quoted + '/Contents/Info.plist')
    signing = g('codesign -dv --verbose=4 ' + quoted + ' 2>&1')
    digest = re.search(r'^CDHash=([0-9a-f]{40})$', signing, re.MULTILINE)
    if not digest or not version:
        raise RuntimeError('Could not identify the signed app under test')
    return {'version': version, 'cdhash': digest.group(1)}


def push(vm, path, dest):
    subprocess.run([HERE / 'guest.sh', vm, '--push', path, dest], check=True, timeout=150)


def virtual_devices(vm, payload):
    """BlackHole in the guest: 2ch as its default input, 16ch as its default output. Each is an input
    and an output at once, as the sound device of a headset can be."""
    lab, q = Path('/Volumes/E1TB/caches/richos-mac-call-lab'), shlex.quote
    for item in ('BlackHole2ch-0.6.1.pkg', 'BlackHole16ch-0.6.1.pkg', 'bin/mac-audio-lab'):
        push(vm, lab / item, payload + '/')
    guest(vm, 'cd ' + q(payload) + ' && sudo -n installer -pkg BlackHole2ch-0.6.1.pkg -target /'
          ' && sudo -n installer -pkg BlackHole16ch-0.6.1.pkg -target /', 180)
    guest(vm, 'sudo -n killall coreaudiod; sleep 4')
    guest(vm, 'cd ' + q(payload) + ' && chmod +x mac-audio-lab && ./mac-audio-lab default-input "BlackHole 2ch"'
          ' && ./mac-audio-lab default-output "BlackHole 16ch"')
    print('Virtual devices ready', flush=True)


def main():
    p = argparse.ArgumentParser()
    p.add_argument('vm')
    p.add_argument('--media-js', required=True, type=Path)
    p.add_argument('--out', required=True, type=Path)
    p.add_argument('--browser', choices=['Chrome', 'Safari'])
    exercise(p.parse_args())


def exercise(a, on_phase=None, app=None, app_log_path=None):
    if not re.fullmatch(r'walk-[0-9a-f]{12}', a.vm):
        raise ValueError('requires a disposable run-walk guest')
    a.out.mkdir(parents=True, exist_ok=True)
    spec = importlib.util.spec_from_file_location('browser_page', HERE / 'browser-page-walk.py')
    browser = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(browser)
    walk = browser.Walk(a)
    g = walk.g
    q = shlex.quote
    app_log = q(app_log_path or walk.payload + '/app.log')
    marker = g('grep -m1 "meeting notes: companion" ' + app_log)
    companion = marker.split('meeting notes: companion', 1)[1].strip().split('/Contents/MacOS/')[0]
    watcher = q(companion + '/Contents/MacOS/richos-companion')
    g('test -x ' + watcher)
    site = walk.payload + '/mic-site'
    g('mkdir -p ' + q(site))
    virtual_devices(a.vm, walk.payload)
    push(a.vm, a.media_js, site + '/media.js')
    g('cd ' + q(site) + ' && printf %s ' + q(PAGE) + ' > index.html')
    prepared = getattr(a, 'prepared_path', None)
    server = ('-c ' + q(WAIT_FOR_PREPARED) + ' ' + q(prepared)) if prepared else '-m http.server 18791 --bind 127.0.0.1'
    g('cd ' + q(site) + '; nohup python3 -u ' + server + ' >>../mic.log 2>&1 </dev/null &')
    g('curl -fsS --retry 4 --retry-connrefused http://127.0.0.1:18791/ >/dev/null')
    bundle = [app] if app else g('find ' + q(walk.payload) + ' -maxdepth 1 -name "*.app" -type d -print').splitlines()
    if len(bundle) != 1:
        raise RuntimeError('Expected one signed application in the guest payload')
    result = {'app': bundle_identity(g, bundle[0]),
              'module': hashlib.sha256(a.media_js.read_bytes()).hexdigest(), 'browsers': {}}

    def sample():
        trace = g('(sleep 3 | ' + watcher + ' watch --trace) 2>&1 | grep trace | head -1 || true')
        processes = json.loads(trace)['processes']
        return sorted(item.get('bundleId') or 'unattributed' for item in processes if item['in'])

    def report():
        (a.out / 'result.json').write_text(json.dumps(result, indent=2) + '\n')

    def permission(app):
        for name in ['UserNotificationCenter', app, 'CoreServicesUIAgent']:
            args = [HERE / 'ax.sh', a.vm]
            tree = subprocess.run([*args, 'tree', '--app', name, '--depth', '25', '--json'],
                                  text=True, capture_output=True, timeout=40).stdout
            local = 'local network' in tree.lower() and app.lower() in tree.lower()
            if 'microphone' not in tree.lower() and not local:
                continue
            for label in ['Allow', 'Allow While Visiting', 'Allow this time', 'OK']:
                if '"' + label + '"' in tree:
                    click = subprocess.run([*args, 'click', '--app', name, '--title', label, '--role',
                                            'AXButton', '--first'], capture_output=True, timeout=35)
                    if not click.returncode:
                        print(app, 'allowed', 'local network' if local else 'microphone', flush=True)
                    return

    for name in ([a.browser] if a.browser else ['Chrome', 'Safari']):
        app = 'Google Chrome' if name == 'Chrome' else 'Safari'
        if name == 'Chrome':
            walk.chrome()
        root = 'cd ' + q(site) + '; '
        log = q(walk.payload + '/mic.log')
        g(root + 'rm -f next-live next-muted next-resumed; : > ' + log)
        info = result['browsers'][name] = {}
        info['before'] = sample()
        if info['before']:
            raise RuntimeError('Another guest input was active before the test')
        if on_phase and not prepared:
            on_phase('before', info)
        print(name, 'starting', flush=True)
        try:
            g('open -a ' + q(app) + ' ' + q('http://127.0.0.1:18791/' + ('?prepared' if prepared else '')))
            phases = ['live', 'muted', 'resumed', 'ended']
            for phase in (['armed'] if prepared else []) + phases:
                deadline = time.monotonic() + 85
                while True:
                    replies = g('grep "GET /probe-" ' + log + ' || true')
                    failed = re.search(r'/probe-failed-([a-z]+)', replies)
                    if failed or time.monotonic() > deadline:
                        diagnostic = re.search(r'/probe-diagnosis-([a-z0-9-]+)', replies)
                        if diagnostic:
                            print('ICE and connection states, candidate and mDNS counts', diagnostic.group(1))
                        reason = failed.group(1) if failed else 'timeout'
                        raise RuntimeError(f'{name} did not reach {phase} ({reason})')
                    if '/probe-' + phase in replies:
                        break
                    if phase in ('live', 'armed'):
                        permission(app)
                    time.sleep(1)
                # Let the updater walk start the restart-notice capture as
                # soon as the browser confirms it closed the call.
                if phase == 'ended' and on_phase:
                    on_phase(phase, info)
                time.sleep(12 if phase == 'muted' else 3)
                info[phase] = sample()
                print(name, phase, info[phase], flush=True)
                report()
                if phase == 'armed':
                    if info[phase]:
                        raise RuntimeError('Safari kept the microphone after warmup')
                    on_phase(phase, info)
                elif phase != 'ended':
                    if on_phase:
                        on_phase(phase, info)
                    g(root + 'touch next-' + phase)
            checked_inputs(info)
        finally:
            g('osascript -e ' + q('tell application "' + app + '" to quit') + ' || true')
        report()
    return result


if __name__ == '__main__':
    main()
