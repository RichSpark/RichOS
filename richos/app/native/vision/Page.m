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

// No text values or descriptions. Refuse a partial enumeration, subframe,
// secret surface or an interactive element in the proposed hover area.
static id surface(id area, CGRect region) {
    NSMutableArray *stack = [NSMutableArray arrayWithObject:area];
    NSUInteger seen = 0;
    id chart = nil, emptyGroup = nil;
    double until = NSProcessInfo.processInfo.systemUptime + 0.35;
    while (stack.count > 0) {
        if (++seen > 512 || NSProcessInfo.processInfo.systemUptime > until) return nil;
        id element = stack.lastObject;
        [stack removeLastObject];
        NSString *role = attribute(element,kAXRoleAttribute);
        CGRect rect;
        if (!role || !frameOf(element,&rect)) return nil;
        if ([attribute(element,kAXSubroleAttribute) isEqual:@"AXSecureTextField"]) return nil;
        if (element != area && CGRectIntersectsRect(region,rect)) {
            if ([role isEqual:@"AXGroup"] && [attribute(element,kAXSubroleAttribute) isEqual:@"AXEmptyGroup"] &&
                CGRectContainsRect(rect,region)) {
                emptyGroup = element;
            } else if ([@[@"AXImage", @"AXCanvas"] containsObject:role]) {
                if (chart || !CGRectContainsRect(rect,region)) return nil;
                chart = element;
            } else if (![@[@"AXGroup",@"AXStaticText",@"AXLayoutArea"] containsObject:role]) return nil;
        }
        NSArray *children = attribute(element,kAXChildrenAttribute);
        if (![children isKindOfClass:NSArray.class] || stack.count+children.count+seen>512) return nil;
        [stack addObjectsFromArray:children];
    }
    // An unlabelled canvas may not expose an AX element at all.
    // Safari can give an empty web area. Chromium can give a single
    // empty group. Require the same element and geometry on every check.
    if (chart) return chart;
    if (seen == 1) return area;
    return seen == 2 ? emptyGroup : nil;
}

@implementation RVPage {
    id _window, _area, _chart;
    pid_t _pid;
    CGRect _frame, _region, _web, _plot;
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
    value->_region = region;
    AXUIElementSetMessagingTimeout(area,0.25);
    AXUIElementSetMessagingTimeout(window,0.25);
    NSURL *url = attribute(value->_area,kAXURLAttribute);
    if (![url isKindOfClass:NSURL.class] || ![url.scheme isEqual:@"https"] || !url.host.length ||
        url.user || url.password) return nil;
    value->_url = url;
    if (!frameOf(value->_area,&value->_web) || !CGRectContainsRect(value->_web,region)) return nil;
    value->_chart = surface(value->_area,region);
    if (!value->_chart || !frameOf(value->_chart,&value->_plot)) return nil;
    return [value current] ? value : nil;
}

- (BOOL)current {
    CGRect frame,web,plot;
    if (!process(_window,_pid) || ![_window isEqual:attribute(_area,kAXWindowAttribute)] ||
        ![attribute(_window,kAXSubroleAttribute) isEqual:@"AXStandardWindow"] ||
        ![attribute(_window,kAXMinimizedAttribute) isEqual:@NO] ||
        ![attribute(_area,kAXRoleAttribute) isEqual:@"AXWebArea"] ||
        ![_url isEqual:attribute(_area,kAXURLAttribute)] ||
        !frameOf(_window,&frame) || !CGRectEqualToRect(frame,_frame) ||
        !frameOf(_area,&web) || !CGRectEqualToRect(web,_web) ||
        !frameOf(_chart,&plot) || !CGRectEqualToRect(plot,_plot)) return NO;
    NSArray *children = attribute(_window,kAXChildrenAttribute);
    if (![children isKindOfClass:NSArray.class]) return NO;
    for (id child in children) if ([attribute(child,kAXRoleAttribute) isEqual:@"AXSheet"]) return NO;
    return [_chart isEqual:surface(_area,_region)];
}
@end
