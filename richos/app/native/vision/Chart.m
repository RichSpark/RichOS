#import "Chart.h"
#import <ApplicationServices/ApplicationServices.h>
#import <Vision/Vision.h>

static BOOL waitForFrame(dispatch_semaphore_t ready) {
    return dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 750 * NSEC_PER_MSEC)) == 0;
}

static SCShareableContent *sources(void) API_AVAILABLE(macos(14.0)) {
    __block SCShareableContent *list;
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
        completionHandler:^(SCShareableContent *content, NSError *error) {
            if (!error) list = content;
            dispatch_semaphore_signal(ready);
        }];
    return waitForFrame(ready) ? list : nil;
}

static NSBitmapImageRep *capture(SCContentFilter *filter, CGRect rect, BOOL window) API_AVAILABLE(macos(14.0)) {
    SCStreamConfiguration *config = [SCStreamConfiguration new];
    config.sourceRect = rect;
    config.width = (size_t)rect.size.width;
    config.height = (size_t)rect.size.height;
    config.showsCursor = NO;
    if (window) config.ignoreShadowsSingleWindow = YES;
    __block NSBitmapImageRep *result;
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    [SCScreenshotManager captureImageWithFilter:filter configuration:config
        completionHandler:^(CGImageRef image, NSError *error) {
            if (!error && image && CGImageGetWidth(image) == config.width && CGImageGetHeight(image) == config.height) {
                result = [[NSBitmapImageRep alloc] initWithCGImage:image];
            }
            dispatch_semaphore_signal(ready);
        }];
    return waitForFrame(ready) ? result : nil;
}

static NSData *pixels(NSBitmapImageRep *image) {
    if (!image) return nil;
    size_t w = image.pixelsWide, h = image.pixelsHigh;
    NSMutableData *data = [NSMutableData dataWithLength:w*h*4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(data.mutableBytes,w,h,8,4*w,space,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!ctx) return nil;
    CGContextDrawImage(ctx, CGRectMake(0,0,w,h), image.CGImage);
    CGContextRelease(ctx);
    return data;
}

static NSArray<NSString *> *recognize(NSBitmapImageRep *image, NSArray<NSString *> *baseline) {
    if (!image) return nil;
    VNRecognizeTextRequest *read = [VNRecognizeTextRequest new];
    read.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
    read.usesLanguageCorrection = NO;
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image.CGImage options:@{}];
    if (![handler performRequests:@[read] error:nil]) return nil;
    NSMutableArray *lines = [NSMutableArray array];
    for (VNRecognizedTextObservation *observation in read.results) {
        VNRecognizedText *candidate = [observation topCandidates:1].firstObject;
        // The baseline may include faint, unrelated axis labels. All old
        // lines must survive the comparison. Only a confident new line
        // can supply the value. Never drop an observation silently.
        if (!candidate.string.length || (baseline && candidate.confidence < 0.8 &&
            ![baseline containsObject:candidate.string])) return nil;
        [lines addObject:candidate.string];
    }
    return lines.count ? lines : nil;
}

@implementation RVChart {
    BOOL (^_current)(void);
    NSBitmapImageRep *_selection;
    NSArray<NSString *> *_labels;
    SCWindow *_source;
    SCDisplay *_display;
    CGRect _region;
    CGFloat _scale;
    NSRunningApplication *_browser;
}

+ (instancetype)select:(CGWindowID)window owner:(pid_t)pid region:(CGRect)region
               webArea:(AXUIElementRef)area inWindow:(AXUIElementRef)browserWindow
          whileCurrent:(BOOL (^)(void))current {
    if (NSThread.isMainThread || !current || !current() || !CGPreflightScreenCaptureAccess() ||
        CGRectIsInfinite(region) || CGRectIsNull(region) || !CGRectEqualToRect(CGRectIntegral(region),region) ||
        region.size.width < 3 || region.size.height < 3 || region.size.width > 2048 || region.size.height > 2048) return nil;
    RVChart *chart = [RVChart new];
    chart->_browser = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSString *bundle = chart->_browser.bundleIdentifier;
    if (!bundle || ![@[@"com.apple.Safari", @"com.google.Chrome"] containsObject:bundle]) return nil;
    chart->_region = region;
    SCShareableContent *list = sources();
    for (SCWindow *candidate in list.windows) {
        if (candidate.windowID == window && candidate.owningApplication.processID == pid &&
            candidate.windowLayer == 0 && CGRectContainsRect(candidate.frame, region)) chart->_source = candidate;
    }
    for (SCDisplay *display in list.displays) {
        if (CGRectContainsRect(display.frame,region)) {
            if (chart->_display) return nil;
            chart->_display = display;
        }
    }
    if (!chart->_source || !chart->_display || !current()) return nil;
    RVPage *page = [RVPage bind:area window:browserWindow owner:pid frame:chart->_source.frame region:region];
    if (!page || !current()) return nil;
    chart->_current = ^BOOL { return current() && [page current]; };
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:chart->_source];
    chart->_scale = filter.pointPixelScale;
    chart->_selection = capture(filter, CGRectOffset(region,-chart->_source.frame.origin.x,-chart->_source.frame.origin.y), YES);
    return chart->_selection && chart->_current() ? chart : nil;
}

- (NSData *)png {
    if (!_current()) return nil;
    NSData *data = [_selection representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return _current() ? data : nil;
}
// The preview is immutable. Recheck the exact window crop when the person
// presses Send. A new pixel is never substituted into the approved payload.
- (BOOL)matchesPreview {
    if (!_current() || !CGPreflightScreenCaptureAccess()) return NO;
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:_source];
    if (filter.pointPixelScale != _scale) return NO;
    CGRect rect = CGRectOffset(_region,-_source.frame.origin.x,-_source.frame.origin.y);
    NSData *current = pixels(capture(filter,rect,YES));
    return current && [current isEqual:pixels(_selection)] && _current();
}

- (NSArray<NSString *> *)labels {
    if (!_current()) return nil;
    if (!_labels) _labels = recognize(_selection,nil);
    return _labels;
}

- (BOOL)foreground:(CGPoint)point {
    if (_browser.terminated || ![_browser isEqual:NSWorkspace.sharedWorkspace.frontmostApplication]) return NO;
    AXUIElementRef system = AXUIElementCreateSystemWide(), hit = NULL;
    AXUIElementSetMessagingTimeout(system, 0.25);
    AXError result = AXUIElementCopyElementAtPosition(system, point.x, point.y, &hit);
    CFRelease(system);
    pid_t pid = 0;
    if (hit) { AXUIElementGetPid(hit,&pid); CFRelease(hit); }
    if (result != kAXErrorSuccess || pid != _browser.processIdentifier) return NO;
    NSArray *order = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,kCGNullWindowID));
    for (NSDictionary *row in order) {
        CGRect frame;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)row[(id)kCGWindowBounds],&frame)) return NO;
        if (!CGRectIntersectsRect(frame,_region) || [row[(id)kCGWindowAlpha] doubleValue] == 0) continue;
        if ([row[(id)kCGWindowNumber] unsignedIntValue] == _source.windowID)
            return CGRectEqualToRect(frame,_source.frame) && [row[(id)kCGWindowOwnerPID] intValue] == pid;
        if ([row[(id)kCGWindowLayer] intValue] == 0) return NO;
    }
    return NO;
}

// Never OCR or share the composited sample. It exists only to reject
// covering windows and system overlays before accepting the window crop.
- (NSBitmapImageRep *)visible:(CGPoint)point control:(RVControl *)control {
    if (!_current() || !control.live || ![self foreground:point]) return nil;
    SCShareableContent *list = sources();
    SCWindow *window = nil;
    SCDisplay *display = nil;
    for (SCWindow *candidate in list.windows) {
        if (candidate.windowID == _source.windowID && candidate.owningApplication.processID == _browser.processIdentifier
            && CGRectEqualToRect(candidate.frame,_source.frame)) window = candidate;
    }
    for (SCDisplay *candidate in list.displays) {
        if (candidate.displayID == _display.displayID && CGRectEqualToRect(candidate.frame,_display.frame)) display = candidate;
    }
    if (!display || !window || !_current() || !control.live) return nil;
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:window];
    if (filter.pointPixelScale != _scale) return nil;
    CGRect rect = CGRectOffset(_region,-window.frame.origin.x,-window.frame.origin.y);
    NSBitmapImageRep *image = capture(filter,rect,YES);
    if (!image || !control.live || !_current()) return nil;
    SCContentFilter *screen = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:@[]];
    CGRect local = CGRectOffset(_region,-display.frame.origin.x,-display.frame.origin.y);
    NSData *shown = pixels(capture(screen,local,NO));
    if (!shown || ![shown isEqual:pixels(image)] || !control.live || !_current()) return nil;
    return [self foreground:point] ? image : nil;
}

- (NSArray<NSString *> *)readAt:(CGPoint)pixel using:(RVControl *)control sampled:(void (^)(CGPoint))sampled {
    CGPoint point = CGPointMake(_region.origin.x+pixel.x, _region.origin.y+pixel.y);
    if (!_labels || !CGRectContainsPoint(_region, point)) return nil;
    NSBitmapImageRep *check = [self visible:point control:control];
    if (!check || ![pixels(check) isEqual:pixels(_selection)] || !_current() ||
        ![control hover:point inRegion:_region]) return nil;
    for (int i = 0; i < 4; ++i) {
        usleep(80000);
        NSBitmapImageRep *tip = [self visible:point control:control];
        if (!tip) return nil;
        if ([pixels(check) isEqual:pixels(tip)]) continue;
        if (![control releasePointer]) return nil;
        // No overlay can enter the selected pixels or block the hit test.
        // The pointer is free already, even if recognition takes time.
        sampled(point);
        NSArray *labels = recognize(tip,_labels);
        return control.live && _current() ? labels : nil;
    }
    return nil;
}
@end
