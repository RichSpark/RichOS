#import "Control.h"
#import <ApplicationServices/ApplicationServices.h>

static id readValue(id element, CFStringRef key) {
    CFTypeRef value = NULL;
    if (!element || AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element, key, &value) != kAXErrorSuccess) return nil;
    return CFBridgingRelease(value);
}

static BOOL includesAll(NSArray *list, NSArray *original) {
    for (id window in original) if (![list containsObject:window]) return NO;
    return YES;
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
    id _app, _newCommand;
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
    id menu = newItem(draft->_app);
    if (!initial || !menu) {
        fprintf(stderr,"[richvision] TextEdit windows=%d new=%d\n", initial!=nil, menu!=nil);
        return nil;
    }
    draft->_newCommand = menu;
    return draft;
}

- (BOOL)write:(NSString *)contents whileCurrent:(BOOL (^)(void))current {
    if (!contents.length || contents.length > 2048 || !current || !current()) return NO;
    @synchronized (self) {
        if (_used) return NO;
        _used = YES;
    }
    // Menu elements can be rebuilt while the review is up. The identity
    // that must survive is the signed TextEdit process. Re-resolve its
    // single enabled New command right before dispatch, never a document.
    if (_textEdit.terminated) {
        fprintf(stderr,"[richvision] destination quit before New\n");
        return NO;
    }
    // The window can be occluded for the whole review. AX sometimes
    // answers with no menu at all while the process wakes. Recheck the
    // exact preflight item first and bound any new read by the same clock.
    id command = _newCommand;
    NSArray *before = nil;
    double readyBy = NSProcessInfo.processInfo.systemUptime + 3;
    do {
        if (_textEdit.terminated || !current()) return NO;
        before = windows(_app);
        if (before && [readValue(command,kAXRoleAttribute) isEqual:@"AXMenuItem"] &&
            [readValue(command,kAXMenuItemCmdCharAttribute) isEqual:@"N"] &&
            [readValue(command,kAXMenuItemCmdModifiersAttribute) isEqual:@0] &&
            [readValue(command,kAXEnabledAttribute) isEqual:@YES]) break;
        before = nil;
        if (NSProcessInfo.processInfo.systemUptime >= readyBy) break;
        usleep(50000);
        command = newItem(_app);
    } while (NSProcessInfo.processInfo.systemUptime < readyBy);
    if (!before || _textEdit.terminated || NSProcessInfo.processInfo.systemUptime > readyBy || !current()) {
        fprintf(stderr,"[richvision] stopped before New windows=%d\n",before!=nil);
        return NO;
    }
    AXError pressed = AXUIElementPerformAction((__bridge AXUIElementRef)command, kAXPressAction);
    if (pressed != kAXErrorSuccess) {
        fprintf(stderr,"[richvision] TextEdit New unconfirmed (%d)\n",pressed);
        return NO;
    }
    double until = NSProcessInfo.processInfo.systemUptime + 3;
    id added = nil;
    do {
        if (_textEdit.terminated || !current()) {
            fprintf(stderr,"[richvision] stopped after New\n");
            return NO;
        }
        // AXPress can return during layout when TextEdit exposes no
        // windows or the new one has no subrole or children yet. Observe
        // the identities first. Never press New again or swap candidates.
        NSArray *after = readValue(_app,kAXWindowsAttribute);
        if (!after || ([after isKindOfClass:NSArray.class] && !after.count)) {
            if (added) return NO;
            usleep(30000);
            continue;
        }
        if (![after isKindOfClass:NSArray.class] || after.count > 64 || !includesAll(after,before)) {
            fprintf(stderr,"[richvision] TextEdit original window missing after New\n");
            return NO;
        }
        NSMutableArray *extra = after.mutableCopy;
        [extra removeObjectsInArray:before];
        if (extra.count > 1 || (added && ![added isEqual:extra.firstObject])) {
            fprintf(stderr,"[richvision] ambiguous window count after New\n");
            return NO;
        }
        if (extra.count == 1 && after.count == before.count + 1) {
            added = extra.firstObject;
            id field = blankArea(added);
            if (field) {
                NSArray *final = windows(_app);
                if (_textEdit.terminated || !final || final.count != after.count ||
                    !includesAll(final,after) ||
                    ![blankArea(added) isEqual:field] || NSProcessInfo.processInfo.systemUptime > until || !current()) {
                    fprintf(stderr,"[richvision] blank document changed or approval ended\n");
                    return NO;
                }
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
