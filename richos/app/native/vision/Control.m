#import "Control.h"
#import "Escape.h"
#import <ApplicationServices/ApplicationServices.h>
#import <stdatomic.h>

// RichVision admits one job and never queues input. The chart posts one
// tagged move. Form text goes as one paired insertion to the verified PID.
// Revoke the owner before returning from the tap, even if a provider hangs.
typedef enum { Waiting, Armed, Paused, Sent, Delivered, Released, Stopped } Phase;

@implementation RVControl {
    CFMachPortRef _tap;
    CFRunLoopSourceRef _source;
    atomic_int _phase;
    int64_t _tag;
    _Atomic(double) _until;
    RVEscape _escape;
    CGPoint _anchor; // Set on Allow and on our one delivered move. Both run on the main loop.
    BOOL _finishing, _screen;
    atomic_bool _emergency, _computer, _takenOver;
}
static RVControl *owner;
static BOOL asking;
static BOOL dismissed;

bool rv_stop(void) {
    @synchronized (RVControl.class) {
        if (asking) dismissed = YES;
        [owner stopAll];
        return asking || owner != nil;
    }
}

+ (BOOL)explaining {
    @synchronized (RVControl.class) { return asking && !dismissed; }
}

static const double inputWindow = 2;
static double clockNow(void) { return NSProcessInfo.processInfo.systemUptime; }

- (void)stop {
    if (atomic_exchange(&_phase, Stopped) == Stopped) return;
    void (^clear)(void) = self.onStop;
    if (clear) dispatch_async(dispatch_get_main_queue(),clear);
}
- (void)stopAll {
    atomic_store(&_emergency, true);
    [self stop];
}
- (BOOL)emergency { return atomic_load(&_emergency); }
- (void)revoke:(NSNotification *)note {
    fprintf(stderr,"[richvision] interrupted by %s\n",note.name.UTF8String);
    atomic_store(&_takenOver,true);
    [self interrupt];
}

// Initial permission and later reviews both belong to the job. A
// pause invalidates the card. Continue alone never accepts its contents.
- (BOOL)prepareComputer {
    atomic_store(&_computer,true);
    return atomic_load(&_phase)==Waiting || [self pauseForApproval];
}
- (void)interrupt {
    if (atomic_load(&_computer)) {
        int phase=atomic_load(&_phase);
        while (phase==Armed || phase==Waiting) {
            if (atomic_compare_exchange_strong(&_phase,&phase,Paused)) return;
        }
        if (phase==Paused) return;
    }
    [self stop];
}
- (BOOL)paused { return atomic_load(&_phase)==Paused; }
- (BOOL)resumeComputer:(BOOL)contextOnly {
    if (contextOnly && atomic_load(&_takenOver)) return NO;
    atomic_store(&_takenOver,false);
    int expected=Paused;
    return atomic_compare_exchange_strong(&_phase,&expected,Waiting) && [self allowOnce];
}

static CGEventRef intercept(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *info) {
    (void)proxy;
    RVControl *control = (__bridge RVControl *)info;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        [control stop];
        return event;
    }
    if (atomic_load(&control->_computer) &&
        CGEventGetIntegerValueField(event,kCGEventSourceUserData)==control->_tag) {
        if (type == kCGEventKeyUp || type == kCGEventLeftMouseUp || type == kCGEventRightMouseUp) return event;
        if (atomic_load(&control->_phase)!=Armed) return NULL;
        if (type == kCGEventMouseMoved || type == kCGEventLeftMouseDragged)
            control->_anchor=CGEventGetLocation(event);
        return event;
    }
    if ((type == kCGEventKeyDown || type == kCGEventKeyUp) &&
        CGEventGetIntegerValueField(event,kCGEventSourceUserData) == control->_tag) {
        // A release is owed even if Stop landed between the two events.
        return type == kCGEventKeyUp || atomic_load(&control->_phase) == Armed ? event : NULL;
    }
    if (type == kCGEventMouseMoved &&
        CGEventGetIntegerValueField(event, kCGEventSourceUserData) == control->_tag) {
        int expected = Sent;
        if (clockNow() > control->_until ||
            !atomic_compare_exchange_strong(&control->_phase, &expected, Delivered)) {
            [control stop];
            return NULL;
        }
        control->_anchor = CGEventGetLocation(event);
        return event;
    }
    int phase = atomic_load(&control->_phase);
    if ((type == kCGEventKeyDown || type == kCGEventKeyUp) &&
        CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) == 53) {
        RVEscapeAction action = rvEscape(&control->_escape, CGEventGetTimestamp(event),
            type == kCGEventKeyDown, CGEventGetIntegerValueField(event,kCGKeyboardEventAutorepeat),
            phase != Stopped);
        if (action == Interrupt) {
            atomic_store(&control->_takenOver,true);
            [control interrupt];
        }
        if (action == Emergency) [control stopAll];
        if (action == Swallow || action == Emergency) return NULL;
        if (phase == Stopped || action == Interrupt) return event;
    }
    if (phase == Paused) atomic_store(&control->_takenOver,true);
    if (phase == Armed || phase == Sent || phase == Delivered) {
        if (type == kCGEventMouseMoved) {
            CGPoint p = CGEventGetLocation(event);
            if (rvWithinSlop(p.x-control->_anchor.x,p.y-control->_anchor.y)) return event;
        }
        atomic_store(&control->_takenOver,true);
        [control interrupt];
    }
    return event;
}

+ (void)explainIfIdle:(void (^)(void))show {
    @synchronized (RVControl.class) {
        if (owner || asking) return;
        dismissed = NO;
        asking = YES;
    }
    show();
    @synchronized (RVControl.class) { asking = NO; }
}

+ (instancetype)begin { return [self beginWithScreen:YES]; }

+ (instancetype)beginWithScreen:(BOOL)screen {
    if (!AXIsProcessTrusted() || !CGPreflightPostEventAccess() || (screen && !CGPreflightScreenCaptureAccess())) return nil;
    @synchronized (RVControl.class) {
        if (owner || asking) return nil;
        RVControl *value = [RVControl new];
        value->_screen = screen;
        atomic_init(&value->_phase, Waiting);
        atomic_init(&value->_emergency, false);
        do { arc4random_buf(&value->_tag, sizeof(value->_tag)); } while (!value->_tag);
        CGEventMask mask = 0;
        for (NSNumber *type in @[@(kCGEventKeyDown), @(kCGEventKeyUp), @(kCGEventFlagsChanged),
            @(kCGEventMouseMoved), @(kCGEventScrollWheel), @(kCGEventLeftMouseDown), @(kCGEventRightMouseDown),
            @(kCGEventOtherMouseDown), @(kCGEventLeftMouseDragged), @(kCGEventRightMouseDragged),
            @(kCGEventOtherMouseDragged)]) mask |= CGEventMaskBit(type.unsignedIntValue);
        value->_tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                       mask, intercept, (__bridge void *)value);
        if (!value->_tap) return nil;
        value->_source = CFMachPortCreateRunLoopSource(NULL, value->_tap, 0);
        if (!value->_source) {
            CFMachPortInvalidate(value->_tap);
            CFRelease(value->_tap);
            value->_tap = NULL;
            return nil;
        }
        owner = value;
        NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
        for (NSString *name in @[NSWorkspaceWillSleepNotification, NSWorkspaceScreensDidSleepNotification,
                                NSWorkspaceSessionDidResignActiveNotification]) {
            [workspace addObserver:value selector:@selector(revoke:) name:name object:nil];
        }
        [NSDistributedNotificationCenter.defaultCenter addObserver:value selector:@selector(revoke:)
            name:@"com.apple.screenIsLocked" object:nil];
        CFRunLoopAddSource(CFRunLoopGetMain(), value->_source, kCFRunLoopCommonModes);
        CGEventTapEnable(value->_tap, true);
        if (![value live]) { [value finish]; return nil; }
        return value;
    }
}

// Launching TextEdit can change the Dock and post a screen notification.
// Bind geometry only when we start drawing the selector, through completion.
- (void)watchSelectionDisplay {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(revoke:)
        name:NSApplicationDidChangeScreenParametersNotification object:nil];
}

- (BOOL)live {
    if (atomic_load(&_phase) == Stopped) return NO;
    if (!CGEventTapIsEnabled(_tap) || !AXIsProcessTrusted() ||
        !CGPreflightPostEventAccess() || (_screen && !CGPreflightScreenCaptureAccess())) [self stop];
    return atomic_load(&_phase) != Stopped;
}

- (BOOL)allowOnce {
    int expected = Waiting;
    double until = clockNow() + inputWindow;
    CGEventRef cursor = CGEventCreate(NULL);
    if (!cursor) return NO;
    _anchor = CGEventGetLocation(cursor);
    CFRelease(cursor);
    if (![self live] || !atomic_compare_exchange_strong(&_phase, &expected, Armed)) return NO;
    _until = until;
    return YES;
}

- (BOOL)readyForEntry {
    return !_screen && self.live && atomic_load(&_phase) == Armed && clockNow() <= _until;
}

// Only a confirmed edit earns time for the next field on this card.
// A delay, failed check or Stop cannot renew an expired handoff.
- (void)verifiedField {
    double now = clockNow();
    if (!_screen && atomic_load(&_phase) == Armed && now <= _until)
        _until = now + inputWindow;
}

// Safari's AXValue can cause two saves, first an empty string. Insert
// the entire replacement as one unit to the confirmed process. No global
// keyboard post, shortcut, clipboard or character loop. Construct and
// validate both events before sending either. Never hold a key on return.
- (BOOL)replaceSelection:(NSString *)value process:(pid_t)pid verified:(BOOL (^)(void))verified {
    // The reviewed value permits 80 Unicode scalars. Reserve both
    // UTF-16 code units for each. Never split a value into partial saves.
    enum { capacity = 2 * 80 };
    if (!verified || !self.readyForEntry || pid <= 0 || !value.length || value.length > capacity ||
        [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
    UniChar units[capacity], readback[capacity];
    [value getCharacters:units range:NSMakeRange(0,value.length)];
    CGEventRef down = CGEventCreateKeyboardEvent(NULL,0,true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL,0,false);
    BOOL sent = NO;
    if (down && up) {
        for (int i=0; i<2; i++) {
            CGEventRef event = i ? up : down;
            CGEventSetFlags(event,0);
            CGEventSetIntegerValueField(event,kCGEventSourceUserData,_tag);
            CGEventKeyboardSetUnicodeString(event,value.length,units);
        }
        UniCharCount count=0;
        CGEventKeyboardGetUnicodeString(down,capacity,&count,readback);
        if (count != value.length) fprintf(stderr,"[richvision] incomplete keyboard event, edit refused\n");
        if (count == value.length && !memcmp(units,readback,count*sizeof(UniChar)) &&
            verified() && self.readyForEntry &&
            NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == pid &&
            !CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState,0) &&
            !(CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState) &
              (kCGEventFlagMaskCommand|kCGEventFlagMaskControl|kCGEventFlagMaskAlternate|kCGEventFlagMaskShift)) &&
            atomic_load(&_phase) == Armed) {
            CGEventPostToPid(pid,down);
            CGEventPostToPid(pid,up);
            sent = YES;
        }
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    return sent;
}

- (BOOL)hover:(CGPoint)point inRegion:(CGRect)region {
    if (!_screen) return NO;
    if (![self live] || !isfinite(point.x) || !isfinite(point.y) ||
        !CGRectContainsPoint(CGRectInset(region, 1, 1), point) ||
        CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft) ||
        CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonRight) ||
        CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonCenter)) {
        [self stop]; return NO;
    }
    CGEventRef event = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, point, kCGMouseButtonLeft);
    if (!event) { [self stop]; return NO; }
    CGEventSetIntegerValueField(event, kCGEventSourceUserData, _tag);
    int expected = Armed;
    if (NSThread.isMainThread || clockNow() > _until || !atomic_compare_exchange_strong(&_phase, &expected, Sent)) {
        CFRelease(event); [self stop]; return NO;
    } else {
        CGEventPost(kCGHIDEventTap, event);
    }
    CFRelease(event);
    // Only the tap can confirm delivery. Do not post another event after a lost response.
    while (atomic_load(&_phase) == Sent && clockNow() <= _until) usleep(2000);
    if (atomic_load(&_phase) != Delivered) { [self stop]; return NO; }
    return YES;
}

- (BOOL)releasePointer {
    int expected = Delivered;
    return [self live] && atomic_compare_exchange_strong(&_phase, &expected, Released);
}

- (BOOL)pauseForApproval {
    int expected=Armed;
    return atomic_load(&_computer) && self.live && atomic_compare_exchange_strong(&_phase,&expected,Waiting);
}

- (BOOL)beginComputer {
    if (![self live] || atomic_load(&_phase)!=Armed) return NO;
    atomic_store(&_computer,true);
    return YES;
}

- (BOOL)sendKey:(CGKeyCode)code flags:(CGEventFlags)flags text:(NSString *)text pid:(pid_t)pid
         current:(BOOL (^)(void))current {
    if (text.length>16 || !atomic_load(&_computer) || !current() || !self.live) return NO;
    CGEventRef down=CGEventCreateKeyboardEvent(NULL,code,true),up=CGEventCreateKeyboardEvent(NULL,code,false);
    BOOL sent=NO;
    if (down && up) {
        UniChar units[16];
        if (text.length) [text getCharacters:units range:NSMakeRange(0,text.length)];
        for (int i=0;i<2;i++) {
            CGEventRef event=i?up:down;
            CGEventSetFlags(event,flags);
            CGEventSetIntegerValueField(event,kCGEventSourceUserData,_tag);
            if (text.length) CGEventKeyboardSetUnicodeString(event,text.length,units);
        }
        if (current() && self.live && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier==pid && atomic_load(&_phase)==Armed) {
            CGEventPostToPid(pid,down);
            CGEventPostToPid(pid,up);
            sent=YES;
            usleep(18000);
        }
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    return sent;
}

- (void)postPointer:(CGEventRef)event {
    CGEventSetIntegerValueField(event,kCGEventSourceUserData,_tag);
    CGEventPost(kCGHIDEventTap,event);
    CFRelease(event);
}

- (BOOL)pointer:(NSString *)action from:(CGPoint)start to:(CGPoint)end scroll:(int)dy current:(BOOL (^)(void))current {
    if (!atomic_load(&_computer) || !current() || !self.live) return NO;
    BOOL drag=[action isEqual:@"left_click_drag"];
    CGPoint point=drag?start:end;
    CGEventRef move=CGEventCreateMouseEvent(NULL,kCGEventMouseMoved,point,kCGMouseButtonLeft);
    if (!move) return NO;
    [self postPointer:move];
    usleep(50000);
    if (!current() || !self.live) return NO;
    CGEventRef location=CGEventCreate(NULL);
    if (!location) return NO;
    CGPoint p=CGEventGetLocation(location);
    CFRelease(location);
    if (hypot(p.x-point.x,p.y-point.y)>2) return NO;
    if ([action isEqual:@"mouse_move"]) return YES;
    if ([action isEqual:@"scroll"]) {
        CGEventRef scroll=CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitPixel,1,dy);
        if (!scroll) return NO;
        [self postPointer:scroll];
        return YES;
    }
    BOOL right=[action isEqual:@"right_click"];
    if (!drag && !right && ![action isEqual:@"left_click"]) return NO;
    CGMouseButton button=right ? kCGMouseButtonRight : kCGMouseButtonLeft;
    CGEventRef down=CGEventCreateMouseEvent(NULL,right ? kCGEventRightMouseDown : kCGEventLeftMouseDown,point,button);
    CGEventRef up=CGEventCreateMouseEvent(NULL,right ? kCGEventRightMouseUp : kCGEventLeftMouseUp,point,button);
    if (!down || !up || !current() || !self.live) {
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        return NO;
    }
    [self postPointer:down];
    usleep(30000);
    for (int i=1;drag && i<=10 && current() && self.live;i++) {
        CGPoint next=CGPointMake(start.x+(end.x-start.x)*i/10.,start.y+(end.y-start.y)*i/10.);
        CGEventRef event=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseDragged,next,kCGMouseButtonLeft);
        if (!event) break;
        [self postPointer:event];
        point=next;
        usleep(18000);
    }
    CGEventSetLocation(up,point);
    [self postPointer:up];
    return CGPointEqualToPoint(point,end) && self.live;
}

- (void)finish {
    [self stop];
    // Keep the callback context alive until the main run loop has detached the tap.
    void (^detach)(void) = ^{
        @synchronized (RVControl.class) {
            if (owner != self) return;
            [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
            [NSNotificationCenter.defaultCenter removeObserver:self];
            [NSDistributedNotificationCenter.defaultCenter removeObserver:self];
            CFRunLoopRemoveSource(CFRunLoopGetMain(), self->_source, kCFRunLoopCommonModes);
            CFMachPortInvalidate(self->_tap);
            owner = nil;
        }
    };
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_finishing) return;
        self->_finishing = YES;
        if (!self->_escape.first && !self->_escape.consume) { detach(); return; }
        // Keep the listener after the first press retires a fast job. Never
        // let that same gesture fall through to a newly approved operation.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (self->_escape.consume)
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), detach);
            else detach();
        });
    });
}
- (void)dealloc {
    if (_source) CFRelease(_source);
    if (_tap) CFRelease(_tap);
}
@end
