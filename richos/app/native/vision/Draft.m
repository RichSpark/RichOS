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
    if (![all isKindOfClass:NSArray.class] || all.count > 64) return nil;
    for (id window in all) {
        if (![readValue(window, kAXSubroleAttribute) isEqual:@"AXStandardWindow"]) return nil;
        NSArray *children = readValue(window, kAXChildrenAttribute);
        if (!children) return nil;
        for (id child in children) if ([readValue(child, kAXRoleAttribute) isEqual:@"AXSheet"]) return nil;
    }
    return all;
}

static id draftArea(id window, NSString *contents) {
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
            if (found || ![readValue(area, kAXValueAttribute) isEqual:contents]) return nil;
            found = area;
        }
    }
    return found;
}

@implementation RVDraft {
    NSRunningApplication *_textEdit;
    id _app;
    NSAppleEventDescriptor *_target;
    BOOL _used;
    id _created;
    id _area;
}

// A launch event (ascr/noop) starts TextEdit without the usual
// untitled document or file chooser. Never reopen or dismiss a dialog.
static NSRunningApplication *startTextEdit(BOOL (^current)(void), double deadline) {
    NSWorkspaceOpenConfiguration *options = [NSWorkspaceOpenConfiguration configuration];
    options.activates = NO;
    options.addsToRecentItems = NO;
    options.promptsUserIfNeeded = NO;
    options.appleEvent = [NSAppleEventDescriptor appleEventWithEventClass:'ascr' eventID:'noop'
        targetDescriptor:[NSAppleEventDescriptor descriptorWithBundleIdentifier:@"com.apple.TextEdit"]
        returnID:kAutoGenerateReturnID transactionID:kAnyTransactionID];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSRunningApplication *started = nil;
    [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:@"/System/Applications/TextEdit.app"]
        configuration:options completionHandler:^(NSRunningApplication *app, NSError *error) {
            if (!error) started = app;
            dispatch_semaphore_signal(done);
        }];
    while (dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC))) {
        if (!current() || NSProcessInfo.processInfo.systemUptime >= deadline) return nil;
    }
    return started;
}

+ (instancetype)prepareWhile:(BOOL (^)(void))current {
    if (NSThread.isMainThread || !AXIsProcessTrusted()) return nil;
    NSArray *apps = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.TextEdit"];
    if (apps.count > 1) return nil;
    // LaunchServices can return a process before TextEdit has registered
    // its accessibility server. Use one deadline for both stages of a cold
    // launch. A valid empty window list is ready; a missing list is not.
    double started = NSProcessInfo.processInfo.systemUptime;
    double ready = started + (apps.count ? 3 : 12);
    NSRunningApplication *target = apps.firstObject ?: startTextEdit(current,ready);
    if (![target.bundleURL.path isEqual:@"/System/Applications/TextEdit.app"] || target.terminated) {
        fprintf(stderr,"[richvision] TextEdit identity unavailable\n");
        return nil;
    }
    RVDraft *draft = [RVDraft new];
    draft->_textEdit = target;
    AXUIElementRef app = AXUIElementCreateApplication(target.processIdentifier);
    if (!app) return nil;
    AXUIElementSetMessagingTimeout(app, 1.5);
    draft->_app = CFBridgingRelease(app);
    for (;;) {
        if (target.terminated || !current()) return nil;
        if (NSProcessInfo.processInfo.systemUptime >= ready) {
            fprintf(stderr,"[richvision] TextEdit window list unavailable or blocked\n");
            return nil;
        }
        if (windows(draft->_app)) break;
        usleep(80000);
    }
    if (!apps.count) fprintf(stderr,"[richvision] TextEdit ready after %.3fs\n",
        NSProcessInfo.processInfo.systemUptime - started);
    draft->_target = [NSAppleEventDescriptor descriptorWithProcessIdentifier:target.processIdentifier];
    return draft->_target ? draft : nil;
}

- (OSStatus)permissionAsking:(BOOL)ask {
    if (_textEdit.terminated) return procNotFound;
    return AEDeterminePermissionToAutomateTarget(_target.aeDesc, kAECoreSuite, kAECreateElement, ask);
}

- (BOOL)write:(NSString *)contents whileCurrent:(BOOL (^)(void))current {
    if (!contents.length || contents.length > 2048 || !current || !current()) return NO;
    @synchronized (self) {
        if (_used) return NO;
        _used = YES;
    }
    // TextEdit.scriptSuite declares document.textStorage as 'ctxt'.
    // Create with contents in one operation. No document selector, file
    // path, second write or fallback to the user's active document.
    NSAppleEventDescriptor *event = [NSAppleEventDescriptor appleEventWithEventClass:kAECoreSuite
        eventID:kAECreateElement targetDescriptor:_target returnID:kAutoGenerateReturnID
        transactionID:kAnyTransactionID];
    [event setParamDescriptor:[NSAppleEventDescriptor descriptorWithTypeCode:cDocument]
                   forKeyword:keyAEObjectClass];
    NSAppleEventDescriptor *properties = [NSAppleEventDescriptor recordDescriptor];
    [properties setDescriptor:[NSAppleEventDescriptor descriptorWithString:contents] forKeyword:'ctxt'];
    [event setParamDescriptor:properties forKeyword:keyAEPropData];
    if ([self permissionAsking:NO] != noErr) return NO;
    NSArray *before = windows(_app);
    if (!before || _textEdit.terminated || !current()) return NO;
    // The first create can outlive its reply. Stop waiting for the
    // Apple event promptly. Use the same independent, read-only check
    // after a lost acknowledgement. Never send a second creation.
    double until = NSProcessInfo.processInfo.systemUptime + 25;
    NSError *error = nil;
    NSAppleEventDescriptor *reply = [event sendEventWithOptions:NSAppleEventSendWaitForReply |
        NSAppleEventSendNeverInteract | NSAppleEventSendDontRecord timeout:1 error:&error];
    int32_t status = [reply paramDescriptorForKeyword:keyErrorNumber].int32Value;
    if ((error && error.code != errAETimeout) || (status && status != errAETimeout)) return NO;
    id added = nil;
    do {
        if (_textEdit.terminated || !current()) return NO;
        NSArray *after = windows(_app);
        // AX may briefly report no windows during layout, even when
        // earlier documents still exist. No success until all reappear.
        if (after.count) {
            if (!includesAll(after,before) || after.count > before.count + 1 ||
                (added && ![after containsObject:added])) return NO;
            for (id window in after) if (![before containsObject:window]) added = window;
            id field = added ? draftArea(added, contents) : nil;
            if (field && [readValue(field,kAXWindowAttribute) isEqual:added] &&
                !_textEdit.terminated && current() && NSProcessInfo.processInfo.systemUptime < until) {
                _created = added;
                _area = field;
                return YES;
            }
        }
        usleep(50000);
    } while (NSProcessInfo.processInfo.systemUptime < until);
    fprintf(stderr,"[richvision] TextEdit readback unavailable\n");
    return NO;
}

// The user's explicit Open draft press may raise this exact window. Never
// substitute the front document, use a title search or restore lost input.
// Once verified, the user owns the contents. An edit or save does not
// invalidate the retained window and text-area identities.
- (BOOL)reveal {
    if (!_created || _textEdit.terminated || ![windows(_app) containsObject:_created] ||
        ![readValue(_area,kAXWindowAttribute) isEqual:_created] ||
        ![readValue(_area,kAXRoleAttribute) isEqual:@"AXTextArea"]) {
        fprintf(stderr,"[richvision] original draft could not be verified\n");
        return NO;
    }
    // Raising the window and asking to activate the app are requests.
    // Check which document actually came forward before reporting success.
    AXUIElementRef window = (__bridge AXUIElementRef)_created;
    if (AXUIElementPerformAction(window,kAXRaiseAction) != kAXErrorSuccess) return NO;
    if (![readValue(_app,kAXMainWindowAttribute) isEqual:_created]) {
        AXUIElementSetAttributeValue(window,kAXMainAttribute,kCFBooleanTrue);
        if (![readValue(_app,kAXMainWindowAttribute) isEqual:_created]) return NO;
    }
    AXError result = AXUIElementSetAttributeValue((__bridge AXUIElementRef)_app,
                                                  kAXFrontmostAttribute,kCFBooleanTrue);
    double until = NSProcessInfo.processInfo.systemUptime + 1.5;
    do {
        if (_textEdit.terminated) return NO;
        if ([readValue(_app,kAXFrontmostAttribute) isEqual:@YES])
            return [readValue(_app,kAXFocusedWindowAttribute) isEqual:_created];
        usleep(50000);
    } while (NSProcessInfo.processInfo.systemUptime < until);
    fprintf(stderr,"[richvision] TextEdit activation unconfirmed (%d)\n",result);
    return NO;
}
@end
