#!/usr/bin/env bash
# run-tests: no-host-screen: the fixture's window is never ordered in, and its film has no sound
# run-tests: inputs richos/app/native/sound.h richos/app/native/splash/player.m richos/app/native/splash/starter/ruled-standard.mp4 richos/app/native/splash/starter/ruled-standard.frame0.png
# run-tests: covers richos/app/native/splash/player.m
#
# A start froze for good on 2027-01-01: a later block on the main queue dropped the last
# reference to the opening film's display layer, and the layer's end waited for a video
# decoder that never answered. This puts the real player in front of a layer whose end and
# whose flush never return, lets a later main-queue block hold that layer last, and asks
# whether the main thread goes on and the removal still reports back.
set -euo pipefail
app="$(cd "$(dirname "$0")/.." && pwd)"
[ "$(uname -s)" = Darwin ] || { echo "The opening film's player is macOS only."; exit 0; }
scratch="$(mktemp -d "${TMPDIR:?}/richos-splash-stuck.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
xcrun clang -fobjc-arc -mmacosx-version-min=13.0 -Wno-deprecated-declarations \
    -framework AppKit -framework AVFoundation -framework AudioToolbox -framework CoreAudio \
    -framework CoreMedia -framework CoreVideo -framework ImageIO -framework QuartzCore -framework VideoToolbox \
    -I "$app/native/splash" -x objective-c -o "$scratch/stuck" - <<'C'
#import "player.m"
#import <objc/runtime.h>

static atomic_bool askedToFlush, endedOnMain;

static void forever(void) {
    dispatch_semaphore_wait(dispatch_semaphore_create(0), DISPATCH_TIME_FOREVER);
}

static void stuckEnd(id layer, SEL end) {
    (void)layer; (void)end;
    if (NSThread.isMainThread) atomic_store(&endedOnMain, true);
    forever();
}

static void stuckFlush(id renderer, SEL flush, BOOL image, id done) {
    (void)renderer; (void)flush; (void)image; (void)done;
    atomic_store(&askedToFlush, true);
    forever();
}

static void replace(Class owner, const char *method, IMP with) {
    Method found = class_getInstanceMethod(owner, sel_registerName(method));
    if (!found) {
        fprintf(stderr, "%s has no %s\n", class_getName(owner), method);
        exit(1);
    }
    method_setImplementation(found, with);
}

static void onPhase(int code, double anchor) { (void)code; (void)anchor; }
static void onRestart(void) {}

static void after(double seconds, dispatch_block_t work) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), work);
}

static NSWindow *window;
static BOOL reported;

// What this process was told when the cover had gone.
static void removed(void *data) { (void)data; reported = YES; }

// Hand the layer to one later block on the main queue and keep no other reference here.
static void holdUntilLater(void *handle) {
    AVSampleBufferDisplayLayer *layer = ((__bridge RichSplashPlayer *)handle).video;
    after(1, ^{ (void)layer.hidden; });
}

static void start(const char *way, const char *movie, const char *still) {
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1400, 852)
                                         styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
    window.releasedWhenClosed = NO;
    void *handle = richos_splash_prepare(movie, 180, still, false, NULL, onPhase, NULL, NULL);
    if (!handle || !richos_splash_attach((__bridge void *)window, handle, onRestart)) {
        fputs("the film could not be attached\n", stderr);
        exit(1);
    }
    richos_splash_window_visible(handle);
    after(0.3, ^{
        @autoreleasepool {
            holdUntilLater(handle);
            if (!strcmp(way, "failed")) {
                RichSplashPlayer *player = (__bridge RichSplashPlayer *)handle;
                dispatch_sync(player.timeline, ^{ [player fail:VideoFailed]; });
            }
            if (!strcmp(way, "closed")) {
                window.contentView = nil;
                window = nil;
            }
            richos_splash_remove(handle, !strcmp(way, "ended"), removed, NULL);
        }
    });
}

int main(int argc, char **argv) {
    const char *way = argv[1];
    replace(AVSampleBufferDisplayLayer.class, "dealloc", (IMP)stuckEnd);
    if (@available(macOS 14.0, *)) {
        replace(AVSampleBufferVideoRenderer.class, "flushWithRemovalOfDisplayedImage:completionHandler:", (IMP)stuckFlush);
    } else {
        replace(AVSampleBufferDisplayLayer.class, "flushAndRemoveImage", (IMP)stuckFlush);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        fprintf(stderr, "%s: the main thread stands still (the film's layer ended there: %s; removal reported: %s)\n",
                way, atomic_load(&endedOnMain) ? "yes" : "no", reported ? "yes" : "no");
        _exit(1);
    });
    @autoreleasepool { start(way, argv[2], argv[3]); }
    // The held layer goes at 1.3 s. This is the main thread's next work after it.
    after(2, ^{
        if (!reported) {
            fprintf(stderr, "%s: the removal never reported back\n", way);
            _exit(1);
        }
        if (!atomic_load(&askedToFlush)) {
            fprintf(stderr, "%s: the kept layer was not emptied of its pictures\n", way);
            _exit(1);
        }
        printf("%s: the main thread goes on past a layer that never ends.\n", way);
        fflush(stdout);
        _exit(0);
    });
    (void)argc;
    CFRunLoopRun();
}
C
failed=0
for way in ended failed closed; do
    "$scratch/stuck" "$way" "$app/native/splash/starter/ruled-standard.mp4" \
        "$app/native/splash/starter/ruled-standard.frame0.png" || failed=1
done
exit "$failed"
