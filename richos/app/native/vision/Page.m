#import "Page.h"

static id attribute(id element, CFStringRef name) {
    CFTypeRef value = NULL;
    if (!element || AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element,name,&value) != kAXErrorSuccess)
        return nil;
    return CFBridgingRelease(value);
}

static BOOL frameOf(id element, CGRect *rect) {
    id pos = attribute(element,kAXPositionAttribute), size = attribute(element,kAXSizeAttribute);
    return pos && size && CFGetTypeID((__bridge CFTypeRef)pos) == AXValueGetTypeID() &&
        CFGetTypeID((__bridge CFTypeRef)size) == AXValueGetTypeID() &&
        AXValueGetValue((__bridge AXValueRef)pos,kAXValueCGPointType,&rect->origin) &&
        AXValueGetValue((__bridge AXValueRef)size,kAXValueCGSizeType,&rect->size);
}

static BOOL process(id element,pid_t expected) {
    pid_t pid = 0;
    return element && AXUIElementGetPid((__bridge AXUIElementRef)element,&pid) == kAXErrorSuccess && pid == expected;
}

// The user selects the chart by its pixels. The window and AXWebArea
// identify its owner and URL. Walking all the page's controls would
// reject ordinary dashboards and still could not identify a canvas bar.
@implementation RVPage {
    id _window, _area;
    pid_t _pid;
    CGRect _frame, _web;
    NSURL *_url;
}

+ (instancetype)bind:(AXUIElementRef)area window:(AXUIElementRef)window
               owner:(pid_t)pid frame:(CGRect)frame region:(CGRect)region {
    if (!area || !window || pid<=0 || !CGRectContainsRect(frame,region)) return nil;
    RVPage *value = [RVPage new];
    value->_area = (__bridge id)area;
    value->_window = (__bridge id)window;
    value->_pid = pid;
    value->_frame = frame;
    AXUIElementSetMessagingTimeout(area,0.25);
    AXUIElementSetMessagingTimeout(window,0.25);
    NSURL *url = attribute(value->_area,kAXURLAttribute);
    if (![url isKindOfClass:NSURL.class] || ![url.scheme isEqual:@"https"] || !url.host.length ||
        url.user || url.password) return nil;
    value->_url = url;
    if (!frameOf(value->_area,&value->_web) || !CGRectContainsRect(value->_web,region)) return nil;
    return [value current] ? value : nil;
}

- (BOOL)current {
    CGRect frame,web;
    if (!process(_window,_pid) || ![_window isEqual:attribute(_area,kAXWindowAttribute)] ||
        ![attribute(_window,kAXSubroleAttribute) isEqual:@"AXStandardWindow"] ||
        ![attribute(_window,kAXMinimizedAttribute) isEqual:@NO] ||
        ![attribute(_area,kAXRoleAttribute) isEqual:@"AXWebArea"] ||
        ![_url isEqual:attribute(_area,kAXURLAttribute)] ||
        !frameOf(_window,&frame) || !CGRectEqualToRect(frame,_frame) ||
        !frameOf(_area,&web) || !CGRectEqualToRect(web,_web)) return NO;
    NSArray *children = attribute(_window,kAXChildrenAttribute);
    if (![children isKindOfClass:NSArray.class]) return NO;
    for (id child in children) if ([attribute(child,kAXRoleAttribute) isEqual:@"AXSheet"]) return NO;
    return YES;
}
@end
