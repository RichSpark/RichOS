#!/usr/bin/env bash
# run-tests: inputs richos/app/native/splash richos/app/ui/openings-catalog.js richos/app/src-tauri/tauri.conf.json
# run-tests: covers richos/app/native/splash/packs.json richos/app/native/splash/player.m richos/app/native/splash/render.swift richos/app/native/splash/render-packs.sh richos/app/native/splash/write-still.m richos/app/native/splash/starter/midnight-suede.bar.json richos/app/native/splash/starter/ruled-standard.bar.json richos/app/native/splash/starter/midnight-suede.still.png richos/app/native/splash/starter/ruled-standard.still.png
set -euo pipefail
app="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$app" <<'PY'
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

app = Path(sys.argv[1])
native = app / "native/splash"
authored = json.loads((app / "ui/openings-catalog.js").read_text().split("=", 1)[1].strip().removesuffix(";"))
manifest = json.loads((native / "packs.json").read_text())
starter = {"ruled-standard", "midnight-suede"}
assert set(manifest) | starter | {"edition-update"} == {opening["id"] for opening in authored["openings"]}
assert all(0 < v["bytes"] < 50_000_000 and re.fullmatch("[a-f0-9]{64}", v["sha256"]) for v in manifest.values())
def bar_in_view(bar):
    x, y, width, height = bar
    return 0 <= x < x + width <= 1400 and 0 <= y < y + height <= 852

assert all(bar_in_view(v["bar"]) for v in manifest.values())
config = json.loads((app / "src-tauri/tauri.conf.json").read_text())["bundle"]["resources"]
for name in starter:
    movie = native / "starter" / (name + ".mp4")
    bar = movie.with_suffix(".bar.json")
    still = movie.with_suffix(".still.png")
    with movie.open("rb") as pack:
        assert pack.read(8)[4:] == b"ftyp"
    assert bar_in_view(json.loads(bar.read_text()))
    assert still.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n", f"{still.name}: the launch reads this still instead of decoding"
    for file in (movie, bar, still):
        assert config["../native/splash/starter/" + file.name] == "Splash/" + file.name
    if shutil.which("ffprobe"):
        video, = json.loads(subprocess.check_output([
            "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
            "stream=codec_name,width,height,avg_frame_rate,nb_frames,duration", "-of", "json", str(movie),
        ]))["streams"]
        assert [video[k] for k in ("codec_name", "width", "height", "avg_frame_rate", "nb_frames", "duration")] == [
            "h264", 2800, 1704, "60/1", "180", "3.000000",
        ]
print("Every authored opening has a bundled pack, a verified download or a version-specific export.")
PY
bash -n "$app/native/splash/render-packs.sh"
if [ "$(uname -s)" = Darwin ]; then
    scratch="$(mktemp -d "${TMPDIR:?}/richos-splash-assets.XXXXXXXX")"
    trap 'rm -rf "$scratch"' EXIT
    xcrun clang -fobjc-arc -mmacosx-version-min=13.0 -Wno-deprecated-declarations \
        -framework AppKit -framework AVFoundation -framework AudioToolbox -framework CoreAudio \
        -framework CoreMedia -framework CoreVideo -framework ImageIO -framework QuartzCore -framework VideoToolbox \
        -I "$app/native/splash" -x objective-c -o "$scratch/prepare" - <<'C'
#import "player.m"
#include <assert.h>
#include <stddef.h>

static void cueFollowsTheHostClock(void) {
    float authored[] = {1, 2, 3, 4, 5, 6};
    float output[2][4];
    AudioBufferList *buffers = calloc(1, offsetof(AudioBufferList, mBuffers) + 2 * sizeof(AudioBuffer));
    assert(buffers);
    buffers->mNumberBuffers = 2;
    for (int i = 0; i < 2; i++) {
        buffers->mBuffers[i] = (AudioBuffer){1, sizeof(output[i]), output[i]};
    }
    RichSplashPCM cue = {.channels = {authored, authored}, .frames = 6, .ticksPerFrame = 1};
    AudioTimeStamp time = {.mHostTime = 100, .mFlags = kAudioTimeStampHostTimeValid};

    // The output is already running before video commits its host-time anchor.
    renderCue(&cue, NULL, &time, 0, 4, buffers);
    assert(output[0][0] == 0 && output[0][3] == 0 && atomic_load(&cue.progress) == 0);
    atomic_store(&cue.start, 103);
    renderCue(&cue, NULL, &time, 0, 4, buffers);
    assert(output[0][2] == 0 && output[0][3] == 1 && atomic_load(&cue.progress) == 1);
    time.mHostTime = 104;
    renderCue(&cue, NULL, &time, 0, 4, buffers);
    assert(output[0][0] == 2 && output[0][3] == 5 && atomic_load(&cue.progress) == 5);
    time.mHostTime = 108;
    renderCue(&cue, NULL, &time, 0, 4, buffers);
    assert(output[1][0] == 6 && output[1][1] == 0 && atomic_load(&cue.progress) == cue.frames);

    atomic_store(&cue.progress, 0);
    time.mHostTime = 110;
    renderCue(&cue, NULL, &time, 0, 4, buffers);
    assert(atomic_load(&cue.late) && atomic_load(&cue.progress) == 0);
    assert(output[0][0] == 0 && output[0][3] == 0);
    free(buffers);
}

static NSData *pixels(CGImageRef image) {
    NSMutableData *data = [NSMutableData dataWithLength:StillWidth * StillHeight * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(data.mutableBytes, StillWidth, StillHeight, 8, StillWidth * 4,
                                                 space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextDrawImage(context, CGRectMake(0, 0, StillWidth, StillHeight), image);
    CGContextRelease(context);
    CGColorSpaceRelease(space);
    return data;
}

// The shipped still is the frame the movie reaches when the still is hidden, so the
// handoff from picture to movie cannot jump.
static void stillMatchesFrame48(NSString *movie, NSString *still) {
    CGImageRef shipped = copyStillFromFile(still);
    CGImageRef decoded = copyStillFromMovie([AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:movie] options:nil]);
    if (!shipped || !decoded) {
        fprintf(stderr, "%s: no 1400 x 852 still, or no frame 48 to compare it with\n", still.UTF8String);
        exit(1);
    }
    NSData *a = pixels(shipped), *b = pixels(decoded);
    const uint8_t *p = a.bytes, *q = b.bytes;
    uint64_t total = 0;
    int worst = 0;
    for (NSUInteger i = 0; i < a.length; i++) {
        int d = abs((int)p[i] - (int)q[i]);
        total += d;
        if (d > worst) worst = d;
    }
    double mean = (double)total / a.length;
    if (mean > 2.0 || worst > 32) {
        fprintf(stderr, "%s differs from its movie's frame 48 (mean %.2f, worst %d): run write-still.m again\n",
                still.UTF8String, mean, worst);
        exit(1);
    }
    CGImageRelease(shipped);
    CGImageRelease(decoded);
}

static id preparedStill(void *player) {
    return [(__bridge RichSplashPlayer *)player valueForKey:@"stillImage"];
}

// A downloaded pack without a still decodes it once and keeps it; a bundled one is never written to.
static void missingStillIsKeptOnlyWhenAllowed(const char *movie, NSString *scratch) {
    for (int keep = 1; keep >= 0; keep--) {
        NSString *still = [scratch stringByAppendingPathComponent:
            [NSString stringWithFormat:@"pack-%d.still.png", keep]];
        void *player = richos_splash_prepare(movie, 180, still.fileSystemRepresentation, keep, NULL, NULL, NULL, NULL);
        assert(player && preparedStill(player));
        richos_splash_discard_prepared(player);
        BOOL written = NO;
        // The kept still lands within 5 s; the refused one gets a second to appear wrongly.
        for (int i = 0; i < (keep ? 100 : 20) && !written; i++) {
            written = [NSFileManager.defaultManager fileExistsAtPath:still];
            if (!written) usleep(50000);
        }
        if (written != keep) {
            fprintf(stderr, "a missing still was %s with keep_still=%d\n", written ? "written" : "not written", keep);
            exit(1);
        }
    }
}

int main(int argc, char **argv) {
    cueFollowsTheHostClock();
    NSString *scratch = [NSString stringWithUTF8String:argv[1]];
    for (int i = 2; i < argc; i++) {
        NSString *movie = [NSString stringWithUTF8String:argv[i]];
        NSString *still = [movie.stringByDeletingPathExtension stringByAppendingPathExtension:@"still.png"];
        stillMatchesFrame48(movie, still);
        void *player = richos_splash_prepare(argv[i], 180, still.fileSystemRepresentation, false, NULL, NULL, NULL, NULL);
        if (!player || !preparedStill(player)) {
            fprintf(stderr, "Cannot prepare the first video samples and the still of %s\n", argv[i]);
            return 1;
        }
        richos_splash_discard_prepared(player);
        NSString *written = [scratch stringByAppendingPathComponent:@"written.still.png"];
        if (!richos_splash_write_still(argv[i], written.fileSystemRepresentation)) {
            fprintf(stderr, "Cannot write the still of %s\n", argv[i]);
            return 1;
        }
        stillMatchesFrame48(movie, written);
    }
    missingStillIsKeptOnlyWhenAllowed(argv[2], scratch);
    puts("Each bundled still is its movie's frame 48; a missing one is decoded, and kept only for a downloaded pack.");
}
C
    "$scratch/prepare" "$scratch" "$app/native/splash/starter/"{ruled-standard,midnight-suede}.mp4
    xcrun clang -fobjc-arc -mmacosx-version-min=13.0 -Wno-deprecated-declarations \
        -I "$app/native/splash" -fsyntax-only "$app/native/splash/write-still.m"
    xcrun swiftc -parse-as-library -typecheck "$app/native/splash/render.swift"
fi
