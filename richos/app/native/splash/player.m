// Present the whole authored timeline in the app's own window.
#import <AppKit/AppKit.h>
#import "../sound.h"
#import <CoreAudio/HostTime.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <VideoToolbox/VideoToolbox.h>
#import <stdatomic.h>

enum { Width = 2800, Height = 1704, FPS = 60, FadeMs = 180, PrerollFrames = 4 };
enum { StillWidth = 1400, StillHeight = 852 };

// The still is the movie's own frame zero, the window's first picture. Each pack
// carries it in a file beside the movie, so a launch reads that small picture
// instead of decoding it.
static CGImageRef copyStillFromMovie(AVAsset *asset) CF_RETURNS_RETAINED {
    AVAssetImageGenerator *images = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
    images.maximumSize = CGSizeMake(StillWidth, StillHeight);
    images.requestedTimeToleranceBefore = kCMTimeZero;
    images.requestedTimeToleranceAfter = kCMTimeZero;
    return [images copyCGImageAtTime:kCMTimeZero actualTime:NULL error:NULL];
}

static CGImageRef copyStillFromFile(NSString *path) CF_RETURNS_RETAINED {
    if (!path) return NULL;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!source) return NULL;
    NSDictionary *options = @{(__bridge id)kCGImageSourceShouldCacheImmediately: @YES};
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (image && (CGImageGetWidth(image) != StillWidth || CGImageGetHeight(image) != StillHeight)) {
        CGImageRelease(image);
        return NULL;
    }
    return image;
}

// Decode the movie's keyframe once in this process and throw it away. What the
// display layer would otherwise load after the window shows (the decoder itself)
// is then loaded already.
static void warmDecoder(CMSampleBufferRef keyframe) {
    VTDecompressionSessionRef session = NULL;
    if (VTDecompressionSessionCreate(NULL, CMSampleBufferGetFormatDescription(keyframe), NULL, NULL, NULL,
                                     &session) != noErr) return;
    VTDecompressionSessionDecodeFrameWithOutputHandler(session, keyframe, 0, NULL,
        ^(OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime time, CMTime duration) {
            (void)status; (void)flags; (void)image; (void)time; (void)duration;
        });
    VTDecompressionSessionWaitForAsynchronousFrames(session);
    VTDecompressionSessionInvalidate(session);
    CFRelease(session);
}

// One black H.264 picture of 128 by 128.
static CMSampleBufferRef copySmallPicture(void) CF_RETURNS_RETAINED {
    static const uint8_t sequence[] = {
        0x67, 0x64, 0x00, 0x0a, 0xac, 0xd9, 0x42, 0x04, 0x6c, 0x04, 0x40, 0x00, 0x00, 0x03, 0x00, 0x40, 0x00, 0x00,
        0x03, 0x00, 0x83, 0xc4, 0x89, 0x65, 0x80,
    };
    static const uint8_t parameters[] = {0x68, 0xeb, 0xe3, 0xcb, 0x22, 0xc0};
    static const uint8_t picture[] = {
        0x00, 0x00, 0x00, 0x30, // the length of what follows
        0x65, 0x88, 0x84, 0x00, 0x15, 0xff, 0xfe, 0xf7, 0xc9, 0xef, 0xc0, 0xa6, 0xeb, 0xdb, 0xde, 0xb5,
        0xbf, 0x93, 0xcf, 0x48, 0xfc, 0x2c, 0xb7, 0x3e, 0xc2, 0x31, 0x03, 0xea, 0x6e, 0xd2, 0xaf, 0x3a,
        0xa5, 0xc4, 0xaf, 0xe9, 0x51, 0x12, 0x98, 0x00, 0x00, 0xa5, 0x00, 0x87, 0x0c, 0xaa, 0x84, 0xc1,
    };
    const uint8_t *const sets[] = {sequence, parameters};
    const size_t setSizes[] = {sizeof(sequence), sizeof(parameters)};
    const size_t size = sizeof(picture);
    const CMSampleTimingInfo timing = {kCMTimeInvalid, kCMTimeZero, kCMTimeInvalid};
    CMVideoFormatDescriptionRef format = NULL;
    CMBlockBufferRef data = NULL;
    CMSampleBufferRef sample = NULL;
    if (CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, sets, setSizes, 4, &format) == noErr &&
        CMBlockBufferCreateWithMemoryBlock(NULL, (void *)picture, size, kCFAllocatorNull, NULL, 0, size, 0,
                                           &data) == noErr &&
        CMSampleBufferCreateReady(NULL, data, format, 1, 1, &timing, 1, &size, &sample) == noErr) {
        CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
        CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0),
                             kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
    }
    if (data) CFRelease(data);
    if (format) CFRelease(format);
    return sample;
}

static BOOL writeStill(CGImageRef image, NSString *path) {
    if (CGImageGetWidth(image) != StillWidth || CGImageGetHeight(image) != StillHeight) return NO;
    NSString *partial = [path stringByAppendingFormat:@".%d.partial", getpid()];
    CGImageDestinationRef out = CGImageDestinationCreateWithURL(
        (__bridge CFURLRef)[NSURL fileURLWithPath:partial], CFSTR("public.png"), 1, NULL);
    if (!out) return NO;
    CGImageDestinationAddImage(out, image, NULL);
    BOOL written = CGImageDestinationFinalize(out);
    CFRelease(out);
    if (!written || rename(partial.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
        unlink(partial.fileSystemRepresentation);
        return NO;
    }
    return YES;
}
static const int VideoFailed = -1;
static const int VideoSurfaceLost = -2;
static const int VideoLateFrames = -3;
static const int VideoPreroll = 0;
static const int VideoPlaying = 1;
static const int VideoEnded = 2;
typedef void (*RichSplashPhase)(int, double);
typedef void (*RichSplashMetrics)(uint64_t, uint64_t, uint64_t);
typedef void (*RichSplashAudio)(int);
typedef enum {
    SoundDisabled,
    SoundScheduled,
    SoundPrepareFailed,
    SoundDeadlineMissed,
    SoundScheduleRefused,
    SoundFinished,
    SoundInterrupted,
    SoundCompletionTimedOut,
    SoundOutputReady,
} SoundOutcome;

typedef struct {
    const float *channels[2];
    uint32_t frames;
    double ticksPerFrame;
    atomic_uint_fast64_t start;
    atomic_uint progress;
    atomic_bool late;
} RichSplashPCM;

static OSStatus renderCue(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *timestamp,
                          UInt32 bus, UInt32 frames, AudioBufferList *buffers) {
    RichSplashPCM *pcm = context;
    for (UInt32 i = 0; i < buffers->mNumberBuffers; i++) {
        AudioBuffer buffer = buffers->mBuffers[i];
        if (buffer.mData) memset(buffer.mData, 0, buffer.mDataByteSize);
    }

    uint64_t start = atomic_load_explicit(&pcm->start, memory_order_acquire);
    uint32_t progress = atomic_load_explicit(&pcm->progress, memory_order_relaxed);
    if (!start || progress == pcm->frames || !(timestamp->mFlags & kAudioTimeStampHostTimeValid) ||
        buffers->mNumberBuffers != 2 || atomic_load_explicit(&pcm->late, memory_order_relaxed)) return noErr;
    for (UInt32 i = 0; i < 2; i++) {
        AudioBuffer buffer = buffers->mBuffers[i];
        if (!buffer.mData || buffer.mDataByteSize / sizeof(float) < frames) return noErr;
    }
    UInt32 before = 0;
    if (progress == 0) {
        if (timestamp->mHostTime < start) {
            double offset = ceil((start - timestamp->mHostTime) / pcm->ticksPerFrame);
            if (offset >= frames) return noErr;
            before = (UInt32)offset;
        } else if ((timestamp->mHostTime - start) / pcm->ticksPerFrame > frames) {
            // The first audible sample must be within one hardware render buffer of its cue.
            atomic_store_explicit(&pcm->late, true, memory_order_release);
            return noErr;
        }
    }
    UInt32 count = MIN(frames - before, pcm->frames - progress);
    for (UInt32 channel = 0; channel < 2; channel++) {
        float *output = buffers->mBuffers[channel].mData;
        memcpy(output + before, pcm->channels[channel] + progress, count * sizeof(float));
    }
    atomic_store_explicit(&pcm->progress, progress + count, memory_order_release);
    return noErr;
}

// The output unit renders silence while the window is built. The real-time
// callback reads the decoded cue and the video anchor without a lock.
@interface RichSplashCue : NSObject {
    RichSplashPCM _pcm;
    AudioUnit _unit;
    SystemSoundID _sound;
}
@property(nonatomic, strong) AVAudioPCMBuffer *buffer;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic) RichSplashAudio report;
- (instancetype)initWithPath:(NSString *)path report:(RichSplashAudio)report;
- (void)playAt:(CMTime)time;
- (void)cancel;
@end

@implementation RichSplashCue
- (instancetype)initWithPath:(NSString *)path report:(RichSplashAudio)report {
    self = [super init];
    if (!self) return nil;
    self.report = report;
    atomic_init(&_pcm.start, 0);
    atomic_init(&_pcm.progress, 0);
    atomic_init(&_pcm.late, false);
    self.queue = dispatch_queue_create("com.richos.splash.sound",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    dispatch_async(self.queue, ^{
        @try {
            [self prepare:path];
        } @catch (NSException *exception) {
            [self clearOutput];
        }
    });
    return self;
}

- (void)prepare:(NSString *)path {
    NSURL *url = [NSURL fileURLWithPath:path];
    if (richUseSystemSound()) {
        _sound = richSystemSound(url);
        if (_sound && self.report) self.report(SoundOutputReady);
        return;
    }
    AVAudioFile *file = [[AVAudioFile alloc] initForReading:url error:NULL];
    if (file.length <= 0 || file.length > UINT32_MAX) return;
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat
                                                           frameCapacity:(AVAudioFrameCount)file.length];
    if (!buffer || ![file readIntoBuffer:buffer error:NULL] || buffer.frameLength != file.length ||
        buffer.format.channelCount != 2 || buffer.format.isInterleaved || !buffer.floatChannelData) return;

    AudioComponentDescription description = {kAudioUnitType_Output, kAudioUnitSubType_DefaultOutput,
                                             kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent component = AudioComponentFindNext(NULL, &description);
    if (!component || AudioComponentInstanceNew(component, &_unit) != noErr) return;

    self.buffer = buffer;
    _pcm.channels[0] = buffer.floatChannelData[0];
    _pcm.channels[1] = buffer.floatChannelData[1];
    _pcm.frames = buffer.frameLength;
    _pcm.ticksPerFrame = AudioGetHostClockFrequency() / buffer.format.sampleRate;
    AURenderCallbackStruct callback = {renderCue, &_pcm};
    const AudioStreamBasicDescription *format = buffer.format.streamDescription;
    if (AudioUnitSetProperty(_unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                             format, sizeof(*format)) != noErr ||
        AudioUnitSetProperty(_unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                             &callback, sizeof(callback)) != noErr ||
        AudioUnitInitialize(_unit) != noErr || AudioOutputUnitStart(_unit) != noErr) {
        [self clearOutput];
        return;
    }
    if (self.report) self.report(SoundOutputReady);
}

- (void)clearOutput {
    if (_sound) {
        AudioServicesDisposeSystemSoundID(_sound);
        _sound = 0;
    }
    if (!_unit) return;
    AudioOutputUnitStop(_unit);
    AudioComponentInstanceDispose(_unit);
    _unit = NULL;
    self.buffer = nil;
}

- (void)cancel {
    dispatch_async(self.queue, ^{ [self clearOutput]; });
}

- (void)playAt:(CMTime)time {
    atomic_store_explicit(&_pcm.start, CMClockConvertHostTimeToSystemUnits(time), memory_order_release);
    dispatch_async(self.queue, ^{
        double lead = CMTimeGetSeconds(CMTimeSubtract(time, CMClockGetTime(CMClockGetHostTimeClock())));
        if (self->_sound) {
            if (self.report) self.report(SoundScheduled);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(lead, 0) * NSEC_PER_SEC)), self.queue, ^{
                SystemSoundID sound = self->_sound;
                if (!sound) return;
                self->_sound = 0; // The completion owns it from here.
                AudioServicesPlaySystemSoundWithCompletion(sound, ^{
                    AudioServicesDisposeSystemSoundID(sound);
                    if (self.report) self.report(SoundFinished);
                });
            });
            return;
        }
        if (!self->_unit) {
            if (self.report) self.report(SoundPrepareFailed);
            return;
        }
        double duration = self.buffer.frameLength / self.buffer.format.sampleRate;
        if (self.report) self.report(SoundScheduled);
        // Leave the unit alive independently of the splash view through the
        // device's final buffer and allow for output and route-change latency.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((MAX(lead, 0) + duration + 1.0) * NSEC_PER_SEC)),
                       self.queue, ^{
            uint32_t rendered = atomic_load_explicit(&self->_pcm.progress, memory_order_acquire);
            bool late = atomic_load_explicit(&self->_pcm.late, memory_order_acquire);
            [self clearOutput];
            if (self.report) self.report(late ? SoundDeadlineMissed :
                                        rendered == self->_pcm.frames ? SoundFinished : SoundInterrupted);
        });
    });
}
@end

// The movie starts before the WKWebView exists. Keep one intent for this
// window only, never a keystroke to replay against a later first responder.
@interface RichSplashKeys : NSObject
@property(nonatomic, strong) id monitor;
@property(nonatomic) BOOL pending;
@end

@implementation RichSplashKeys
- (BOOL)accept:(NSEvent *)event inWindow:(NSWindow *)window {
    if (!window || event.window != window || !window.isKeyWindow || window.attachedSheet ||
        [window.firstResponder isKindOfClass:NSControl.class] || [window.firstResponder isKindOfClass:NSText.class] ||
        event.isARepeat || (event.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagControl |
            NSEventModifierFlagOption | NSEventModifierFlagCommand))) return NO;
    if (event.keyCode != 36 && event.keyCode != 76 && event.keyCode != 49) return NO;
    self.pending = YES;
    return YES;
}

- (void)listen:(NSWindow *)window {
    __weak NSWindow *owner = window;
    __weak RichSplashKeys *keys = self;
    self.monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        return [keys accept:event inWindow:owner] ? nil : event;
    }];
}

- (BOOL)take {
    if (self.monitor) [NSEvent removeMonitor:self.monitor];
    self.monitor = nil;
    BOOL pending = self.pending;
    self.pending = NO;
    return pending;
}
@end

@interface RichSplashCover : NSView
@property(nonatomic, strong) RichSplashKeys *keys;
@property(nonatomic, copy) dispatch_block_t lostWindow;
@end

@implementation RichSplashCover
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) [self.keys take];
    if (!self.window && self.lostWindow) self.lostWindow();
}

- (NSView *)hitTest:(NSPoint)point {
    return [super hitTest:point] ? self : nil;
}
- (void)mouseDown:(NSEvent *)event {}
- (void)mouseUp:(NSEvent *)event {}
- (void)rightMouseDown:(NSEvent *)event {}
- (void)rightMouseUp:(NSEvent *)event {}
- (void)otherMouseDown:(NSEvent *)event {}
- (void)otherMouseUp:(NSEvent *)event {}
- (void)scrollWheel:(NSEvent *)event {}
@end

@interface RichSplashPlayer : NSObject {
    atomic_int _status;
    AVAssetReader *_reader;
    AVAssetReaderTrackOutput *_frames;
    CMSampleBufferRef _preroll[PrerollFrames]; // preparation, then media queue
    dispatch_group_t _warming;       // the decoder's warm-up
    int _frameIndex;                 // preparation, then media queue
    int _frameCount;
    atomic_int _queuedFrames;
    id _endObserver;
    id _stillObserver;
    id _stillImage;
    id _readyObserver;
    id _failedObserver;
    BOOL _watchingStatus;
    BOOL _removing;                 // main thread
    BOOL _visible;                  // timeline queue
    BOOL _ready;                    // timeline queue
}
@property(nonatomic, strong) RichSplashCover *cover;
@property(nonatomic, strong) CATextLayer *loading;
@property(nonatomic, strong) CALayer *still;
- (void)showRestart;
@property(nonatomic, strong) NSButton *restartButton;
@property(nonatomic) void (*restartApp)(void);
@property(nonatomic, strong) AVSampleBufferDisplayLayer *video;
@property(nonatomic, strong) id<AVQueuedSampleBufferRendering> renderer;
@property(nonatomic, strong) dispatch_queue_t timeline;
@property(nonatomic, strong) dispatch_queue_t media;
@property(nonatomic, strong) AVSampleBufferRenderSynchronizer *clock;
@property(nonatomic, strong) RichSplashCue *cue;
@property(nonatomic) double anchorMs;
@property(nonatomic) RichSplashPhase phase;
@property(nonatomic) RichSplashMetrics metrics;
@property(nonatomic) RichSplashAudio audioOutcome;
- (instancetype)initWithPack:(NSString *)path frames:(int)count;
- (BOOL)prepareWithStill:(NSString *)stillPath keepStill:(BOOL)keep;
- (void)attach:(NSView *)view;
- (void)visible;
- (int)status;
- (void)removeAnimated:(BOOL)animated completion:(dispatch_block_t)completion;
@end

@implementation RichSplashPlayer

- (instancetype)initWithPack:(NSString *)path frames:(int)count {
    self = [super init];
    if (!self || (count != 3 * FPS && count != 5 * FPS)) return nil;
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
    AVAssetTrack *track = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    if (!track || CMTimeCompare(track.timeRange.duration, CMTimeMake(count, FPS)) != 0) return nil;
    CMVideoFormatDescriptionRef format = (__bridge CMVideoFormatDescriptionRef)track.formatDescriptions.firstObject;
    if (!format || CMFormatDescriptionGetMediaSubType(format) != kCMVideoCodecType_H264) return nil;
    CMVideoDimensions dimensions = CMVideoFormatDescriptionGetDimensions(format);
    if (dimensions.width != Width || dimensions.height != Height) return nil;

    _reader = [[AVAssetReader alloc] initWithAsset:asset error:nil];
    // The packs have no reordered frames. Send their H.264 samples directly to
    // the display renderer so startup I/O cannot stall a separate NV12 decode.
    _frames = [[AVAssetReaderTrackOutput alloc] initWithTrack:track outputSettings:nil];
    _frames.alwaysCopiesSampleData = NO;
    if (![_reader canAddOutput:_frames]) return nil;
    [_reader addOutput:_frames];
    if (![_reader startReading]) return nil;
    _frameCount = count;
    atomic_init(&_status, VideoPreroll);
    atomic_init(&_queuedFrames, 0);
    _media = dispatch_queue_create("com.richos.splash.media",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    return self;
}

- (void)dealloc {
    [self.cue cancel];
    for (int i = 0; i < PrerollFrames; i++) {
        if (_preroll[i]) CFRelease(_preroll[i]);
    }
    [_reader cancelReading];
}

// Keep each sample's authored timestamp all the way to the display renderer.
- (CMSampleBufferRef)nextSample CF_RETURNS_RETAINED {
    CMSampleBufferRef sample;
    while ((sample = [_frames copyNextSampleBuffer])) {
        if (CMSampleBufferGetNumSamples(sample) > 0) break;
        // AVAssetReader also emits empty timeline markers. The movie has no frame there.
        CFRelease(sample);
    }
    if (!sample) {
        fprintf(stderr, "[richos] native splash: decoder stopped at frame %d of %d (reader status %ld)\n",
                _frameIndex, _frameCount, (long)_reader.status);
        return NULL;
    }
    CMTime pts = CMSampleBufferGetPresentationTimeStamp(sample);
    if (CMTimeCompare(pts, CMTimeMake(_frameIndex, FPS)) != 0) {
        fprintf(stderr, "[richos] native splash: unexpected sample time %.3f s at frame %d of %d\n",
                CMTimeGetSeconds(pts), _frameIndex, _frameCount);
        CFRelease(sample);
        return NULL;
    }
    _frameIndex++;
    return sample;
}

- (int)status { return atomic_load(&_status); }

- (void)unwatch {
    if (_readyObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:_readyObserver];
        _readyObserver = nil;
    }
    if (_watchingStatus) {
        _watchingStatus = NO;
        [self.video removeObserver:self forKeyPath:@"status"];
    }
    if (_failedObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:_failedObserver];
        _failedObserver = nil;
    }
}

- (void)stopFeeding {
    dispatch_async(self.media, ^{ [self.renderer stopRequestingMediaData]; });
}

// Called on the timeline queue.
- (void)fail:(int)reason {
    int status = self.status;
    if (status != VideoPreroll && status != VideoPlaying) return;
    atomic_store(&_status, VideoFailed);
    [self stopFeeding];
    [self.clock setRate:0 time:self.clock.currentTime];
    __weak RichSplashPlayer *weak = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        RichSplashPlayer *player = weak;
        player.video.hidden = YES;
        player.still.hidden = YES;
        player.loading.hidden = NO;
    });
    self.phase(reason, self.anchorMs);
}

- (void)feed {
    __weak RichSplashPlayer *weak = self;
    [self.renderer requestMediaDataWhenReadyOnQueue:self.media usingBlock:^{
        RichSplashPlayer *player = weak;
        if (!player) return;
        while (player.renderer.readyForMoreMediaData && player->_frameIndex < player->_frameCount && player.status != VideoFailed) {
            @autoreleasepool {
                CMSampleBufferRef sample = [player nextSample];
                if (!sample) {
                    dispatch_async(player.timeline, ^{ [player fail:VideoFailed]; });
                    [player.renderer stopRequestingMediaData];
                    return;
                }
                if (player.status != VideoFailed) {
                    [player.renderer enqueueSampleBuffer:sample];
                    atomic_fetch_add(&player->_queuedFrames, 1);
                }
                CFRelease(sample);
            }
        }
        if (player->_frameIndex == player->_frameCount || player.status == VideoFailed) [player.renderer stopRequestingMediaData];
    }];
}

// The window must reach AppKit before the clock consumes video frames. Audio
// takes the same clock anchor, with its own queue so the video feed cannot delay it.
- (void)start {
    if (!_visible || !_ready) return;
    int expected = VideoPreroll;
    if (!atomic_compare_exchange_strong(&_status, &expected, VideoPlaying)) return;
    CMTime time = CMClockGetTime(CMClockGetHostTimeClock());
    self.anchorMs = NSDate.date.timeIntervalSince1970 * 1000;
    __weak RichSplashPlayer *weak = self;
    // The still is the movie's frame zero. It stays until the clock passes frame one,
    // so the movie is on screen below it whatever the renderer's ready signal meant
    // (before macOS 14.4 it only says a sample was queued), and the hand-off is one
    // frame (1/60 s) between two nearly identical pictures. No implicit fade: the
    // still must not linger over the movie.
    _stillObserver = [self.clock addBoundaryTimeObserverForTimes:@[[NSValue valueWithCMTime:CMTimeMake(1, FPS)]]
                                                      queue:self.timeline usingBlock:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            RichSplashPlayer *player = weak;
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            player.still.hidden = YES;
            if (player.status == VideoPlaying && !player.restartButton) player.loading.hidden = YES;
            [CATransaction commit];
        });
    }];
    _endObserver = [self.clock addBoundaryTimeObserverForTimes:@[[NSValue valueWithCMTime:CMTimeMake(_frameCount, FPS)]]
                                                    queue:self.timeline usingBlock:^{
        RichSplashPlayer *player = weak;
        if (player && player.status == VideoPlaying) {
            int queuedFrames = atomic_load(&player->_queuedFrames);
            if (queuedFrames != player->_frameCount) {
                fprintf(stderr, "[richos] native splash: renderer accepted %d of %d frames at the endpoint\n",
                        queuedFrames, player->_frameCount);
                [player fail:VideoLateFrames];
                return;
            }
            atomic_store(&player->_status, VideoEnded);
            player.phase(VideoEnded, player.anchorMs);
            if (@available(macOS 14.4, *)) {
                RichSplashMetrics report = player.metrics;
                [player.video.sampleBufferRenderer loadVideoPerformanceMetricsWithCompletionHandler:
                    ^(AVVideoPerformanceMetrics *metrics) {
                    if (metrics && report) {
                        report((uint64_t)metrics.totalNumberOfFrames, (uint64_t)metrics.numberOfDroppedFrames,
                               (uint64_t)metrics.numberOfCorruptedFrames);
                    }
                }];
            }
        }
    }];
    [self.clock setRate:1 time:kCMTimeZero atHostTime:time];
    if (self.cue) {
        // Start the cue 130 ms before the bar lands, 800 ms from the end.
        CMTime offset = CMTimeMake(_frameCount * 1000 / FPS - 930, 1000);
        [self.cue playAt:CMTimeAdd(time, offset)];
        self.cue = nil;
    } else if (self.audioOutcome) {
        RichSplashAudio report = self.audioOutcome;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ report(SoundDisabled); });
    }
    self.phase(VideoPlaying, self.anchorMs);

    // The renderer retains the final frame until the ready Home page asks to fade.
}

- (void)rendererReady {
    __weak RichSplashPlayer *weak = self;
    dispatch_async(self.timeline, ^{
        RichSplashPlayer *player = weak;
        if (!player) return;
        player->_ready = YES;
        [player start];
    });
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if ([change[NSKeyValueChangeNewKey] integerValue] == AVQueuedSampleBufferRenderingStatusRendering) {
        [self rendererReady];
    }
}

- (void)visible {
    __weak RichSplashPlayer *weak = self;
    dispatch_async(self.timeline, ^{
        RichSplashPlayer *player = weak;
        if (!player) return;
        player->_visible = YES;
        [player start];
    });
    // The display layer's second starts when it has been given frames.
    dispatch_queue_t timeline = self.timeline;
    dispatch_group_notify(_warming, timeline, ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), timeline, ^{
            RichSplashPlayer *player = weak;
            if (player && player.status == VideoPreroll) {
                fputs("[richos] native splash: display layer did not become ready\n", stderr);
                [player fail:VideoFailed];
            }
        });
    });
}

- (BOOL)prepareWithStill:(NSString *)stillPath keepStill:(BOOL)keep {
    for (int i = 0; i < PrerollFrames; i++) {
        _preroll[i] = [self nextSample];
        if (!_preroll[i]) return NO;
    }
    // Load the decoder while the still is read, not after the window shows: a cold
    // decoder held the movie's clock about 90 ms (median) behind the window in the
    // test VM, a warm one about 20 ms (launch-speed walks of nightlies 149 and 151).
    // The film waits for it, the window does not: a decoder that never answers cannot
    // keep RichOS from showing, and the page then plays the opening itself.
    _warming = dispatch_group_create();
    CMSampleBufferRef first = (CMSampleBufferRef)CFRetain(_preroll[0]);
    dispatch_group_async(_warming, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        warmDecoder(first);
        CFRelease(first);
    });
    _stillImage = CFBridgingRelease(copyStillFromFile(stillPath));
    if (!_stillImage) {
        // A downloaded pack without its still decodes the keyframe once and keeps
        // the result beside itself. A bundled pack is never written to.
        AVAsset *asset = _reader.asset;
        __weak RichSplashPlayer *weak = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
            id image = CFBridgingRelease(copyStillFromMovie(asset));
            if (!image) return;
            dispatch_async(dispatch_get_main_queue(), ^{ [weak showStill:image]; });
            if (keep && stillPath) writeStill((__bridge CGImageRef)image, stillPath);
        });
    }
    return YES;
}

// A still decoded from the movie, before or after the cover was attached.
- (void)showStill:(id)image {
    _stillImage = image;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.still.contents = image;
    if (self.status == VideoPreroll && !self.restartButton) self.loading.hidden = YES;
    [CATransaction commit];
}

- (void)attach:(NSView *)view {
    self.cover = [[RichSplashCover alloc] initWithFrame:view.bounds];
    self.cover.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    CALayer *surface = [CALayer layer];
    surface.frame = self.cover.bounds;
    surface.zPosition = 1;
    surface.backgroundColor = view.window.backgroundColor.CGColor;
    surface.masksToBounds = YES;
    self.cover.layer = surface;
    self.cover.wantsLayer = YES;
    // Show this label only after the renderer fails or Home takes too long.
    CATextLayer *loading = [CATextLayer layer];
    self.loading = loading;
    loading.hidden = _stillImage != nil;
    loading.string = @"Starting RichOS…";
    loading.fontSize = 16;
    loading.alignmentMode = kCAAlignmentCenter;
    loading.foregroundColor = NSColor.whiteColor.CGColor;
    loading.contentsScale = view.window.backingScaleFactor;
    loading.frame = CGRectMake(CGRectGetMidX(surface.bounds) - 140,
                               CGRectGetMidY(surface.bounds) - 12, 280, 24);
    loading.autoresizingMask = kCALayerMinXMargin | kCALayerMaxXMargin |
                               kCALayerMinYMargin | kCALayerMaxYMargin;
    [surface addSublayer:loading];
    self.video = [AVSampleBufferDisplayLayer layer];
    self.video.frame = self.cover.bounds;
    self.video.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    self.video.videoGravity = AVLayerVideoGravityResizeAspectFill;
    [surface addSublayer:self.video];
    self.still = [CALayer layer];
    self.still.frame = self.cover.bounds;
    self.still.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    self.still.contentsGravity = kCAGravityResizeAspectFill;
    self.still.contents = _stillImage;
    [surface addSublayer:self.still];
    self.timeline = dispatch_queue_create("com.richos.splash.timeline",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    if (@available(macOS 14.0, *)) self.renderer = self.video.sampleBufferRenderer;
    else self.renderer = self.video;
    self.clock = [AVSampleBufferRenderSynchronizer new];
    self.clock.delaysRateChangeUntilHasSufficientMediaData = NO;
    [self.clock addRenderer:self.renderer];
    [self.clock setRate:0 time:kCMTimeZero];
    // The end of a display layer, and of its renderer, waits for the video decoder. A
    // decoder that never answers once held the main thread there for good: macOS's own
    // block on the main queue had dropped the last reference (2027-01-01). Whoever lets
    // go last cannot be chosen, so the process keeps the film's layer, renderer and clock
    // until it ends. The film's pictures are given back when the cover goes.
    (void)CFBridgingRetain(@[self.video, self.renderer, self.clock]);

    __weak RichSplashPlayer *weak = self;
    NSNotificationName failed = AVSampleBufferDisplayLayerFailedToDecodeNotification;
    if (@available(macOS 14.0, *)) failed = AVSampleBufferVideoRendererDidFailToDecodeNotification;
    _failedObserver = [NSNotificationCenter.defaultCenter addObserverForName:failed
        object:self.renderer queue:nil usingBlock:^(NSNotification *note) {
            (void)note;
            RichSplashPlayer *player = weak;
            if (player) dispatch_async(player.timeline, ^{ [player fail:VideoFailed]; });
        }];
    if (@available(macOS 14.4, *)) {
        _readyObserver = [NSNotificationCenter.defaultCenter addObserverForName:AVSampleBufferDisplayLayerReadyForDisplayDidChangeNotification
            object:self.video queue:nil usingBlock:^(NSNotification *notification) {
                AVSampleBufferDisplayLayer *video = notification.object;
                if (video.readyForDisplay) [weak rendererReady];
            }];
        if (self.video.readyForDisplay) [self rendererReady];
    } else {
        _watchingStatus = YES;
        [self.video addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew context:NULL];
    }
    [view addSubview:self.cover positioned:NSWindowAbove relativeTo:nil];
    self.cover.keys = [RichSplashKeys new];
    [self.cover.keys listen:view.window];
    self.cover.lostWindow = ^{
        RichSplashPlayer *player = weak;
        if (player) dispatch_async(player.timeline, ^{ [player fail:VideoSurfaceLost]; });
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{ [weak showRestart]; });
    // Two decoders starting at once held the film back about 60 ms in the test VM, so
    // the renderer gets its first frames when the warm-up is over.
    dispatch_group_notify(_warming, self.media, ^{ [weak fill]; });
}

// Called on the media queue.
- (void)fill {
    if (self.status != VideoPreroll) return;
    for (int i = 0; i < PrerollFrames; i++) {
        [self.renderer enqueueSampleBuffer:_preroll[i]];
        atomic_fetch_add(&_queuedFrames, 1);
        CFRelease(_preroll[i]);
        _preroll[i] = NULL;
    }
    // Read ahead while the first frame becomes ready. The renderer controls its
    // own backpressure and its reader never occupies the clock's queue.
    [self feed];
}

- (void)restartRichOS:(NSButton *)sender {
    if (self.restartApp) {
        sender.enabled = NO;
        self.restartApp();
    }
}

- (void)showRestart {
    NSView *view = self.cover.superview;
    if (!view || _removing) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.video.hidden = YES;
    self.still.hidden = YES;
    self.loading.string = @"RichOS is taking longer to start.";
    self.loading.hidden = NO;
    [CATransaction commit];
    NSButton *button = [NSButton buttonWithTitle:@"Restart RichOS"
                                         target:self action:@selector(restartRichOS:)];
    [button sizeToFit];
    NSRect frame = button.frame;
    frame.origin.x = NSMidX(view.bounds) - NSWidth(frame) / 2;
    frame.origin.y = NSMidY(view.bounds) + (view.isFlipped ? 28 : -28 - NSHeight(frame));
    button.frame = frame;
    button.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin |
                             NSViewMinYMargin | NSViewMaxYMargin;
    // Layer ordering also has to put the control above the layer-hosting cover.
    button.wantsLayer = YES;
    button.layer.zPosition = self.cover.layer.zPosition + 1;
    self.restartButton = button;
    [view addSubview:button positioned:NSWindowAbove relativeTo:self.cover];
}

- (void)closeSurface {
    [self.restartButton removeFromSuperview];
    self.restartButton = nil;
    [self.cover removeFromSuperview];
    self.cover = nil;
    // A kept renderer holds on to its decoder and the film's pictures, 130 MB, and a flush
    // alone frees none of it. A picture of another size makes it change to a small decoder.
    // Both can wait for the decoder, so never on the main thread.
    id<AVQueuedSampleBufferRendering> renderer = self.renderer;
    dispatch_async(self.media, ^{
        [renderer flush];
        CMSampleBufferRef small = copySmallPicture();
        if (!small) return;
        [renderer enqueueSampleBuffer:small];
        CFRelease(small);
    });
}

- (void)removeAnimated:(BOOL)animated completion:(dispatch_block_t)completion {
    if (_removing) {
        completion();
        return;
    }
    _removing = YES;
    self.restartButton.hidden = YES;
    int expected = VideoPreroll;
    atomic_compare_exchange_strong(&_status, &expected, VideoFailed);
    self.cover.lostWindow = nil;
    [self unwatch];
    dispatch_async(self.timeline, ^{
        if (self->_stillObserver) {
            [self.clock removeTimeObserver:self->_stillObserver];
            self->_stillObserver = nil;
        }
        if (self->_endObserver) {
            [self.clock removeTimeObserver:self->_endObserver];
            self->_endObserver = nil;
        }
        [self stopFeeding];
        [self.clock setRate:0 time:self.clock.currentTime];
    });
    if (!animated) {
        [self closeSurface];
        completion();
        return;
    }
    // The cover hosts its layer directly, so AppKit's view animator does not
    // interpolate its alpha. Animate the displayed layer and keep the model
    // value transparent once the animation is removed.
    CALayer *layer = self.cover.layer;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(layer.opacity);
    fade.toValue = @0;
    fade.duration = FadeMs / 1000.0;
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [CATransaction setCompletionBlock:^{
        [self closeSurface];
        fputs("[richos] native splash: fade complete\n", stderr);
        completion();
    }];
    layer.opacity = 0;
    [layer addAnimation:fade forKey:@"opacity"];
    [CATransaction commit];
}

@end

bool richos_splash_reduce_motion(void) {
    return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}

// Read the first video samples while the main thread builds the window.
void *richos_splash_prepare(const char *file, int frames, const char *still, bool keep_still, const char *sound,
                            RichSplashPhase phase, RichSplashMetrics metrics, RichSplashAudio audioOutcome) {
    @autoreleasepool {
        NSString *path = [NSFileManager.defaultManager stringWithFileSystemRepresentation:file length:strlen(file)];
        NSString *stillPath = still ? [NSFileManager.defaultManager
            stringWithFileSystemRepresentation:still length:strlen(still)] : nil;
        NSString *soundPath = sound ? [NSFileManager.defaultManager
            stringWithFileSystemRepresentation:sound length:strlen(sound)] : nil;
        RichSplashCue *cue = soundPath ? [[RichSplashCue alloc] initWithPath:soundPath report:audioOutcome] : nil;
        RichSplashPlayer *player = [[RichSplashPlayer alloc] initWithPack:path frames:frames];
        if (!player) {
            [cue cancel];
            return NULL;
        }
        player.cue = cue;
        player.phase = phase;
        player.metrics = metrics;
        player.audioOutcome = audioOutcome;
        if (![player prepareWithStill:stillPath keepStill:keep_still]) return NULL;
        return (__bridge_retained void *)player;
    }
}

// Write a pack's opening still beside it: at packaging for the bundled packs and
// after a download for the others, so no launch has to decode it.
bool richos_splash_write_still(const char *file, const char *still) {
    @autoreleasepool {
        NSFileManager *files = NSFileManager.defaultManager;
        NSString *path = [files stringWithFileSystemRepresentation:file length:strlen(file)];
        NSString *stillPath = [files stringWithFileSystemRepresentation:still length:strlen(still)];
        CGImageRef image = copyStillFromMovie([AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil]);
        if (!image) return false;
        BOOL written = writeStill(image, stillPath);
        CGImageRelease(image);
        return written;
    }
}

void richos_splash_discard_prepared(void *handle) {
    CFRelease((CFTypeRef)handle);
}

// Attach the prepared layer to AppKit on the main thread.
bool richos_splash_attach(void *window, void *handle, void (*restart)(void)) {
    NSView *view = [(__bridge NSWindow *)window contentView];
    if (!view || !view.window) return false;
    RichSplashPlayer *player = (__bridge RichSplashPlayer *)handle;
    player.restartApp = restart;
    [player attach:view];
    return true;
}

bool richos_splash_take_home_key(void *handle, void *window) {
    RichSplashPlayer *player = (__bridge RichSplashPlayer *)handle;
    return player.cover.window == (__bridge NSWindow *)window && [player.cover.keys take];
}

void richos_splash_raise_cover(void *handle) {
    // Wry just added the Home webview to the same content view. Keep the cover
    // above it for drawing and hit testing until the normal handoff.
    RichSplashPlayer *player = (__bridge RichSplashPlayer *)handle;
    RichSplashCover *cover = player.cover;
    NSView *view = cover.superview;
    [view addSubview:cover positioned:NSWindowAbove relativeTo:nil];
    if (player.restartButton) {
        [view addSubview:player.restartButton positioned:NSWindowAbove relativeTo:cover];
    }
}

void richos_splash_window_visible(void *handle) {
    // An explicit window flush can put its background on screen while AppKit
    // is still busy. Let the launch hook return before starting the movie clock.
    __weak RichSplashPlayer *player = (__bridge RichSplashPlayer *)handle;
    dispatch_async(dispatch_get_main_queue(), ^{ [player visible]; });
}

void richos_splash_remove(void *handle, bool animated, void (*done)(void *), void *data) {
    RichSplashPlayer *player = (__bridge_transfer RichSplashPlayer *)handle;
    [player removeAnimated:animated completion:^{ if (done) done(data); }];
}
