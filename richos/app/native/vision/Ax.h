#pragma once
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

// Reading the accessibility tree, shared by what sees a window for a job.
static inline id attr(id item, CFStringRef key) {
    CFTypeRef value = NULL;
    if (!item || AXUIElementCopyAttributeValue((__bridge AXUIElementRef)item,key,&value)) return nil;
    return CFBridgingRelease(value);
}

static inline CGRect frameOf(id item) {
    id p = attr(item,kAXPositionAttribute), s = attr(item,kAXSizeAttribute);
    CGRect box = CGRectZero;
    if (p && s && CFGetTypeID((__bridge CFTypeRef)p)==AXValueGetTypeID() &&
        CFGetTypeID((__bridge CFTypeRef)s)==AXValueGetTypeID() &&
        AXValueGetValue((__bridge AXValueRef)p,kAXValueCGPointType,&box.origin) &&
        AXValueGetValue((__bridge AXValueRef)s,kAXValueCGSizeType,&box.size)) return box;
    return CGRectZero;
}

// What a person calls a control. A page often names a field by another element.
static inline NSString *nameOf(id item) {
    BOOL label=[attr(item,kAXRoleAttribute) isEqual:@"AXStaticText"];
    for (id text in @[(label ? attr(item,kAXValueAttribute) : nil) ?: @"",attr(item,kAXTitleAttribute) ?: @"",attr(attr(item,kAXTitleUIElementAttribute),kAXValueAttribute) ?: @"",
                      attr(item,kAXDescriptionAttribute) ?: @"",attr(item,kAXPlaceholderValueAttribute) ?: @""])
        if ([text isKindOfClass:NSString.class] && [text length]) return [text substringToIndex:MIN((NSUInteger)120,[text length])];
    return @"";
}
