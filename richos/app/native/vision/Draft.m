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
    AXUIElementSetMessagingTimeout(app, 1.5);
    draft->_app = CFBridgingRelease(app);
    if (!windows(draft->_app)) return nil;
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
    NSError *error = nil;
    NSAppleEventDescriptor *reply = [event sendEventWithOptions:NSAppleEventSendWaitForReply |
        NSAppleEventSendNeverInteract | NSAppleEventSendDontRecord timeout:10 error:&error];
    // Even a timeout can mean the document exists. Only read after send.
    if (error || [reply paramDescriptorForKeyword:keyErrorNumber].int32Value ||
        ![reply paramDescriptorForKeyword:keyDirectObject]) {
        fprintf(stderr,"[richvision] TextEdit creation unconfirmed (%ld)\n",(long)error.code);
        return NO;
    }
    double until = NSProcessInfo.processInfo.systemUptime + 5;
    id added = nil;
    do {
        if (_textEdit.terminated || !current()) return NO;
        NSArray *after = windows(_app);
        if (after) {
            if (!includesAll(after,before) || after.count > before.count + 1 ||
                (added && ![after containsObject:added])) return NO;
            for (id window in after) if (![before containsObject:window]) added = window;
            id field = added ? draftArea(added, contents) : nil;
            if (field && [readValue(field,kAXWindowAttribute) isEqual:added] &&
                !_textEdit.terminated && current()) {
                _created = added;
                _area = field;
                _verified = [contents copy];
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
- (BOOL)reveal {
    if (!_created || _textEdit.terminated || ![windows(_app) containsObject:_created] ||
        ![readValue(_area,kAXWindowAttribute) isEqual:_created] ||
        ![draftArea(_created,_verified) isEqual:_area]) return NO;
    return AXUIElementPerformAction((__bridge AXUIElementRef)_created,kAXRaiseAction) == kAXErrorSuccess
        && [_textEdit activateWithOptions:0];
}
@end
