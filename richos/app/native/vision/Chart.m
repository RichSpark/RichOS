#import "Chart.h"
#import "Amount.h"
#import <ApplicationServices/ApplicationServices.h>
#import <Vision/Vision.h>
#import <CoreImage/CoreImage.h>

static BOOL waitForFrame(dispatch_semaphore_t ready) {
    return dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 750 * NSEC_PER_MSEC)) == 0;
}

SCShareableContent *rvSources(void) API_AVAILABLE(macos(14.0)) {
    __block SCShareableContent *list;
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
        completionHandler:^(SCShareableContent *content, NSError *error) {
            if (!error) list = content;
            dispatch_semaphore_signal(ready);
        }];
    return waitForFrame(ready) ? list : nil;
}

NSBitmapImageRep *rvCaptureAtScale(SCContentFilter *filter, CGRect rect, BOOL window, CGFloat scale) API_AVAILABLE(macos(14.0)) {
    SCStreamConfiguration *config = [SCStreamConfiguration new];
    config.sourceRect = rect;
    config.width = (size_t)(rect.size.width * scale);
    config.height = (size_t)(rect.size.height * scale);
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

// Chart selections and their verification stay at one pixel per point.
static NSBitmapImageRep *rvCapture(SCContentFilter *filter, CGRect rect, BOOL window) API_AVAILABLE(macos(14.0)) {
    return rvCaptureAtScale(filter,rect,window,1);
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

// OCR may put the category and the amount in separate boxes. Join
// horizontally aligned text for the optional receipt quote only.
static BOOL rowMatches(NSArray<RVLine *> *pieces, CGRect anchor, NSString *expected) {
    NSArray *ordered = [pieces sortedArrayUsingComparator:^NSComparisonResult(RVLine *a, RVLine *b) {
        return [@(CGRectGetMinX(a.boundingBox)) compare:@(CGRectGetMinX(b.boundingBox))];
    }];
    NSMutableString *row = [NSMutableString string];
    for (RVLine *piece in ordered) {
        CGRect box = piece.boundingBox;
        if (CGRectGetMidY(anchor) < CGRectGetMinY(box) || CGRectGetMidY(anchor) > CGRectGetMaxY(box)) continue;
        [row appendFormat:@" %@",[piece topCandidates:1].firstObject.string];
    }
    return expected.length && [figures(ocrText(row)) isEqual:expected];
}

// Never make an amount by concatenating neighboring pieces. Require
// the complete literal in one box at the reader's point at both scales.
static CGRect amountLine(CIImage *image, CGPoint center, NSString *amount, NSString *expected, CGFloat scale, bool *quote, const char **reason) {
    NSArray<RVLine *> *pieces = lines(image,scale);
    *reason = pieces ? "point missed text" : "text unavailable";
    RVLine *match = nil;
    for (RVLine *line in pieces) {
        CGRect rect = VNImageRectForNormalizedRect(line.boundingBox,image.extent.size.width,image.extent.size.height);
        if (!CGRectContainsPoint(CGRectInset(rect,-4,-2),center)) continue;
        VNRecognizedText *candidate = [line topCandidates:1].firstObject;
        // The top reading must match the full literal at each scale.
        // A line's score also reflects unrelated text in that box.
        *reason = "amount mismatch";
        if (!candidate || !completeAmount(ocrText(candidate.string),amount)) continue;
        if (match) { *reason = "ambiguous row"; return CGRectZero; }
        match = line;
    }
    if (!match) return CGRectZero;
    *quote = *quote && rowMatches(pieces,match.boundingBox,expected);
    return VNImageRectForNormalizedRect(match.boundingBox,image.extent.size.width,image.extent.size.height);
}

static CGRect printedLine(NSBitmapImageRep *after, CGPoint at, NSString *amount, NSString *expected, CGRect area, CGFloat scale, bool *quote, const char **reason) {
    *reason = "crop unavailable";
    CGImageRef part = CGImageCreateWithImageInRect(after.CGImage,area);
    if (!part) return CGRectZero;
    CIImage *image = [CIImage imageWithCGImage:part];
    CGImageRelease(part);
    CGPoint center = CGPointMake(at.x-area.origin.x,CGRectGetMaxY(area)-at.y);
    *quote = true;
    CGRect a = amountLine(image,center,amount,expected,scale,quote,reason);
    if (CGRectIsEmpty(a)) return CGRectZero;
    CGRect b = amountLine(image,center,amount,expected,scale+1,quote,reason);
    if (CGRectIsEmpty(b)) return CGRectZero;
    *reason = "rows do not overlap";
    CGRect matched = CGRectIntersection(a,b);
    if (CGRectIsEmpty(matched)) return CGRectZero;
    matched.origin.x += area.origin.x;
    matched.origin.y = CGRectGetMaxY(area)-CGRectGetMaxY(matched);
    return matched;
}

static BOOL confirmAmount(NSBitmapImageRep *before, NSBitmapImageRep *after, CGPoint at, NSString *amount, NSString *row, bool *quote) {
    if (!amount.length || !before || !after || before.pixelsWide != after.pixelsWide ||
        before.pixelsHigh != after.pixelsHigh) return NO;
    // Read small text in a narrow strip first. A neighboring axis or
    // legend can be joined to the digits by OCR. If the line is unclear,
    // use the wider chart context. Each view must agree at two scales.
    CGRect bounds = CGRectMake(0,0,after.pixelsWide,after.pixelsHigh);
    CGRect strip = CGRectIntersection(bounds,CGRectMake(at.x-400,at.y-64,800,128));
    amount = ocrText(amount);
    NSString *expected = completeAmount(ocrText(row),amount) ? figures(ocrText(row)) : nil;
    const char *stripReason, *chartReason;
    CGRect matched = printedLine(after,at,amount,expected,strip,3,quote,&stripReason);
    if (CGRectIsEmpty(matched)) {
        CGFloat x = MAX(0,MIN(at.x-400,after.pixelsWide-800));
        CGFloat y = MAX(0,MIN(at.y-240,after.pixelsHigh-480));
        CGRect chart = CGRectIntersection(bounds,CGRectMake(x,y,800,480));
        matched = printedLine(after,at,amount,expected,chart,2,quote,&chartReason);
        if (CGRectIsEmpty(matched)) {
            fprintf(stderr,"[richvision] local check declined (strip %s, chart %s)\n",stripReason,chartReason);
            return NO;
        }
    }
    // A label or axis tick that was already there isn't a tooltip.
    CGImageRef old = CGImageCreateWithImageInRect(before.CGImage,CGRectIntegral(matched));
    CGImageRef now = CGImageCreateWithImageInRect(after.CGImage,CGRectIntegral(matched));
    if (!old || !now) {
        if (old) CGImageRelease(old);
        if (now) CGImageRelease(now);
        return NO;
    }
    NSData *prior = pixels([[NSBitmapImageRep alloc] initWithCGImage:old]);
    NSData *next = pixels([[NSBitmapImageRep alloc] initWithCGImage:now]);
    CGImageRelease(now);
    CIImage *base = [CIImage imageWithCGImage:old];
    CGImageRelease(old);
    if (!prior || !next || [prior isEqual:next]) {
        fprintf(stderr,"[richvision] local check declined (unchanged or unavailable row)\n");
        return NO;
    }
    for (RVLine *line in lines(base,3)) {
        if ([ocrText([line topCandidates:1].firstObject.string) containsString:amount]) {
            fprintf(stderr,"[richvision] local check declined (amount already visible)\n");
            return NO;
        }
    }
    if (!*quote) fprintf(stderr,"[richvision] amount verified without row quote\n");
    return YES;
}

@implementation RVChart {
    BOOL (^_current)(void);
    NSBitmapImageRep *_selection;
    NSBitmapImageRep *_sample;
    CGWindowID _cue;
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
    SCShareableContent *list = rvSources();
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
    chart->_selection = rvCapture(filter, CGRectOffset(region,-chart->_source.frame.origin.x,-chart->_source.frame.origin.y), YES);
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
    NSData *current = pixels(rvCapture(filter,rect,YES));
    return current && [current isEqual:pixels(_selection)] && _current();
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

// Mouse jitter is tolerated during the handoff. A second observation
// requires the pointer to be on the very same pixel.
static BOOL atHover(CGPoint point) {
    CGEventRef event = CGEventCreate(NULL);
    if (!event) return NO;
    CGPoint actual = CGEventGetLocation(event);
    CFRelease(event);
    return CGPointEqualToPoint(actual, point);
}

// Never OCR or share the composited sample. It exists only to reject
// covering windows and system overlays before accepting the window crop.
- (NSBitmapImageRep *)visible:(CGPoint)point control:(RVControl *)control
                       after:(NSData *)before {
    if (!_current() || !control.live || ![self foreground:point]) return nil;
    SCShareableContent *list = rvSources();
    SCWindow *window = nil, *cue = nil;
    SCDisplay *display = nil;
    for (SCWindow *candidate in list.windows) {
        if (_cue && candidate.windowID == _cue && candidate.owningApplication.processID == getpid()) cue = candidate;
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
    NSBitmapImageRep *image = rvCapture(filter,rect,YES);
    if (!image || !control.live || !_current()) return nil;
    // Only the passive cue with our exact PID and window ID may be
    // omitted from the occlusion check. Never exclude a whole app.
    SCContentFilter *screen = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:cue ? @[cue] : @[]];
    CGRect local = CGRectOffset(_region,-display.frame.origin.x,-display.frame.origin.y);
    NSData *last = pixels(image);
    if (!last) return nil;
    if (!before) {
        if (![last isEqual:pixels(rvCapture(screen,local,NO))] || !control.live || !_current()) return nil;
    } else {
        // A tooltip can fade in and the display can lag the window.
        // Only the already delivered hover gets this settling time.
        // Return on the first stable match. Never renew the input grant.
        double deadline = NSProcessInfo.processInfo.systemUptime + 2.5;
        BOOL (^expired)(void) = ^BOOL {
            if (NSProcessInfo.processInfo.systemUptime < deadline) return NO;
            fprintf(stderr,"[richvision] tooltip did not settle in time\n");
            return YES;
        };
        BOOL rechecking = NO;
        for (;;) {
            usleep(60000);
            if (!control.live || !_current() || ![self foreground:point] ||
                expired()) return nil;
            image = rvCapture(filter,rect,YES);
            NSData *next = pixels(image);
            if (!next || !control.live || !_current() ||
                expired()) return nil;
            if (rechecking && !atHover(point)) return nil;
            if (![last isEqual:next] || [next isEqual:before]) {
                // An animation can pause for two frames. Require a fresh
                // matching pair without resetting the clock or moving.
                last = next;
                continue;
            }
            NSData *shown = pixels(rvCapture(screen,local,NO));
            if (!control.live || !_current() || (rechecking && !atHover(point)) ||
                expired()) return nil;
            if ([last isEqual:shown]) break;
            // The display and window may advance at different times.
            // The deadline, page and pointer stay fixed throughout.
            if (!atHover(point)) return nil;
            if (!rechecking) fprintf(stderr,"[richvision] rechecking tooltip visibility\n");
            rechecking = YES;
        }
    }
    return [self foreground:point] ? image : nil;
}

- (NSData *)readAt:(CGPoint)pixel using:(RVControl *)control pointing:(CGWindowID (^)(CGPoint))pointing {
    CGPoint point = CGPointMake(_region.origin.x+pixel.x, _region.origin.y+pixel.y);
    if (_sample || !CGRectContainsPoint(_region, point)) return nil;
    NSData *before = pixels([self visible:point control:control after:nil]);
    if (!before || ![before isEqual:pixels(_selection)] || !_current() ||
        ![control hover:point inRegion:_region]) return nil;
    double start = NSProcessInfo.processInfo.systemUptime;
    _cue = pointing(point);
    NSBitmapImageRep *tip = [self visible:point control:control after:before];
    BOOL released = tip && [control releasePointer];
    fprintf(stderr,"[richvision] hover delivered once, sample %s after %.3fs\n",
        released ? "ready" : "unavailable",NSProcessInfo.processInfo.systemUptime-start);
    if (!released) return nil;
    _sample = tip;
    return [_sample representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

- (BOOL)confirm:(NSString *)amount inLine:(NSString *)row at:(CGPoint)point quote:(bool *)quote {
    return _current() && confirmAmount(_selection,_sample,point,amount,row,quote) && _current();
}
@end
