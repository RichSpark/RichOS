#import "Selection.h"

static id get(id object, CFStringRef name) {
    CFTypeRef value = NULL;
    if (!object || AXUIElementCopyAttributeValue((__bridge AXUIElementRef)object,name,&value)) return nil;
    return CFBridgingRelease(value);
}

static BOOL fits(id window, CGRect frame) {
    CGPoint origin;
    CGSize size;
    id p = get(window,kAXPositionAttribute), s = get(window,kAXSizeAttribute);
    return p && s && CFGetTypeID((__bridge CFTypeRef)p) == AXValueGetTypeID() &&
        CFGetTypeID((__bridge CFTypeRef)s) == AXValueGetTypeID() &&
        AXValueGetValue((__bridge AXValueRef)p,kAXValueCGPointType,&origin) &&
        AXValueGetValue((__bridge AXValueRef)s,kAXValueCGSizeType,&size) &&
        CGPointEqualToPoint(origin,frame.origin) && CGSizeEqualToSize(size,frame.size);
}

static id webAt(AXUIElementRef app, CGRect rect, id window) {
    AXUIElementRef hit = NULL;
    AXUIElementCopyElementAtPosition(app,CGRectGetMidX(rect),CGRectGetMidY(rect),&hit);
    id element = CFBridgingRelease(hit);
    for (int i=0; element && i<32; i++) {
        if ([get(element,kAXRoleAttribute) isEqual:@"AXWebArea"])
            return [get(element,kAXWindowAttribute) isEqual:window] ? element : nil;
        element = get(element,kAXParentAttribute);
    }
    return nil;
}

@implementation RVSelection {
    id _app;
    CGWindowID _number;
    CGRect _frame;
    NSURL *_url;
    NSRunningApplication *_target;
}

+ (instancetype)bind:(CGRect)rect owner:(pid_t)pid live:(RVControl *)owner {
    NSRunningApplication *target = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if (!target || !target.active || !owner.live || CGRectIsEmpty(rect)) return nil;
    BOOL chrome = [target.bundleIdentifier isEqual:@"com.google.Chrome"];
    if (!chrome && ![target.bundleIdentifier isEqual:@"com.apple.Safari"]) return nil;
    RVSelection *s = [RVSelection new];
    s->_browser = chrome ? @"Chrome" : @"Safari";
    s->_pid = pid;
    s->_target = target;
    s->_region = rect;
    AXUIElementRef ref = AXUIElementCreateApplication(pid);
    if (!ref) return nil;
    AXUIElementSetMessagingTimeout(ref,0.35);
    s->_app = CFBridgingRelease(ref);
    if (chrome && ![get(s->_app,CFSTR("AXEnhancedUserInterface")) isEqual:@YES])
        AXUIElementSetAttributeValue(ref,CFSTR("AXEnhancedUserInterface"),kCFBooleanTrue);
    double until = NSProcessInfo.processInfo.systemUptime + 3;
    do {
        if (!target.active || !owner.live) return nil;
        id window = get(s->_app,kAXFocusedWindowAttribute);
        if (window && (s->_web = webAt(ref,rect,window))) {
            s->_window = window;
            break;
        }
        usleep(40000);
    } while (NSProcessInfo.processInfo.systemUptime < until);
    NSURL *url = get(s->_web,kAXURLAttribute);
    if (![url isKindOfClass:NSURL.class] || ![url.scheme isEqual:@"https"] || !url.host.length ||
        url.user || url.password) return nil;
    s->_url = url;
    s->_site = url.host;
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,kCGNullWindowID));
    for (NSDictionary *item in list) {
        CGRect frame;
        if ([item[(id)kCGWindowLayer] intValue] != 0 ||
            !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)item[(id)kCGWindowBounds], &frame)
            || !CGRectIntersectsRect(rect,frame)) continue;
        if ([item[(id)kCGWindowOwnerPID] intValue] != pid || !CGRectContainsRect(frame,rect) ||
            !fits(s->_window,frame)) return nil;
        s->_number = [item[(id)kCGWindowNumber] unsignedIntValue];
        s->_frame = frame;
        return [s current] ? s : nil;
    }
    return nil;
}

- (BOOL)current {
    if (_target.terminated || ![_window isEqual:get(_app,kAXFocusedWindowAttribute)] ||
        ![_url isEqual:get(_web,kAXURLAttribute)] || !fits(_window,_frame) ||
        ![get(_window,kAXMinimizedAttribute) isEqual:@NO] ||
        ![get(_window,kAXSubroleAttribute) isEqual:@"AXStandardWindow"]) return NO;
    NSArray *children = get(_window,kAXChildrenAttribute);
    if (![children isKindOfClass:NSArray.class]) return NO;
    for (id child in children) if ([get(child,kAXRoleAttribute) isEqual:@"AXSheet"]) return NO;
    return [webAt((__bridge AXUIElementRef)_app,_region,_window) isEqual:_web];
}

- (RVChart *)chart:(RVControl *)owner {
    return [RVChart select:_number owner:_pid region:_region webArea:(__bridge AXUIElementRef)_web
        inWindow:(__bridge AXUIElementRef)_window whileCurrent:^BOOL { return owner.live && self.current; }];
}
@end
