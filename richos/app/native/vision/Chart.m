#import "Chart.h"
#import <ApplicationServices/ApplicationServices.h>
#import <Vision/Vision.h>
#import <CoreImage/CoreImage.h>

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

typedef VNRecognizedTextObservation RVLine;

// Small default chart fonts are often unreadable at a point per pixel.
// Magnify only the local OCR input. Review and pointer geometry never change.
static NSArray<RVLine *> *lines(CIImage *image, CGFloat scale) {
    VNRecognizeTextRequest *read = [VNRecognizeTextRequest new];
    read.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
    read.usesLanguageCorrection = NO;
    CIImage *input = [image imageByApplyingTransform:CGAffineTransformMakeScale(scale,scale)];
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCIImage:input options:@{}];
    if (![handler performRequests:@[read] error:nil]) return nil;
    return read.results;
}

static NSString *words(RVLine *line) {
    NSString *value = [line topCandidates:1].firstObject.string;
    // A colored legend key can appear as a leading bullet on one frame.
    if ([value hasPrefix:@"•"] || [value hasPrefix:@"●"] || [value hasPrefix:@"▪"])
        return [[value substringFromIndex:1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return value;
}

static BOOL confirmed(CIImage *image, RVLine *line) {
    if ([line topCandidates:1].firstObject.confidence >= 0.8) return YES;
    // Require a confident, identical read of the line in isolation. Do
    // not silently substitute the second result if even one digit differs.
    CGRect box = VNImageRectForNormalizedRect(line.boundingBox,image.extent.size.width,image.extent.size.height);
    CGRect crop = CGRectIntersection(image.extent,CGRectIntegral(CGRectInset(box,-1,-1)));
    if (CGRectIsEmpty(crop) || crop.size.width * crop.size.height > 150000) return NO;
    CIImage *part = [[image imageByCroppingToRect:crop]
        imageByApplyingTransform:CGAffineTransformMakeTranslation(-crop.origin.x,-crop.origin.y)];
    NSArray<RVLine *> *check = lines(part,3);
    return check.count == 1 && [check.firstObject topCandidates:1].firstObject.confidence >= 0.8 &&
        [words(check.firstObject) isEqual:words(line)];
}

static NSArray<NSString *> *recognize(NSBitmapImageRep *bitmap, NSArray<RVLine *> * __strong *baseline) {
    if (!bitmap) return nil;
    CIImage *image = [CIImage imageWithCGImage:bitmap.CGImage];
    NSArray<RVLine *> *found = lines(image,bitmap.pixelsWide * bitmap.pixelsHigh <= 1500000 ? 2 : 1);
    if (!found.count || found.count > 512) return nil;
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    if (!*baseline) {
        for (RVLine *line in found) {
            if (!words(line).length) return nil;
            [result addObject:words(line)];
        }
        *baseline = found;
        return result;
    }
    // Match the actual axis label to its old position. Otherwise we
    // could remove the tooltip's copy of the period instead of the axis.
    NSMutableArray<RVLine *> *extra = [found mutableCopy];
    for (RVLine *old in *baseline) {
        NSUInteger index = [extra indexOfObjectPassingTest:^BOOL(RVLine *now, NSUInteger i, BOOL *stop) {
            (void)i; (void)stop;
            return CGRectIntersectsRect(old.boundingBox,now.boundingBox) && [words(old) isEqual:words(now)];
        }];
        if (index == NSNotFound) return nil;
        [result addObject:words(old)];
        [extra removeObjectAtIndex:index];
    }
    if (!extra.count || extra.count > 5) return nil;
    for (RVLine *line in extra) {
        if (!words(line).length || !confirmed(image,line)) return nil;
        [result addObject:words(line)];
    }
    return result;
}

@implementation RVChart {
    BOOL (^_current)(void);
    NSBitmapImageRep *_selection;
    NSArray<NSString *> *_labels;
    NSArray<RVLine *> *_baseline;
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
    if (!_labels) _labels = recognize(_selection,&_baseline);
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
- (NSBitmapImageRep *)visible:(CGPoint)point control:(RVControl *)control
                       after:(NSData *)before {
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
    if (before) {
        // A tooltip can fade in. Wait for two identical changed window
        // frames before comparing the visible screen. Never move again.
        NSData *last = pixels(image);
        double deadline = NSProcessInfo.processInfo.systemUptime + 1.5;
        for (;;) {
            usleep(60000);
            if (!last || !control.live || !_current() || ![self foreground:point] ||
                NSProcessInfo.processInfo.systemUptime >= deadline) return nil;
            image = capture(filter,rect,YES);
            NSData *next = pixels(image);
            if (!next || !control.live || !_current() ||
                NSProcessInfo.processInfo.systemUptime >= deadline) return nil;
            if ([last isEqual:next] && ![next isEqual:before]) break;
            last = next;
        }
    }
    SCContentFilter *screen = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:@[]];
    CGRect local = CGRectOffset(_region,-display.frame.origin.x,-display.frame.origin.y);
    NSData *shown = pixels(capture(screen,local,NO));
    if (!shown || ![shown isEqual:pixels(image)] || !control.live || !_current()) return nil;
    return [self foreground:point] ? image : nil;
}

- (NSArray<NSString *> *)readAt:(CGPoint)pixel using:(RVControl *)control sampled:(void (^)(CGPoint))sampled {
    CGPoint point = CGPointMake(_region.origin.x+pixel.x, _region.origin.y+pixel.y);
    if (!_labels || !CGRectContainsPoint(_region, point)) return nil;
    NSData *before = pixels([self visible:point control:control after:nil]);
    if (!before || ![before isEqual:pixels(_selection)] || !_current() ||
        ![control hover:point inRegion:_region]) return nil;
    double start = NSProcessInfo.processInfo.systemUptime;
    NSBitmapImageRep *tip = [self visible:point control:control after:before];
    BOOL released = tip && [control releasePointer];
    fprintf(stderr,"[richvision] hover delivered once, sample %s after %.3fs\n",
        released ? "ready" : "unavailable",NSProcessInfo.processInfo.systemUptime-start);
    if (!released) return nil;
    // No overlay can enter the selected pixels or block the hit test.
    // The pointer is free already, even if recognition takes time.
    sampled(point);
    NSArray *labels = recognize(tip,&_baseline);
    if (!labels) fprintf(stderr,"[richvision] tooltip recognition inconclusive\n");
    return control.live && _current() ? labels : nil;
}
@end
