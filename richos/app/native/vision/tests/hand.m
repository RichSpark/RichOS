// The real Control.m, its event filter fed by hand. Nothing is posted and no
// event of this Mac is read: the pointer, the tap and macOS's permissions are
// stand-ins.
#import "../Control.h"
#import <ApplicationServices/ApplicationServices.h>
#import <assert.h>

static CGPoint cursor;
static int posted;
static CGEventRef fCreate(CGEventSourceRef source) {
    CGEventRef event=CGEventCreate(source);
    CGEventSetLocation(event,cursor);
    return event;
}
static void fPost(CGEventTapLocation at, CGEventRef event);
static bool yes(void) { return true; }
#define CGEventCreate fCreate
#define CGEventPost fPost
#define CGEventPostToPid(pid,event) ((void)(pid),(void)(event),posted++)
#define CGEventTapIsEnabled(tap) (true)
#define AXIsProcessTrusted yes
#define CGPreflightPostEventAccess yes
#define CGPreflightScreenCaptureAccess yes
#include "../Control.m"
#undef CGEventCreate

@implementation RVControl (Test)
- (int)now { return atomic_load(&_phase); }
- (void)from:(int)phase { atomic_store(&_phase,phase); _tag=77; _anchor=cursor; }
@end

static RVControl *c;
static int presses, atPress;
static BOOL handComes;
static int released, pulled, handComesAt=-1;
static CGPoint letGo;
static void person(CGEventType type, CGFloat x, CGFloat y) {
    cursor=CGPointMake(x,y);
    CGEventRef e=type==kCGEventKeyDown ? CGEventCreateKeyboardEvent(NULL,0,true) :
        type==kCGEventScrollWheel ? CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitPixel,1,-5) :
        CGEventCreateMouseEvent(NULL,type,cursor,kCGMouseButtonLeft);
    CGEventSetLocation(e,cursor);
    CGEventRef out=intercept(NULL,type,e,(__bridge void *)c);
    assert(out==e);
    CFRelease(e);
}
static void fPost(CGEventTapLocation at, CGEventRef event) {
    (void)at;
    CFRetain(event);
    dispatch_sync(dispatch_get_main_queue(),^{
        CGEventType type=CGEventGetType(event);
        // The person's hand comes just before the press reaches the filter.
        if (type==kCGEventLeftMouseDown && handComes) { handComes=NO; person(kCGEventMouseMoved,300,300); }
        if (intercept(NULL,type,event,(__bridge void *)c)) {
            if (type==kCGEventMouseMoved || type==kCGEventLeftMouseDragged) cursor=CGEventGetLocation(event);
            if (type==kCGEventLeftMouseUp) { released++; letGo=CGEventGetLocation(event); }
            if (type==kCGEventLeftMouseDragged && ++pulled==handComesAt) { handComesAt=-1; person(kCGEventLeftMouseDragged,cursor.x+90,cursor.y+60); }
            if (type==kCGEventLeftMouseDown) { presses++; atPress=c.now; }
        }
        CFRelease(event);
    });
}

static int failed;
static void check(BOOL ok, const char *what) {
    if (!ok) { failed++; fprintf(stderr,"FAIL %s\n",what); }
}
static void pass(double seconds) { CFRunLoopRunInMode(kCFRunLoopDefaultMode,seconds,false); }
static int phase(void) { return c.now; }

int main(void) { @autoreleasepool {
    __block BOOL rich=NO, waiting=NO;
    __block CGPoint eye=CGPointZero;
    CGRect popup=CGRectMake(900,100,520,60);
    void (^begin)(void)=^{
        [c stop];
        cursor=CGPointMake(200,200);
        c=[RVControl new];
        c.onHand=^(BOOL r, BOOL w) { rich=r; waiting=w; };
        c.onPointer=^(CGPoint p) { eye=p; };
        c.overPopup=^BOOL(CGPoint p) { return CGRectContainsPoint(popup,p); };
        [c prepareComputer];
        [c from:Armed];
        rich=YES; waiting=NO;
    };

    begin();
    person(kCGEventMouseMoved,201,201);
    check(phase()==Armed,"a point is no movement");
    person(kCGEventMouseMoved,240,190);
    check(phase()==Held && rich && !waiting && eye.x==240,"any movement makes Rich wait at once, the eye stays with the pointer");
    person(kCGEventMouseMoved,1000,130);
    check(waiting,"the popup says that he waits");
    pass(1.2);
    check(phase()==Held && waiting,"he waits while the hand is there");
    person(kCGEventLeftMouseDown,1000,130);
    person(kCGEventLeftMouseUp,1000,130);
    check(phase()==Held,"a press on his popup is no press on the Mac");
    person(kCGEventMouseMoved,1000,300);
    check(phase()==Held && !waiting,"off the popup");
    pass(.4);
    check(phase()==Held,"not before the mouse is still");
    pass(.6);
    check(phase()==Armed && rich,"then he goes on by himself");

    // The bar is dragged far from where it was.
    begin();
    person(kCGEventMouseMoved,1000,130);
    person(kCGEventLeftMouseDown,1000,130);
    person(kCGEventLeftMouseDragged,500,600);
    check(phase()==Held && waiting,"a drag of the bar is his, wherever it goes");
    person(kCGEventLeftMouseUp,500,600);
    pass(1);
    check(phase()==Armed,"and he goes on after it");

    for (NSNumber *type in @[@(kCGEventLeftMouseDown),@(kCGEventRightMouseDown),@(kCGEventScrollWheel),@(kCGEventKeyDown)])
        for (int held=0;held<2;held++) {
            begin();
            if (held) person(kCGEventMouseMoved,300,300);
            person(type.unsignedIntValue,300,300);
            check(phase()==Paused && !rich,"a click, a scroll or a key elsewhere takes the Mac back at once");
        }
    begin();
    person(kCGEventMouseMoved,1000,130);
    person(kCGEventKeyDown,1000,130);
    check(phase()==Paused,"a key does, also over the popup");
    begin();
    for (int i=0;i<44;i++) { person(kCGEventMouseMoved,300+i*5,300); pass(.05); }
    check(phase()==Paused && !rich,"so does a mouse still moving after two seconds");

    // What Rich was about to do waits with him and is done once.
    __block BOOL done=NO, sent=NO;
    BOOL (^current)(void)=^BOOL { return !c.paused; };
    void (^click)(void)=^{
        done=sent=NO;
        presses=0;
        dispatch_async(dispatch_get_global_queue(0,0),^{
            // As Computer.m does it: wait, look, act. Again when a hand came before the press.
            BOOL ok;
            do {
                if (![c ready:current]) { ok=NO; break; }
                [c look];
                ok=[c pointer:@"left_click" from:CGPointZero to:CGPointMake(600,400) scroll:0 current:current];
            } while (!ok && !c.pressed && c.handed);
            sent=ok; done=YES;
        });
    };
    begin();
    person(kCGEventMouseMoved,300,300);
    click();
    pass(.4);
    check(!presses && !done,"nothing is clicked while he waits");
    pass(1);
    check(done && sent && presses==1,"then it is");
    begin();
    handComes=YES;
    click();
    pass(.4);
    check(!presses && phase()==Held,"a press the hand came before is held back");
    pass(1.2);
    check(done && sent && presses==1 && atPress==Armed,"and done once");
    begin();
    person(kCGEventMouseMoved,300,300);
    click();
    pass(.1);
    person(kCGEventLeftMouseDown,300,300);
    pass(.3);
    check(done && !sent && !presses,"never after the person took the Mac back");

    // Planned before the hand came: never sent afterwards without another look.
    begin();
    [c look];
    person(kCGEventMouseMoved,300,300);
    pass(1);
    check(phase()==Armed && c.handed,"he may go on");
    __block BOOL old=YES;
    dispatch_async(dispatch_get_global_queue(0,0),^{
        old=[c pointer:@"left_click" from:CGPointZero to:CGPointMake(600,400) scroll:0 current:current] ||
            [c sendKey:0 flags:0 text:@"a" pid:0 current:current];
        done=YES;
    });
    done=NO; presses=0;
    pass(.3);
    check(done && !old && !presses && !posted,"but not on what he saw before");

    // The person moves the mouse in the middle of a drag: let go there, no pull.
    begin();
    [c look];
    done=NO; sent=YES; released=0; pulled=0; handComesAt=4;
    dispatch_async(dispatch_get_global_queue(0,0),^{
        sent=[c pointer:@"left_click_drag" from:CGPointMake(200,200) to:CGPointMake(700,200) scroll:0 current:current];
        done=YES;
    });
    pass(1);
    check(done && !sent && c.pressed && released==1 && pulled<=4 && hypot(letGo.x-cursor.x,letGo.y-cursor.y)<1,"a drag is let go where the hand is and does not pull against it");

    // Allowed on a card: he begins when the mouse is still. Allowed before: at once.
    begin();
    [c pauseForApproval];
    check(!rich,"no eye while he asks");
    [c allowOnce];
    check(phase()==Held && rich,"a press on a card");
    pass(.9);
    check(phase()==Armed,"and he begins");
    [c stop];
    check(!rich,"no eye after the end");

    if (!failed) puts("hand: waiting, his popup, the drag of the bar, taking the Mac back, no lost or double press, no pull against a hand");
    return failed ? 1 : 0;
}}
