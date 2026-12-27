#import "Control.h"
#import <ApplicationServices/ApplicationServices.h>

static id readValue(id element, CFStringRef key) {
    CFTypeRef value = NULL;
    if (!element || AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element, key, &value) != kAXErrorSuccess) return nil;
    return CFBridgingRelease(value);
}

static NSArray *windows(id app) {
    NSArray *all = readValue(app, kAXWindowsAttribute);
    if (![all isKindOfClass:NSArray.class] || !all.count || all.count > 64) return nil;
    for (id window in all) {
        if (![readValue(window, kAXSubroleAttribute) isEqual:@"AXStandardWindow"]) return nil;
        NSArray *children = readValue(window, kAXChildrenAttribute);
        if (!children) return nil;
        for (id child in children) if ([readValue(child, kAXRoleAttribute) isEqual:@"AXSheet"]) return nil;
    }
    return all;
}

// A localized File / New is still TextEdit's unmodified Command-N menu
// item. Read that attribute only to identify the item. No shortcut is sent.
static id newItem(id app) {
    id found = nil;
    for (id menu in readValue(readValue(app, kAXMenuBarAttribute), kAXChildrenAttribute)) {
        for (id list in readValue(menu, kAXChildrenAttribute)) {
            for (id item in readValue(list, kAXChildrenAttribute)) {
                if (![readValue(item, kAXMenuItemCmdCharAttribute) isEqual:@"N"] ||
                    ![readValue(item, kAXMenuItemCmdModifiersAttribute) isEqual:@0]) continue;
                if (found || ![readValue(item, kAXEnabledAttribute) isEqual:@YES] ||
                    ![readValue(item, kAXRoleAttribute) isEqual:@"AXMenuItem"]) return nil;
                found = item;
            }
        }
    }
    return found;
}

static id blankArea(id window) {
    CFTypeRef document = NULL;
    AXError error = AXUIElementCopyAttributeValue((__bridge AXUIElementRef)window, kAXDocumentAttribute, &document);
    if (document) { CFRelease(document); return nil; }
    if (error != kAXErrorNoValue && error != kAXErrorAttributeUnsupported) return nil;
    if (![readValue(window, kAXSubroleAttribute) isEqual:@"AXStandardWindow"]) return nil;
    id found = nil;
    for (id scroll in readValue(window, kAXChildrenAttribute)) {
        if (![readValue(scroll, kAXRoleAttribute) isEqual:@"AXScrollArea"]) continue;
        for (id area in readValue(scroll, kAXChildrenAttribute)) {
            if (![readValue(area, kAXRoleAttribute) isEqual:@"AXTextArea"]) continue;
            if (found || ![readValue(area, kAXValueAttribute) isEqual:@""]) return nil;
            found = area;
        }
    }
    return found;
}

@implementation RVDraft {
    NSRunningApplication *_textEdit;
    id _app;
    id _new;
    BOOL _used;
    id _created;
    id _area;
    NSString *_verified;
}

+ (instancetype)prepare {
    NSArray *apps = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.TextEdit"];
    if (apps.count != 1 || !AXIsProcessTrusted()) {
        fprintf(stderr,"[richvision] TextEdit instance unavailable or no access\n");
        return nil;
    }
    NSRunningApplication *target = apps.firstObject;
    if (![target.bundleURL.path isEqual:@"/System/Applications/TextEdit.app"] || target.terminated) {
        fprintf(stderr,"[richvision] TextEdit identity unavailable\n");
        return nil;
    }
    RVDraft *draft = [RVDraft new];
    draft->_textEdit = target;
    AXUIElementRef app = AXUIElementCreateApplication(target.processIdentifier);
    if (!app) return nil;
    // TextEdit can synchronously create and lay out the window before
    // returning from AXPress. A timeout is ambiguous and cannot be retried.
    AXUIElementSetMessagingTimeout(app, 1.5);
    draft->_app = CFBridgingRelease(app);
    // Read the destination before any capture. AX can initially have no
    // menu while the app is starting. We never retry an input operation.
    NSArray *initial = windows(draft->_app);
    draft->_new = newItem(draft->_app);
    if (!initial || !draft->_new) {
        fprintf(stderr,"[richvision] TextEdit windows=%d new=%d\n", initial!=nil, draft->_new!=nil);
        return nil;
    }
    return draft;
}

- (BOOL)write:(NSString *)contents whileCurrent:(BOOL (^)(void))current {
    if (!contents.length || contents.length > 2048 || !current || !current()) return NO;
    @synchronized (self) {
        if (_used) return NO;
        _used = YES;
    }
    if (_textEdit.terminated || ![newItem(_app) isEqual:_new]) return NO;
    NSArray *before = windows(_app);
    if (!before || _textEdit.terminated || !current()) return NO;
    AXError pressed = AXUIElementPerformAction((__bridge AXUIElementRef)_new, kAXPressAction);
    if (pressed != kAXErrorSuccess) {
        fprintf(stderr,"[richvision] TextEdit New unconfirmed (%d)\n",pressed);
        return NO;
    }
    double until = NSProcessInfo.processInfo.systemUptime + 3;
    id added = nil;
    do {
        if (_textEdit.terminated || !current()) return NO;
        NSArray *after = windows(_app);
        if (!after || ![[NSSet setWithArray:before] isSubsetOfSet:[NSSet setWithArray:after]]) {
            fprintf(stderr,"[richvision] TextEdit lost original window set\n");
            return NO;
        }
        NSMutableArray *extra = after.mutableCopy;
        [extra removeObjectsInArray:before];
        if (extra.count > 1 || (added && ![added isEqual:extra.firstObject])) return NO;
        if (extra.count == 1 && after.count == before.count + 1) {
            added = extra.firstObject;
            id field = blankArea(added);
            if (field) {
                if (_textEdit.terminated || ![windows(_app) isEqual:after] || ![blankArea(added) isEqual:field]
                    || NSProcessInfo.processInfo.systemUptime > until || !current()) return NO;
                AXError set = AXUIElementSetAttributeValue((__bridge AXUIElementRef)field, kAXValueAttribute,
                                                            (__bridge CFStringRef)contents);
                BOOL verified = set == kAXErrorSuccess && current() && !_textEdit.terminated
                    && [readValue(field, kAXValueAttribute) isEqual:contents] && [windows(_app) containsObject:added];
                if (verified) {
                    _created = added;
                    _area = field;
                    _verified = [contents copy];
                } else fprintf(stderr,"[richvision] TextEdit value unconfirmed (%d)\n",set);
                return verified;
            }
        }
        usleep(30000);
    } while (NSProcessInfo.processInfo.systemUptime < until);
    fprintf(stderr,"[richvision] TextEdit no isolated blank field\n");
    return NO;
}

// The user's explicit Open draft press may raise this exact window. Never
// substitute the front document, use a title search or restore lost input.
- (BOOL)reveal {
    if (!_created || _textEdit.terminated || ![windows(_app) containsObject:_created] ||
        ![readValue(_area,kAXWindowAttribute) isEqual:_created] ||
        ![readValue(_area,kAXValueAttribute) isEqual:_verified]) return NO;
    return AXUIElementPerformAction((__bridge AXUIElementRef)_created,kAXRaiseAction) == kAXErrorSuccess
        && [_textEdit activateWithOptions:0];
}
@end
