#!/usr/bin/env bash
# run-tests: no-host-screen: the native fixture checks local splash frames and stubbed sound playback without launching RichOS or opening a window
# run-tests: inputs richos/app/native/sound.h richos/app/native/splash richos/app/native/notifications/chat.m richos/app/ui/assets/sounds/two-note.wav richos/app/ui/openings-catalog.js richos/app/src-tauri/tauri.conf.json
# run-tests: covers richos/app/native/sound.h richos/app/native/notifications/chat.m richos/app/native/splash/packs.json richos/app/native/splash/player.m richos/app/native/splash/render.swift richos/app/native/splash/render-packs.sh richos/app/native/splash/write-still.m richos/app/native/splash/starter/midnight-suede.bar.json richos/app/native/splash/starter/ruled-standard.bar.json richos/app/native/splash/starter/midnight-suede.frame0.png richos/app/native/splash/starter/ruled-standard.frame0.png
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
    still = movie.with_suffix(".frame0.png")
    with movie.open("rb") as pack:
        assert pack.read(8)[4:] == b"ftyp"
    assert bar_in_view(json.loads(bar.read_text()))
    assert still.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n", f"{still.name}: the launch shows this frame zero instead of decoding it"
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
        -framework AppKit -framework UserNotifications -framework AVFoundation -framework AudioToolbox -framework CoreAudio \
        -framework CoreMedia -framework CoreVideo -framework ImageIO -framework QuartzCore -framework VideoToolbox \
        -I "$app/native/splash" -x objective-c -o "$scratch/prepare" - <<'C'
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AppKit/AppKit.h>
#import <UserNotifications/UserNotifications.h>
#import <CoreAudio/CoreAudio.h>
#include <assert.h>

// Never open a real device. Even construction of a playback unit can cause
// macOS to ask for the microphone before the app has configured its buses.
static int direct, systemSounds, nonUI;
static BOOL duplex, refuseSound;
static AVAuthorizationStatus micStatus = AVAuthorizationStatusNotDetermined;
@interface FreshInstall : NSObject
@end
@implementation FreshInstall
+ (AVAuthorizationStatus)authorizationStatusForMediaType:(AVMediaType)type {
    return micStatus;
}
@end
#define AVCaptureDevice FreshInstall
#define AudioComponentFindNext(prev, description) ((AudioComponent)1)
#define AudioComponentInstanceNew(component, unit) (++direct, -1)
static OSStatus defaultOutput(AudioObjectID object, const AudioObjectPropertyAddress *address, void *output) {
    assert(object == kAudioObjectSystemObject && address->mSelector == kAudioHardwarePropertyDefaultOutputDevice);
    *(AudioDeviceID *)output = 42;
    return noErr;
}
static OSStatus inputStreams(AudioObjectID object, const AudioObjectPropertyAddress *address, UInt32 *size) {
    assert(object == 42 && address->mSelector == kAudioDevicePropertyStreams);
    assert(address->mScope == kAudioDevicePropertyScopeInput);
    *size = duplex ? sizeof(AudioStreamID) : 0;
    return noErr;
}
#define AudioObjectGetPropertyData(obj, addr, n, q, len, out) defaultOutput(obj, addr, out)
#define AudioObjectGetPropertyDataSize(obj, addr, n, q, out) inputStreams(obj, addr, out)
#define AudioServicesCreateSystemSoundID(url, sound) (++systemSounds, *(sound) = 57, refuseSound ? -1 : noErr)
static OSStatus setProperty(UInt32 key, UInt32 size, const void *id, UInt32 bytes, const void *value) {
    assert(key == kAudioServicesPropertyIsUISound && size == sizeof(SystemSoundID));
    assert(*(const SystemSoundID *)id == 57 && bytes == sizeof(UInt32) && *(const UInt32 *)value == 0);
    ++nonUI;
    return noErr;
}
#define AudioServicesSetProperty setProperty
#define AudioServicesPlaySystemSoundWithCompletion(sound, block) (block)()
#define AudioServicesDisposeSystemSoundID(sound) ((void)0)
@interface TestPlayer : AVAudioPlayer
@end
@implementation TestPlayer
+ (instancetype)alloc { ++direct; return nil; }
@end
#define AVAudioPlayer TestPlayer
#import "player.m"
#import "../notifications/chat.m"
void richos_open_chat_notification(const char *thread) {}
void richos_chat_clock_changed(void) {}
void richos_chat_notification_observation(unsigned int event) {}
#import <objc/runtime.h>
#include <assert.h>
#include <stddef.h>

// AppKit sends these before the web view exists. No real window or posted input.
@interface LaunchKey : NSObject
@property(nonatomic, weak) NSWindow *window;
@property(nonatomic) unsigned short keyCode;
@property(nonatomic) NSEventModifierFlags modifierFlags;
@property(nonatomic) BOOL isARepeat;
@end
@implementation LaunchKey
- (BOOL)isKeyWindow { return YES; }
- (id)attachedSheet { return nil; }
- (id)firstResponder { return nil; }
@end

static void earlyHomeKeys(void) {
    LaunchKey *event = [LaunchKey new];
    NSWindow *window = (id)event;
    event.window = window;
    for (NSNumber *key in @[@36, @49, @76]) {
        event.keyCode = key.unsignedShortValue;
        RichSplashKeys *keys = [RichSplashKeys new];
        assert(![keys accept:(id)event inWindow:nil]);
        event.modifierFlags = NSEventModifierFlagCommand;
        assert(![keys accept:(id)event inWindow:window]);
        event.modifierFlags = 0;
        event.isARepeat = YES;
        assert(![keys accept:(id)event inWindow:window]);
        event.isARepeat = NO;
        assert(![keys take]);
        assert([keys accept:(id)event inWindow:window]);
        assert([keys accept:(id)event inWindow:window]);
        assert([keys take]);
        assert(![keys take]);
    }
}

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

// The movie's frame zero, decoded here independently of the player's own functions.
static CGImageRef copyFrameZero(NSString *movie) CF_RETURNS_RETAINED {
    AVAssetImageGenerator *images = [AVAssetImageGenerator assetImageGeneratorWithAsset:
        [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:movie] options:nil]];
    images.requestedTimeToleranceBefore = kCMTimeZero;
    images.requestedTimeToleranceAfter = kCMTimeZero;
    CMTime actual = kCMTimeInvalid;
    CGImageRef image = [images copyCGImageAtTime:kCMTimeZero actualTime:&actual error:NULL];
    if (!image || CMTimeCompare(actual, kCMTimeZero) != 0) {
        fprintf(stderr, "%s: cannot decode its frame zero\n", movie.UTF8String);
        exit(1);
    }
    return image;
}

// The window's first picture is the movie's frame zero, so a start begins where the
// opening is authored to begin and the movie takes over from it without a jump.
static void isFrameZero(CGImageRef image, NSString *movie, const char *what) {
    if (!image) {
        fprintf(stderr, "%s of %s: no 1400 x 852 picture\n", what, movie.UTF8String);
        exit(1);
    }
    CGImageRef zero = copyFrameZero(movie);
    NSData *a = pixels(image), *b = pixels(zero);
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
        fprintf(stderr, "%s of %s is not its movie's frame zero (mean %.2f, worst %d): run write-still.m again\n",
                what, movie.UTF8String, mean, worst);
        exit(1);
    }
    CGImageRelease(zero);
}

static void stillIsFrameZero(NSString *movie, NSString *still, const char *what) {
    CGImageRef shipped = copyStillFromFile(still);
    isFrameZero(shipped, movie, what);
    CGImageRelease(shipped);
}

static id preparedStill(void *player) {
    return [(__bridge RichSplashPlayer *)player valueForKey:@"stillImage"];
}

// A still taken from the movie reaches the player on the main thread, when it is decoded.
static id awaitedStill(void *player) {
    for (int i = 0; i < 100 && !preparedStill(player); i++) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
    return preparedStill(player);
}

// The picture that makes the kept renderer change to a small decoder must be one it can decode.
static void smallPictureDecodes(void) {
    CMSampleBufferRef small = copySmallPicture();
    VTDecompressionSessionRef session = NULL;
    __block size_t width = 0, height = 0;
    if (small && VTDecompressionSessionCreate(NULL, CMSampleBufferGetFormatDescription(small), NULL, NULL, NULL,
                                              &session) == noErr) {
        VTDecompressionSessionDecodeFrameWithOutputHandler(session, small, 0, NULL,
            ^(OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime time, CMTime duration) {
                (void)flags; (void)time; (void)duration;
                if (status != noErr || !image) return;
                width = CVPixelBufferGetWidth(image);
                height = CVPixelBufferGetHeight(image);
            });
        VTDecompressionSessionWaitForAsynchronousFrames(session);
        VTDecompressionSessionInvalidate(session);
        CFRelease(session);
    }
    if (small) CFRelease(small);
    if (width != 128 || height != 128) {
        fprintf(stderr, "the small picture does not decode (%zu by %zu)\n", width, height);
        exit(1);
    }
}

// The first sample the prepared player hands the display layer is the movie's frame zero,
// and it is the same picture as the still the window shows before it.
static void movieStartsAtFrameZero(void *handle, NSString *movie) {
    RichSplashPlayer *player = (__bridge RichSplashPlayer *)handle;
    Ivar preroll = class_getInstanceVariable(RichSplashPlayer.class, "_preroll");
    CMSampleBufferRef first = ((CMSampleBufferRef *)((uint8_t *)(__bridge void *)player + ivar_getOffset(preroll)))[0];
    if (!first || CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(first), kCMTimeZero) != 0) {
        fprintf(stderr, "%s: the movie's first sample is not frame zero\n", movie.UTF8String);
        exit(1);
    }
    __block CGImageRef decoded = NULL;
    VTDecompressionSessionRef session = NULL;
    NSDictionary *bgra = @{(__bridge id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)};
    assert(VTDecompressionSessionCreate(NULL, CMSampleBufferGetFormatDescription(first), NULL,
                                        (__bridge CFDictionaryRef)bgra, NULL, &session) == noErr);
    VTDecompressionSessionDecodeFrameWithOutputHandler(session, first, 0, NULL,
        ^(OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime time, CMTime duration) {
            (void)flags; (void)time; (void)duration;
            if (status == noErr && image) VTCreateCGImageFromCVPixelBuffer(image, NULL, &decoded);
        });
    VTDecompressionSessionWaitForAsynchronousFrames(session);
    VTDecompressionSessionInvalidate(session);
    CFRelease(session);
    isFrameZero(decoded, movie, "the movie's first sample");
    isFrameZero((__bridge CGImageRef)preparedStill(handle), movie, "the prepared still");
    CGImageRelease(decoded);
}

// A downloaded pack without a still decodes it once and keeps it; a bundled one is never written to.
static void missingStillIsKeptOnlyWhenAllowed(const char *movie, NSString *scratch) {
    for (int keep = 1; keep >= 0; keep--) {
        NSString *still = [scratch stringByAppendingPathComponent:
            [NSString stringWithFormat:@"pack-%d.frame0.png", keep]];
        void *player = richos_splash_prepare(movie, 180, still.fileSystemRepresentation, keep, NULL, NULL, NULL, NULL);
        assert(player && awaitedStill(player));
        // A pack without its shipped still shows its frame zero too.
        isFrameZero((__bridge CGImageRef)preparedStill(player), [NSString stringWithUTF8String:movie], "a decoded still");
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
    smallPictureDecodes();
    earlyHomeKeys();
    cueFollowsTheHostClock();
    @autoreleasepool {
        NSString *path = [NSBundle.mainBundle pathForResource:@"test" ofType:@"wav" inDirectory:@"ChatSounds"];
        assert(path);
        int failures = 0;
        for (int test = 0; test < 5; ++test) {
            duplex = test == 1 || test == 3 || test == 4;
            micStatus = test == 2 || test == 3 ? AVAuthorizationStatusAuthorized : AVAuthorizationStatusNotDetermined;
            refuseSound = test == 4;
            direct = systemSounds = nonUI = 0;
            RichSplashCue *cue = [RichSplashCue new];
            [cue prepare:path];
            [cue clearOutput];
            richos_chat_answer_sound("test.wav");
            // Both players take the same route. A failed service must never
            // cause a retry through a device that could ask for the mic.
            int expected = test == 1 || test == 4 ? 2 : 0;
            fprintf(stderr, "duplex=%d decided=%d refused=%d direct=%d system=%d nonUI=%d\n",
                    duplex, micStatus != AVAuthorizationStatusNotDetermined, refuseSound, direct, systemSounds, nonUI);
            if (direct != 2 - expected || systemSounds != expected || nonUI != (refuseSound ? 0 : expected)) ++failures;
        }
        if (failures) return 1;
    }
    NSString *scratch = [NSString stringWithUTF8String:argv[1]];
    for (int i = 2; i < argc; i++) {
        NSString *movie = [NSString stringWithUTF8String:argv[i]];
        NSString *still = [movie.stringByDeletingPathExtension stringByAppendingPathExtension:@"frame0.png"];
        // A bundled pack: the still shipped beside it.
        stillIsFrameZero(movie, still, "the bundled still");
        void *player = richos_splash_prepare(argv[i], 180, still.fileSystemRepresentation, false, NULL, NULL, NULL, NULL);
        if (!player || !preparedStill(player)) {
            fprintf(stderr, "Cannot prepare the first video samples and the still of %s\n", argv[i]);
            return 1;
        }
        movieStartsAtFrameZero(player, movie);
        richos_splash_discard_prepared(player);
        // The update edition (at packaging) and a downloaded pack (after its download)
        // get their still from this writer.
        NSString *written = [scratch stringByAppendingPathComponent:@"written.frame0.png"];
        if (!richos_splash_write_still(argv[i], written.fileSystemRepresentation)) {
            fprintf(stderr, "Cannot write the still of %s\n", argv[i]);
            return 1;
        }
        stillIsFrameZero(movie, written, "the written still");
    }
    missingStillIsKeptOnlyWhenAllowed(argv[2], scratch);
    puts("Every pack's first picture and its movie's first sample are its frame zero; a missing still is decoded, and kept only for a downloaded pack.");
}
C
    mkdir -p "$scratch/ChatSounds"
    cp "$app/ui/assets/sounds/two-note.wav" "$scratch/ChatSounds/test.wav"
    "$scratch/prepare" "$scratch" "$app/native/splash/starter/"{ruled-standard,midnight-suede}.mp4
    xcrun clang -fobjc-arc -mmacosx-version-min=13.0 -Wno-deprecated-declarations \
        -I "$app/native/splash" -fsyntax-only "$app/native/splash/write-still.m"
    xcrun swiftc -parse-as-library -typecheck "$app/native/splash/render.swift"
fi
