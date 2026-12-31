// The real Computer.m on an accessibility tree in memory. No window, app,
// picture or input: the system calls below are stand-ins. Field values and
// sizes are the ones Safari and Chrome gave in the test guest on macOS 15.7.
#import <Carbon/Carbon.h>
#import "../Panel.h"
#import "../Computer.h"
#import "../Allow.h"
#import <ApplicationServices/ApplicationServices.h>

@interface Node : NSObject
@property(nonatomic,strong) NSMutableDictionary *a;
@property CGWindowID number;
@end
@implementation Node
@end
static CGWindowID lastNumber;
static const CGRect W={{0,0},{1200,800}};
static Node *node(NSString *role, CGRect r, NSDictionary *more, NSArray *kids) {
    Node *n=[Node new];
    n.number=++lastNumber;
    n.a=[@{@"AXRole":role,@"AXChildren":kids ?: @[]} mutableCopy];
    n.a[@"AXPosition"]=CFBridgingRelease(AXValueCreate(kAXValueCGPointType,&r.origin));
    n.a[@"AXSize"]=CFBridgingRelease(AXValueCreate(kAXValueCGSizeType,&r.size));
    if (more) [n.a addEntriesFromDictionary:more];
    return n;
}
static Node *theApp, *afterTab, *coming;
static int switched, reads, looks, silent, busy;
static AXError fSet(AXUIElementRef e, CFStringRef k, CFTypeRef v) {
    if ([(__bridge NSString *)k isEqual:@"AXEnhancedUserInterface"]) switched++;
    if ([(__bridge NSString *)k isEqual:@"AXMinimized"]) ((__bridge Node *)(void *)e).a[@"AXMinimized"]=(__bridge id)v;
    return kAXErrorSuccess;
}
static AXError fCopy(AXUIElementRef e, CFStringRef k, CFTypeRef *out) {
    // A page moves its focus a few readings after the Tab.
    if (afterTab && [(__bridge NSString *)k isEqual:@"AXFocusedUIElement"] && ++reads>6) {
        theApp.a[@"AXFocusedUIElement"]=afterTab;
        afterTab=nil;
    }
    if (coming && [(__bridge NSString *)k isEqual:@"AXFocusedWindow"] && ++looks>3) {
        theApp.a[@"AXFocusedWindow"]=theApp.a[@"AXMainWindow"]=coming;
        coming=nil;
    }
    if (busy) usleep((useconds_t)busy);
    // An app that was out of sight for long lets the first questions run out.
    if (silent && [(__bridge NSString *)k isEqual:@"AXMenuBar"] && silent--) return kAXErrorCannotComplete;
    if (((__bridge Node *)(void *)e).a[@"closed"]) return kAXErrorInvalidUIElement;
    id v=((__bridge Node *)(void *)e).a[(__bridge NSString *)k];
    if (!v) return kAXErrorNoValue;
    *out=CFBridgingRetain(v);
    return kAXErrorSuccess;
}
static AXUIElementRef fApp(pid_t p) { (void)p; return (AXUIElementRef)CFBridgingRetain(theApp); }
static AXError fTime(AXUIElementRef e, float t) { (void)e; (void)t; return kAXErrorSuccess; }

@interface FApp : NSObject
@property(copy) NSString *bundleIdentifier, *localizedName;
@property(strong) NSURL *bundleURL;
@property pid_t processIdentifier, processID;
@property(getter=isActive) BOOL active;
@property(getter=isTerminated) BOOL terminated;
@property(getter=isHidden) BOOL hidden;
@property(readonly) BOOL finishedLaunching;
@property(readonly) NSApplicationActivationPolicy activationPolicy;
- (BOOL)unhide;
+ (instancetype)runningApplicationWithProcessIdentifier:(pid_t)p;
@end
static void reveal(void);
static int cards, clicks, begun, waits, hands, looked;
// An app that shows its window only once it is brought forward.
static BOOL shy;
static int startedAt, forwardAt;
static FApp *front, *running, *closed;
@implementation FApp
- (BOOL)finishedLaunching { return YES; }
- (NSApplicationActivationPolicy)activationPolicy { return NSApplicationActivationPolicyRegular; }
+ (instancetype)runningApplicationWithProcessIdentifier:(pid_t)p { (void)p; return front; }
+ (NSArray *)runningApplicationsWithBundleIdentifier:(NSString *)b { (void)b; return running ? @[running] : @[]; }
- (BOOL)hide { return self.hidden=YES; }
- (BOOL)unhide { self.hidden=NO; reveal(); return YES; }
- (BOOL)activateWithOptions:(NSUInteger)o { if (!o) { front=self; self.active=YES; self.hidden=NO; } return !o; }
@end
// What macOS lists itself, front to back. Accessibility can leave out windows
// of a hidden app until it is in sight again.
static NSMutableArray<Node *> *unlisted;
static Node *returning;
static int returnsIn;
static CFArrayRef fList(CGWindowListOption option, CGWindowID relative) {
    (void)relative;
    // The window of a message the server refused comes back.
    if (returning && !--returnsIn) {
        [returning.a removeObjectForKey:@"closed"];
        theApp.a[@"AXWindows"]=@[returning];
        theApp.a[@"AXFocusedWindow"]=theApp.a[@"AXMainWindow"]=returning;
        returning=nil;
    }
    NSMutableArray *nodes=[NSMutableArray array], *out=[NSMutableArray array];
    for (id n in [@[theApp.a[@"AXFocusedWindow"] ?: NSNull.null] arrayByAddingObjectsFromArray:theApp.a[@"AXWindows"] ?: @[]])
        if (n!=NSNull.null && ![nodes containsObject:n]) [nodes addObject:n];
    if (option==kCGWindowListOptionAll) [nodes addObjectsFromArray:unlisted ?: @[]];
    else if (running.hidden) [nodes removeAllObjects];
    for (Node *n in nodes)
        [out addObject:@{(id)kCGWindowOwnerPID:@(getpid()),(id)kCGWindowLayer:@0,(id)kCGWindowNumber:@(n.number),
            (id)kCGWindowBounds:CFBridgingRelease(CGRectCreateDictionaryRepresentation(W))}];
    return CFBridgingRetain(out);
}
static void reveal(void) {
    theApp.a[@"AXWindows"]=[theApp.a[@"AXWindows"] ?: @[] arrayByAddingObjectsFromArray:unlisted ?: @[]];
    if (!theApp.a[@"AXFocusedWindow"]) theApp.a[@"AXFocusedWindow"]=theApp.a[@"AXMainWindow"]=unlisted.firstObject;
    unlisted=nil;
}
// Raising a window puts it in front. The menu command makes a new one.
static NSMutableArray *raised;
static void openWindow(NSString *title);
static AXError fPerform(AXUIElementRef e, CFStringRef what) {
    Node *n=(__bridge Node *)(void *)e;
    if ([(__bridge NSString *)what isEqual:@"AXPress"]) {
        // The person's window is in front for a moment before the new one is.
        Node *old=unlisted.firstObject;
        running.hidden=NO;
        reveal();
        openWindow(n.a[@"opens"] ?: @"Untitled");
        if (old) { coming=theApp.a[@"AXFocusedWindow"]; theApp.a[@"AXFocusedWindow"]=theApp.a[@"AXMainWindow"]=old; looks=0; }
    }
    else {
        [raised addObject:n.a[@"AXTitle"] ?: @""];
        theApp.a[@"AXFocusedWindow"]=theApp.a[@"AXMainWindow"]=n;
    }
    return kAXErrorSuccess;
}
static NSMutableArray *addresses;
static OSStatus fProcess(pid_t pid, ProcessSerialNumber *number) { (void)pid; *number=(ProcessSerialNumber){0,1}; return noErr; }
static OSStatus fFront(const ProcessSerialNumber *number, OptionBits how) {
    (void)number;
    [running activateWithOptions:how==kSetFrontProcessFrontWindowOnly ? 0 : 1];
    forwardAt=waits;
    if (shy) { shy=NO; openWindow(@"Untitled"); }
    return noErr;
}
@interface FWorkspace : NSObject
@end
@implementation FWorkspace
+ (FWorkspace *)sharedWorkspace { return [FWorkspace new]; }
- (id)frontmostApplication { return front; }
- (NSURL *)URLForApplicationToOpenURL:(NSURL *)u { (void)u; return [NSURL fileURLWithPath:@"/Applications/Safari.app"]; }
- (NSURL *)URLForApplicationWithBundleIdentifier:(NSString *)b { (void)b; return nil; }
- (void)openURLs:(NSArray *)a withApplicationAtURL:(id)b configuration:(NSWorkspaceOpenConfiguration *)c completionHandler:(void (^)(FApp *,NSError *))d {
    (void)b;
    [addresses addObject:@[[a.firstObject absoluteString],((Node *)theApp.a[@"AXFocusedWindow"]).a[@"AXTitle"] ?: @"",@(c.activates)]];
    d(running,nil);
}
- (void)openApplicationAtURL:(id)a configuration:(NSWorkspaceOpenConfiguration *)b completionHandler:(void (^)(FApp *,NSError *))c {
    (void)a;
    // Chrome started for a private window shows nothing else.
    if ([b.arguments containsObject:@"--incognito"]) openWindow(@"Private");
    // As Launch Services does it: the app comes forward with all it has. One
    // that was closed comes with what the person had open last.
    if (!running) running=closed;
    if (shy) { startedAt=waits; c(running,nil); return; }
    [raised addObject:@"everything"];
    front=running; running.active=YES; running.hidden=NO;
    c(running,nil);
}
@end
@interface FWindow : NSObject
@property CGRect frame;
@property CGWindowID windowID;
@property NSInteger windowLayer;
@property BOOL isOnScreen;
@property(copy) NSString *title;
@property(strong) FApp *owningApplication;
@end
@implementation FWindow
@end
@interface FSources : NSObject
@property(strong) NSArray *windows, *displays;
@end
@implementation FSources
@end
@interface FFilter : NSObject
@property(nonatomic,readonly) float pointPixelScale;
@end
@implementation FFilter
- (float)pointPixelScale { return 1; }
- (instancetype)initWithDesktopIndependentWindow:(id)w { (void)w; return [super init]; }
- (instancetype)initWithDisplay:(id)d includingWindows:(id)w { (void)d; (void)w; return [super init]; }
@end

// macOS answers nothing about the screen until the card is up, so a card
// that waits for the capture check never comes in time.
static dispatch_semaphore_t cardUp;
static BOOL held, late, asked, down;
static int waited;
// What the program does with Send: takes the message or keeps it open. What the person
// asked for still stands, until they write something at the time of a hand.
static BOOL refuses, ended, deaf, failing, away;
static NSString *after;
// Send closes the window: 1 for good, 2 until the server has refused it.
static int closes;
static NSArray *written;
static bool saves(const char *text) { return text!=NULL; }
// A hand comes on the mouse just before this many more inputs. It changes what CHANGE does.
static int handIn=-1;
static void (^change)(void);
static BOOL handNow(void) {
    if (handIn<0 || handIn--) return NO;
    hands++;
    if (change) change();
    return YES;
}
SCShareableContent *rvSources(void) {
    if (held && dispatch_semaphore_wait(cardUp,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))) late=YES;
    FWindow *w=[FWindow new];
    w.frame=W; w.windowID=[(Node *)theApp.a[@"AXFocusedWindow"] number]; w.isOnScreen=YES; w.title=@"Page"; w.owningApplication=front;
    FSources *s=[FSources new];
    s.windows=@[w]; s.displays=@[];
    return (id)s;
}
static id fCapture(id f, CGRect r, BOOL w, CGFloat scale) {
    (void)f; (void)w; (void)scale;
    NSBitmapImageRep *b=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(int)r.size.width
        pixelsHigh:(int)r.size.height bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    memset(b.bitmapData,200,(size_t)(b.bytesPerRow*b.pixelsHigh));
    return b;
}

static NSMutableArray *sent, *landed, *where, *codes;
static Node *addressField(void) {
    Node *field=node(@"AXTextField",CGRectMake(300,40,400,19),@{@"AXTitle":@"Address"},nil);
    field.a[@"AXParent"]=node(@"AXToolbar",W,nil,@[field]);
    return field;
}
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation RVControl
- (BOOL)sendKey:(CGKeyCode)c flags:(CGEventFlags)f text:(NSString *)t pid:(pid_t)p current:(BOOL (^)(void))cur {
    (void)p; (void)cur;
    if (handNow()) return NO;
    if (c==48 && theApp.a[@"next"]) { reads=0; afterTab=theApp.a[@"next"]; }
    if (t) [where addObject:((Node *)theApp.a[@"AXFocusedWindow"]).a[@"AXTitle"] ?: @""];
    if (t) [landed addObject:@[((Node *)theApp.a[@"AXFocusedUIElement"]).a[@"AXTitle"] ?: @"",t]];
    [codes addObject:@(c)];
    // The shortcut leads to the address field, unless a question keeps the keyboard.
    if (c==kVK_ANSI_L && !deaf) theApp.a[@"AXFocusedUIElement"]=addressField();
    // A box changes for the key alone, unless the page holds it.
    Node *at=theApp.a[@"AXFocusedUIElement"];
    if (t && at.a[@"holds"]) at.a[@"AXValue"]=[at.a[@"AXValue"] ?: @"" stringByAppendingString:t];
    if (c==49 && !t && [at.a[@"AXRole"] isEqual:@"AXCheckBox"] && !at.a[@"held"]) at.a[@"AXValue"]=@(![at.a[@"AXValue"] intValue]);
    [sent addObject:t ?: c==36 ? (f&kCGEventFlagMaskShift ? @"<shift-return>" : @"<return>") : @"<key>"];
    return YES;
}
- (BOOL)prepareComputer { return YES; }
- (BOOL)goAhead { begun++; return YES; }
- (BOOL)ready:(BOOL (^)(void))cur { waits++; return cur() && !(away && waited++); }
- (void)look { looked=hands; }
- (BOOL)handed { return looked!=hands; }
- (BOOL)pressed { return down; }
- (BOOL)pauseForApproval { return YES; }
- (BOOL)pointer:(NSString *)a from:(CGPoint)f to:(CGPoint)t scroll:(int)d current:(BOOL (^)(void))cur {
    (void)a; (void)f; (void)t; (void)d;
    down=!handNow() && cur();
    if (!down) return NO;
    clicks++;
    if (!refuses) for (Node *field in written) field.a[@"AXValue"]=after ?: @"";
    if (closes) {
        Node *win=theApp.a[@"AXFocusedWindow"];
        win.a[@"closed"]=@YES;
        theApp.a[@"AXWindows"]=@[];
        [theApp.a removeObjectsForKeys:@[@"AXFocusedWindow",@"AXMainWindow"]];
        if (closes>1) { returning=win; returnsIn=5; }
    }
    if (failing) openWindow(@"The message was not sent");
    return YES;
}
- (BOOL)beginComputer { return YES; }
- (BOOL)live { return YES; }
@end
static NSInteger answer=2;
// The real panel and card without a window: what a card says on the Mac and what
// it tells the phone.
static NSMutableArray<NSString *> *macFoot, *phoneFoot;
static RVPanel *told;
@interface RVPanel (Test)
- (NSDictionary *)told:(NSString *)t preview:(NSData *)i buttons:(NSArray *)b ways:(BOOL)w;
@end
@interface FPanel : RVPanel
@end
@implementation FPanel
- (NSInteger)ask:(NSString *)t text:(NSString *)x preview:(NSData *)i buttons:(NSArray *)b while:(BOOL (^)(void))c {
    (void)x; (void)c;
    if (self.shared) {
        told=self;
        [macFoot addObject:self.content.foot ?: @""];
        [phoneFoot addObject:[self told:t preview:i buttons:b ways:NO][@"foot"]];
    }
    asked=YES;
    cards++;
    dispatch_semaphore_signal(cardUp);
    return answer;
}
- (NSInteger)askWays:(NSString *)t while:(BOOL (^)(void))c { return [self ask:t text:@"" preview:nil buttons:@[] while:c]; }
- (void)working {}
- (void)progress:(NSString *)t text:(NSString *)x { (void)t; (void)x; }
@end
#pragma clang diagnostic pop

// What the pointer would press.
static Node *under;
static AXUIElementRef fWide(void) { return (AXUIElementRef)CFBridgingRetain(theApp); }
static AXError fAt(AXUIElementRef a, float x, float y, AXUIElementRef *hit) {
    (void)a; (void)x; (void)y;
    *hit=(AXUIElementRef)CFBridgingRetain(under ?: theApp.a[@"AXFocusedWindow"]);
    return kAXErrorSuccess;
}
static AXError fPid(AXUIElementRef e, pid_t *pid) { (void)e; *pid=front.processIdentifier; return kAXErrorSuccess; }

#define AXUIElementCreateSystemWide fWide
#define AXUIElementCopyElementAtPosition fAt
#define AXUIElementGetPid fPid
#define AXUIElementCopyAttributeValue fCopy
#define AXUIElementCreateApplication fApp
#define AXUIElementSetMessagingTimeout fTime
#define AXUIElementSetAttributeValue fSet
#define AXUIElementPerformAction fPerform
#define CGWindowListCopyWindowInfo fList
#define GetProcessForPID fProcess
#define SetFrontProcessWithOptions fFront
#define NSWorkspace FWorkspace
#define NSRunningApplication FApp
#define SCContentFilter FFilter
#define rvCaptureAtScale fCapture
#include "../Recipients.m"
#include "../Computer.m"
#undef NSWorkspace
#undef NSRunningApplication

static int failed;
static void check(BOOL ok, NSString *what) {
    if (ok) return;
    failed++;
    fprintf(stderr,"FAIL %s\n",what.UTF8String);
}
static NSArray *go(RVComputer *c, NSDictionary *step) {
    RVPanel *panel=[FPanel new];
    panel.control=[RVControl new];
    panel.content=[RVCard new];
    panel.content.company=@"Acme";
    if ([c respondsToSelector:NSSelectorFromString(@"setStillAsked:")]) [c setValue:^BOOL(NSNumber *entry){ (void)entry; return !ended; } forKey:@"stillAsked"];
    return [c step:step panel:panel task:@"A job" current:^BOOL{ return YES; }];
}
static RVComputer *make(NSString *bundle, NSString *name, id focus) {
    NSURL *url=[NSURL fileURLWithPath:[NSString stringWithFormat:@"/Applications/%@.app",name]];
    front=[FApp new];
    front.bundleIdentifier=bundle; front.localizedName=name; front.bundleURL=url; front.active=YES;
    front.processIdentifier=front.processID=getpid();
    Node *win=node(@"AXWindow",W,nil,focus ? @[focus] : @[]);
    theApp=node(@"AXApplication",W,@{@"AXFocusedWindow":win,@"AXMainWindow":win},nil);
    if (focus) theApp.a[@"AXFocusedUIElement"]=focus;
    unlisted=nil;
    RVComputer *c=[RVComputer new];
    // These tests are about fields: the page is one the person named.
    @try { [c setValue:[NSMutableArray arrayWithObject:win] forKey:@"_chosen"]; [c setValue:[NSMutableArray array] forKey:@"_ours"];
        [c setValue:[NSMutableDictionary dictionary] forKey:@"_before"]; } @catch (NSException *e) { (void)e; }
    [c setValue:@{name:url.URLByResolvingSymlinksInPath} forKey:@"_apps"];
    [c setValue:[RVControl new] forKey:@"_control"];
    sent=[NSMutableArray array];
    return c;
}
// What a browser window shows of itself: its toolbar with SIGN on a button, or as what
// the address field is, and the page by the name PAGE.
static NSArray *showing(NSString *sign, BOOL field, NSString *page) {
    Node *item=node(field ? @"AXTextField" : @"AXButton",CGRectMake(0,0,1,1),@{field ? @"AXDescription" : @"AXTitle":sign},nil);
    NSMutableArray *parts=[NSMutableArray arrayWithObject:node(@"AXGroup",CGRectMake(0,0,1,1),nil,@[node(@"AXToolbar",CGRectMake(0,0,1,1),nil,@[item])])];
    if (page.length) [parts addObject:node(@"AXGroup",CGRectMake(0,0,1,1),nil,@[node(@"AXWebArea",CGRectMake(0,0,1,1),@{field ? @"AXDescription" : @"AXTitle":page},nil)])];
    return parts;
}
static void openWindow(NSString *title) {
    Node *win=node(@"AXWindow",W,@{@"AXTitle":title},showing([title isEqual:@"Private"] ? @"smart search field in a private window" : @"smart search field",YES,nil));
    theApp.a[@"AXWindows"]=[@[win] arrayByAddingObjectsFromArray:theApp.a[@"AXWindows"] ?: @[]];
    theApp.a[@"AXFocusedWindow"]=theApp.a[@"AXMainWindow"]=win;
}
// An app the person has one window open in, behind another app.
static RVComputer *visit(NSString *bundle, NSString *name, NSArray *newIn) {
    RVComputer *c=make(bundle,name,nil);
    running=front;
    front=[FApp new];
    front.bundleURL=[NSURL fileURLWithPath:@"/Applications/Other.app"];
    running.active=NO;
    theApp.a[@"AXWindows"]=@[];
    openWindow(@"Diary");
    Node *item=node(@"AXMenuItem",W,@{@"AXTitle":@"New Window",@"AXMenuItemCmdChar":@"N",@"AXMenuItemCmdModifiers":@0},nil);
    theApp.a[@"AXMenuBar"]=node(@"AXMenuBar",W,nil,@[node(@"AXMenuBarItem",W,nil,@[node(@"AXMenu",W,nil,@[item,
        node(@"AXMenuItem",W,@{@"AXTitle":@"New Private Window",@"AXMenuItemCmdChar":@"N",@"AXMenuItemCmdModifiers":@1,@"opens":@"Private"},nil)])])]);
    raised=[NSMutableArray array];
    addresses=[NSMutableArray array];
    @try { [c setValue:[NSSet setWithArray:newIn] forKey:@"_newIn"]; } @catch (NSException *e) { (void)e; }
    return c;
}
static NSDictionary *seen(NSArray *view) {
    NSMutableDictionary *said=[NSMutableDictionary dictionary];
    for (NSDictionary *part in view) {
        if ([part[@"type"] isEqual:@"image"]) said[@"image"]=@YES;
        id info=part[@"text"] ? [NSJSONSerialization JSONObjectWithData:[part[@"text"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
        if ([info isKindOfClass:NSDictionary.class]) [said addEntriesFromDictionary:info];
    }
    return said;
}
// A mail window: To, Cc, a text that names Dana Reed and a Send button.
static void to(Node *window, NSString *to, NSString *cc) {
    Node *send=node(@"AXButton",CGRectMake(20,500,80,24),@{@"AXTitle":@"Send"},nil);
    NSMutableArray *parts=[NSMutableArray array];
    int y=80;
    for (NSArray *line in @[@[@"To:",to],@[@"Cc",cc],@[@"Subject",@""]]) {
        [parts addObject:node(@"AXStaticText",CGRectMake(20,y,40,19),@{@"AXValue":line[0]},nil)];
        [parts addObject:node(@"AXTextField",CGRectMake(80,y,400,19),@{@"AXTitle":line[0],@"AXValue":line[1]},nil)];
        y+=30;
    }
    Node *text=node(@"AXTextArea",CGRectMake(20,160,400,200),@{@"AXTitle":@"Message",@"AXValue":@"For Dana Reed, dana@testco.example: the plan"},nil);
    written=@[text];
    [parts addObject:text];
    // Apple Mail has this button in every draft.
    [parts addObject:node(@"AXButton",CGRectMake(120,500,80,24),@{@"AXDescription":@"Include Attachments"},nil)];
    [parts addObject:send];
    Node *form=node(@"AXGroup",CGRectMake(10,70,600,500),nil,parts);
    send.a[@"AXParent"]=form;
    form.a[@"AXParent"]=window;
    window.a[@"AXChildren"]=@[form];
    under=send;
}
// As if the job had typed what stands there into an empty message.
static void wrote(RVComputer *c) {
    NSMapTable *all=[NSMapTable strongToStrongObjectsMapTable];
    for (Node *field in written) [all setObject:field.a[@"AXValue"] forKey:field];
    @try { [c setValue:all forKey:@"_wrote"]; } @catch (NSException *e) { (void)e; }
}
static RVComputer *draft(NSString *whom, NSString *cc) {
    RVComputer *c=make(@"com.apple.mail",@"Mail",nil);
    to(theApp.a[@"AXFocusedWindow"],whom,cc);
    wrote(c);
    refuses=ended=NO;
    return c;
}
// ASKED: who gets it, or the entry with "to", "cc" and "bcc".
static NSDictionary *sending(NSString *kind, NSString *target, id asked) {
    NSMutableDictionary *entry=[@{@"id":@7,@"what":@"the plan",@"words":@"send it"} mutableCopy];
    [entry addEntriesFromDictionary:[asked isKindOfClass:NSArray.class] ? @{@"to":asked} : asked];
    return @{@"action":@"confirm_click",@"frame":@1,@"coordinate":@[@60,@512],@"kind":kind,@"asked":[asked count] ? @[entry] : @[],
        @"effects":@[@{@"target":target,@"details":@"The delivery plan"}]};
}
static void end(RVComputer *c) {
    SEL name=NSSelectorFromString(@"giveBack");
    if ([c respondsToSelector:name]) ((void (*)(id,SEL))[c methodForSelector:name])(c,name);
}
static NSDictionary *record(RVComputer *c) {
    SEL name=NSSelectorFromString(@"record");
    return [c respondsToSelector:name] ? [c valueForKey:@"record"] : @{};
}

// What was typed, then the first words the worker reads.
static NSArray *typed(NSArray *app, NSString *role, NSString *value, NSString *text) {
    Node *box=node(role,CGRectMake(300,120,400,19),@{@"AXValue":value},nil);
    RVComputer *c=make(app[0],app[1],box);
    go(c,@{@"action":@"screenshot"});
    NSArray *view=go(c,@{@"action":@"type",@"frame":@1,@"text":text});
    return @[[sent componentsJoinedByString:@""],view.firstObject[@"text"] ?: @""];
}

int main(void) { @autoreleasepool {
    cardUp=dispatch_semaphore_create(0);

    // The card waits for nothing macOS has to answer.
    make(@"com.richos.app",@"RichOS",nil);
    held=YES;
    answer=-1;
    (void)go([RVComputer new],@{@"action":@"begin",@"apps":@[@"TextEdit"]});
    check(asked && !late,@"the card stood before the screen check was over");
    held=NO;

    NSArray *safari=@[@"com.apple.Safari",@"Safari"], *chrome=@[@"com.google.Chrome",@"Google Chrome"];
    // The page says one line, in Chrome also about a field with suggestions.
    for (NSArray *box in @[@[safari,@"AXTextField"],@[chrome,@"AXTextField"],@[chrome,@"AXComboBox"]])
        for (NSString *value in @[@"",@"Hi"]) {
            NSString *what=[NSString stringWithFormat:@"%@ %@ holding \"%@\"",box[0][1],box[1],value];
            NSArray *one=typed(box[0],box[1],value,@"casey@example.com\n");
            check([one[0] isEqual:@"casey@example.com"] && ![one[1] hasPrefix:@"No input"],[what stringByAppendingString:@": the last break is left out"]);
            NSArray *list=typed(box[0],box[1],value,@"OK\nOK\nReview");
            check(![list[0] length] && [list[1] containsString:@"takes one line"] && [list[1] containsString:@"one line at a time"],
                  [what stringByAppendingString:@": a list is refused with the reason"]);
            NSArray *alone=typed(box[0],box[1],value,@"\n");
            check(![alone[0] length] && [alone[1] hasPrefix:@"No input sent. This field takes one line"],
                  [what stringByAppendingString:@": a break alone says nothing was sent"]);
        }
    // A message box keeps its paragraphs, whatever Safari calls it. So does a
    // field Safari says nothing certain about.
    NSString *letter=@"Hi Casey,\n\nAt 3 pm.", *whole=@"Hi Casey,<shift-return><shift-return>At 3 pm.";
    for (NSArray *box in @[@[safari,@"AXTextArea",@""],@[chrome,@"AXTextArea",@"Hi"],@[safari,@"AXTextField",@"\n"],
                           @[safari,@"AXComboBox",@"\n"],@[safari,@"AXComboBox",@"Hi"],@[safari,@"AXComboBox",@""]])
        check([typed(box[0],box[1],box[2],letter)[0] isEqual:whole],
              [NSString stringWithFormat:@"%@ %@ holding \"%@\" keeps its paragraphs",box[0][1],box[1],box[2]]);

    // Browsers built on Chromium show their page fields only when asked.
    for (NSArray *app in @[@[@"com.google.Chrome",@"Google Chrome"],@[@"com.microsoft.edgemac",@"Microsoft Edge"],
                           @[@"com.brave.Browser",@"Brave Browser"],@[@"company.thebrowser.Browser",@"Arc"],
                           @[@"com.vivaldi.Vivaldi",@"Vivaldi"]]) {
        switched=0;
        go(make(app[0],app[1],nil),@{@"action":@"screenshot"});
        check(switched>0,[app[1] stringByAppendingString:@" is asked for its page fields"]);
    }
    // A window the person had open is theirs. Its title is all a job gets
    // until it asks for that window. Nothing comes forward before.
    NSString *edit=@"com.apple.TextEdit";
    RVComputer *c=visit(edit,@"TextEdit",@[]);
    NSDictionary *view=seen(go(c,@{@"action":@"open",@"frame":@0,@"text":@"TextEdit"}));
    check(!view[@"image"] && [view[@"already_open"] isEqual:@[@[@1,@"Diary"]]] && !raised.count,
          @"the person's document stays where it is and out of the picture");
    view=seen(go(c,@{@"action":@"window",@"frame":view[@"frame"] ?: @1,@"number":@1}));
    check([view[@"image"] boolValue] && [raised isEqual:@[@"Diary"]],@"the window the job means comes forward and is seen");

    // Something new starts in a window of its own, also from a hidden app.
    for (NSNumber *hidden in @[@NO,@YES]) {
        c=visit(edit,@"TextEdit",@[@"TextEdit"]);
        running.hidden=hidden.boolValue;
        Node *diary=[theApp.a[@"AXWindows"] firstObject];
        view=seen(go(c,@{@"action":@"open",@"frame":@0,@"text":@"TextEdit"}));
        check([view[@"image"] boolValue] && [raised isEqual:@[@"Untitled"]],@"only the new window comes forward");
        check(!hidden.boolValue || [diary.a[@"AXMinimized"] boolValue],@"a hidden document stays off the screen");
        // Closing it leaves the person's in front. That is no picture either.
        theApp.a[@"AXWindows"]=@[diary];
        theApp.a[@"AXFocusedWindow"]=theApp.a[@"AXMainWindow"]=diary;
        check(!seen(go(c,@{@"action":@"screenshot"}))[@"image"],@"what is left after closing is not pictured");
        end(c);
        check(running.hidden==hidden.boolValue && ![diary.a[@"AXMinimized"] boolValue],@"the app is as it was when the job ends");
    }
    c=visit(edit,@"TextEdit",@[@"TextEdit"]);
    running.hidden=YES;
    Node *kept=[theApp.a[@"AXWindows"] firstObject];
    silent=3;
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"TextEdit"});
    end(c);
    check(!running.hidden && ![kept.a[@"AXMinimized"] boolValue] && [raised containsObject:@"Diary"] && [raised.lastObject isEqual:@"Untitled"],
          @"the result stays in front and the person's document is out of the Dock, also when the app is slow to answer");

    // The person's document is not even listed while its app is hidden. It is
    // in front for a moment when the app comes into sight.
    for (NSArray *newIn in @[@[@"TextEdit"],@[]]) {
        c=visit(edit,@"TextEdit",newIn);
        running.hidden=YES;
        Node *diary=[theApp.a[@"AXWindows"] firstObject];
        unlisted=[NSMutableArray arrayWithObject:diary];
        theApp.a[@"AXWindows"]=@[];
        [theApp.a removeObjectsForKeys:@[@"AXFocusedWindow",@"AXMainWindow"]];
        view=seen(go(c,@{@"action":@"open",@"frame":@0,@"text":@"TextEdit"}));
        NSString *shown=((Node *)theApp.a[@"AXFocusedWindow"]).a[@"AXTitle"];
        check(newIn.count ? [view[@"image"] boolValue] && [shown isEqual:@"Untitled"] && [diary.a[@"AXMinimized"] boolValue] :
              !view[@"image"] && [view[@"already_open"] isEqual:@[@[@1,@"Diary"]]],@"a document no list showed is still the person's");
        end(c);
    }

    // A closed app starts with what the person had open last.
    for (NSArray *newIn in @[@[],@[@"TextEdit"]]) {
        c=visit(edit,@"TextEdit",newIn);
        closed=running;
        running=nil;
        view=seen(go(c,@{@"action":@"open",@"frame":@0,@"text":@"TextEdit"}));
        NSString *shown=((Node *)theApp.a[@"AXFocusedWindow"]).a[@"AXTitle"];
        check(newIn.count ? [view[@"image"] boolValue] && [shown isEqual:@"Untitled"] :
              !view[@"image"] && [view[@"already_open"] isEqual:@[@[@1,@"Diary"]]],@"a restored document is the person's");
    }

    // One that shows its window only in front is brought there after some seconds,
    // never while the hand is on the mouse.
    c=visit(edit,@"TextEdit",@[@"TextEdit"]);
    closed=running;
    running=nil;
    theApp.a[@"AXWindows"]=@[];
    [theApp.a removeObjectsForKeys:@[@"AXFocusedWindow",@"AXMainWindow"]];
    shy=YES;
    forwardAt=0;
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"TextEdit"});
    check(forwardAt>startedAt,@"an app that starts slowly comes forward only after another wait for the hand");
    shy=NO;
    // An editor that runs without a window gets one, whichever way it is asked for.
    for (NSNumber *later in @[@NO,@YES]) {
        c=visit(edit,@"TextEdit",later.boolValue ? @[] : @[@"TextEdit"]);
        theApp.a[@"AXWindows"]=@[];
        [theApp.a removeObjectsForKeys:@[@"AXFocusedWindow",@"AXMainWindow"]];
        view=seen(go(c,@{@"action":@"open",@"frame":@0,@"text":@"TextEdit"}));
        if (later.boolValue) view=seen(go(c,@{@"action":@"new_window",@"frame":[c valueForKey:@"_frame"]}));
        NSString *shown=((Node *)theApp.a[@"AXFocusedWindow"]).a[@"AXTitle"];
        check([view[@"image"] boolValue] && [shown isEqual:@"Untitled"],@"a running editor without a window gets a new document");
    }

    // The person takes the Mac back, opens a window of their own and presses
    // Continue. It is theirs, as is one that comes without the job doing it.
    c=visit(edit,@"TextEdit",@[@"TextEdit"]);
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"TextEdit"});
    [c pause];
    openWindow(@"Letter");
    [c keepAwake];
    view=seen(go(c,@{@"action":@"screenshot"}));
    check(!view[@"image"] && [[view[@"already_open"] description] containsString:@"Letter"],@"a window opened during a pause is the person's");
    c=visit(edit,@"TextEdit",@[@"TextEdit"]);
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"TextEdit"});
    @try { [c setValue:@0 forKey:@"_acted"]; } @catch (NSException *e) { (void)e; }
    openWindow(@"Reminder");
    check(!seen(go(c,@{@"action":@"screenshot"}))[@"image"],@"a window that only is new is not the job's");

    // An address opens beside the person's tabs, never among them.
    c=visit(@"com.apple.Safari",@"Safari",@[]);
    where=[NSMutableArray array];
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"https://example.org/"});
    check(!addresses.count && [[sent componentsJoinedByString:@""] containsString:@"https://example.org/"] &&
          [[NSSet setWithArray:where] isEqual:[NSSet setWithObject:@"Untitled"]] && [raised isEqual:@[@"Untitled"]],
          @"an address goes to a window of the job");
    // The browser is in sight and lists no window. The person's is still there.
    RVComputer *silentOne=visit(@"com.apple.Safari",@"Safari",@[]);
    unlisted=[NSMutableArray arrayWithObject:[theApp.a[@"AXWindows"] firstObject]];
    theApp.a[@"AXWindows"]=@[];
    [theApp.a removeObjectsForKeys:@[@"AXFocusedWindow",@"AXMainWindow"]];
    where=[NSMutableArray array];
    go(silentOne,@{@"action":@"open",@"frame":@0,@"text":@"https://example.org/"});
    check(!addresses.count && where.count && [[NSSet setWithArray:where] isEqual:[NSSet setWithObject:@"Untitled"]],
          @"an address stays out of a window the browser did not list");
    c=visit(@"com.apple.Safari",@"Safari",@[]);
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"https://example.org/"});
    // Once the job is in a private window it stays there.
    openWindow(@"Private");
    where=[NSMutableArray array];
    go(c,@{@"action":@"screenshot"});
    go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"https://example.com/"});
    check(!addresses.count && where.count && [[NSSet setWithArray:where] isEqual:[NSSet setWithObject:@"Private"]],
          @"a private window of the job keeps the next address");
    // Whatever the list begins with, the next address goes where the job was last.
    NSArray *listed=theApp.a[@"AXWindows"];
    theApp.a[@"AXWindows"]=listed.reverseObjectEnumerator.allObjects;
    where=[NSMutableArray array];
    go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"https://example.net/"});
    check(where.count && [[NSSet setWithArray:where] isEqual:[NSSet setWithObject:@"Private"]],@"the next address stays in the window the job was in");

    // A private window is asked for: no ordinary one opens, also not on the way
    // to it, after the private one is gone or when none can be had.
    NSArray *(^titles)(void)=^{ return [theApp.a[@"AXWindows"] valueForKeyPath:@"a.AXTitle"]; };
    for (NSString *how in @[@"asked",@"worker",@"shortcut"]) {
        c=visit(@"com.apple.Safari",@"Safari",@[]);
        where=[NSMutableArray array];
        if ([how isEqual:@"asked"]) {
            @try { [c setValue:[NSMutableSet setWithObject:running.bundleURL.URLByResolvingSymlinksInPath] forKey:@"_privateIn"];
                [c setValue:[NSMutableArray array] forKey:@"_private"]; } @catch (NSException *e) { (void)e; }
            view=seen(go(c,@{@"action":@"open",@"frame":@0,@"text":@"Safari"}));
            check([view[@"private_window"] boolValue],@"the job sees that it is in a private window already");
        } else if ([how isEqual:@"worker"]) {
            go(c,@{@"action":@"open",@"frame":@0,@"text":@"Safari"});
            go(c,@{@"action":@"new_private_window",@"frame":[c valueForKey:@"_frame"]});
        } else {
            go(c,@{@"action":@"open",@"frame":@0,@"text":@"Safari"});
            go(c,@{@"action":@"window",@"frame":[c valueForKey:@"_frame"],@"number":@1});
            go(c,@{@"action":@"key",@"frame":[c valueForKey:@"_frame"],@"text":@"cmd+shift+n"});
            openWindow(@"Private");
            go(c,@{@"action":@"screenshot"});
        }
        for (NSString *page in @[@"https://example.org/a",@"https://example.org/b"])
            go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":page});
        check([[NSSet setWithArray:where] isEqual:[NSSet setWithObject:@"Private"]] && ![titles() containsObject:@"Untitled"],
              [NSString stringWithFormat:@"every address opens in the private window (%@)",how]);
        go(c,@{@"action":@"key",@"frame":[c valueForKey:@"_frame"],@"text":@"cmd+n"});
        check(![[record(c)[@"steps"] lastObject][@"key"] isEqual:@"cmd+n"],@"the shortcut for an ordinary window is not pressed");
        // The person closed it.
        openWindow(@"Diary");
        theApp.a[@"AXWindows"]=@[[theApp.a[@"AXWindows"] firstObject]];
        where=[NSMutableArray array];
        go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"https://example.org/c"});
        check([[NSSet setWithArray:where] isEqual:[NSSet setWithObject:@"Private"]] && ![titles() containsObject:@"Untitled"],
              @"a private window that is gone is replaced by a private one");
        // None can be had.
        openWindow(@"Diary");
        theApp.a[@"AXWindows"]=@[[theApp.a[@"AXWindows"] firstObject]];
        Node *menu=[[[theApp.a[@"AXMenuBar"] a][@"AXChildren"] firstObject] a][@"AXChildren"][0];
        menu.a[@"AXChildren"]=@[[menu.a[@"AXChildren"] firstObject]];
        where=[NSMutableArray array];
        view=seen(go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"https://example.org/d"}));
        check(!where.count && !view[@"image"] && [view[@"next"] containsString:@"private"] && ![titles() containsObject:@"Untitled"],
              @"without a private window the job goes nowhere else");
    }
    // The browser is closed. What it brings back at its start is the person's, whatever
    // it looks like, also when it begins with an empty field or an empty private window.
    for (NSString *start in @[@"Mail to the bank",@"Start page",@"Private"]) for (NSNumber *private in @[@NO,@YES]) {
        c=visit(safari[0],safari[1],@[]);
        closed=running;
        @try { if (private.boolValue) { [c setValue:[NSMutableSet setWithObject:running.bundleURL.URLByResolvingSymlinksInPath] forKey:@"_privateIn"];
            [c setValue:[NSMutableArray array] forKey:@"_private"]; } } @catch (NSException *e) { (void)e; }
        running=nil;
        theApp.a[@"AXWindows"]=@[];
        openWindow(start);
        CGWindowID theirs=((Node *)theApp.a[@"AXFocusedWindow"]).number;
        theApp.a[@"AXFocusedUIElement"]=node(@"AXTextArea",CGRectMake(300,120,400,19),@{@"AXTitle":@"Reply",@"AXValue":@""},nil);
        view=seen(go(c,@{@"action":@"open",@"frame":@0,@"text":@"Safari"}));
        check(![view[@"image"] boolValue] || ((Node *)theApp.a[@"AXFocusedWindow"]).number!=theirs,@"no picture of what a browser starts with");
        where=[NSMutableArray array];
        go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"https://example.org/"});
        check(where.count && [[NSSet setWithArray:where] isEqual:[NSSet setWithObject:private.boolValue ? @"Private" : @"Untitled"]] &&
              ((Node *)theApp.a[@"AXFocusedWindow"]).number!=theirs,[NSString stringWithFormat:@"a browser that starts with \"%@\"%@",start,private.boolValue ? @", private job" : @""]);
    }
    running=nil;

    // Which windows a private job hears of, by what browsers showed in the test guest on
    // macOS 15.7. Browser, its two commands, title, sign in the toolbar, page, whether offered.
    NSString *how=@"How to browse incognito", *odd=@"Private Browsing, InPrivate and Privates Surfen";
    NSString *plainField=@"smart search field", *privateField=@"smart search field in a private window";
    NSArray *firefox=@[@"org.mozilla.firefox",@"Firefox"], *edge=@[@"com.microsoft.edgemac",@"Microsoft Edge"], *brave=@[@"com.brave.Browser",@"Brave Browser"];
    NSArray *en=@[@"New Window",@"New Private Window"], *inc=@[@"New Window",@"New Incognito Window"], *inp=@[@"New Window",@"New InPrivate Window"];
    NSArray *de=@[@"Neues Fenster",@"Neues Inkognitofenster"], *sde=@[@"Neues Fenster",@"Neues privates Fenster"], *ja=@[@"新規ウインドウ",@"新規シークレット ウインドウ"];
    for (NSArray *one in @[
        @[chrome,inc,@"Recipes - Google Chrome (Incognito)",@"Incognito",@"Recipes",@1],
        @[chrome,inc,@"New Incognito Tab - Google Chrome (Incognito)",@"Incognito",@"",@1],
        @[chrome,inc,@"How to browse incognito - Google Chrome (Incognito)",@"Incognito",how,@1],
        @[chrome,inc,@"How to browse incognito - Google Chrome",@"You",how,@0],
        @[chrome,inc,@"How to browse incognito - Google Chrome",@"You",@"",@0],
        @[chrome,inc,@"Tips - incognito - Google Chrome \u2013 Work (new)",@"Work (new)",@"",@0],
        @[chrome,de,@"Recipes - Google Chrome (anonym)",@"Inkognito",@"Recipes",@1],
        @[chrome,de,@"Neuer Inkognitotab - Google Chrome (anonym)",@"Inkognito",@"",@1],
        @[chrome,de,@"Der Inkognitomodus - Google Chrome",@"Ich",@"",@0],
        @[chrome,de,@"Der Inkognitomodus - Google Chrome (Gast)",@"Gast",@"",@0],
        @[chrome,ja,@"Recipes - Google Chrome（シークレット モード）",@"シークレット",@"",@1],
        @[edge,inp,@"Recipes - Microsoft Edge (InPrivate)",@"InPrivate browsing",@"",@1],
        @[edge,inp,[odd stringByAppendingString:@" - Microsoft Edge"],@"Profile",@"",@0],
        @[brave,en,@"Recipes - Brave (Private)",@"You're Private",@"",@1],
        @[brave,en,[odd stringByAppendingString:@" - Brave"],@"Brave Wallet",@"",@0],
        @[firefox,en,@"Recipes \u2014 Private Browsing",@"",@"Recipes",@1],
        // Without a page to compare it with, its title proves nothing.
        @[firefox,en,@"Mozilla Firefox \u2014 Private Browsing",@"",@"",@0],
        @[firefox,en,@"Tips \u2014 Private Browsing",@"",@"",@0],
        @[firefox,en,odd,@"",odd,@0],
        @[firefox,en,odd,@"",@"",@0],
        @[firefox,en,@"Tips \u2014 Private Browsing",@"",@"Tips \u2014 Private Browsing",@0],
        @[safari,en,@"Recipes, Private Browsing",privateField,@"Recipes",@1],
        @[safari,en,@"Start Page, Private Browsing",privateField,@"",@1],
        @[safari,en,odd,plainField,odd,@0],
        @[safari,en,@"Recipes, Private Browsing",plainField,@"",@0],
        @[safari,sde,@"Recipes, \u201ePrivates Surfen\u201c",@"intelligentes Suchfeld in einem privaten Fenster",@"Recipes",@1],
        // A browser nobody looked at: its own words stand beside the page's name.
        @[@[@"com.vivaldi.Vivaldi",@"Vivaldi"],en,@"Recipes | Private",@"",@"Recipes",@1],
        @[@[@"com.vivaldi.Vivaldi",@"Vivaldi"],en,@"A private garden",@"",@"A private garden",@0]]) {
        c=visit(one[0][0],one[0][1],@[]);
        Node *menu=[[[theApp.a[@"AXMenuBar"] a][@"AXChildren"] firstObject] a][@"AXChildren"][0];
        BOOL letter=[one[0] isEqual:firefox];
        menu.a[@"AXChildren"]=@[node(@"AXMenuItem",W,@{@"AXTitle":one[1][0],@"AXMenuItemCmdChar":@"N",@"AXMenuItemCmdModifiers":@0},nil),
            node(@"AXMenuItem",W,@{@"AXTitle":one[1][1],@"AXMenuItemCmdChar":letter ? @"P" : @"N",@"AXMenuItemCmdModifiers":@1},nil)];
        [c setValue:[NSMutableSet setWithObject:running.bundleURL.URLByResolvingSymlinksInPath] forKey:@"_privateIn"];
        [c setValue:[NSMutableArray array] forKey:@"_private"];
        Node *win=node(@"AXWindow",W,@{@"AXTitle":one[2]},showing(one[3],[one[0] isEqual:safari],one[4]));
        SEL name=NSSelectorFromString(@"offers:of:");
        BOOL offered=((BOOL (*)(id,SEL,id,id))[c methodForSelector:name])(c,name,win,running);
        check(offered==[one[5] boolValue],[NSString stringWithFormat:@"%@ \"%@\" is %@",one[0][1],one[2],offered ? @"offered to a private job" : @"kept from a private job"]);
    }
    // The one the job has just opened there is its own all the same.
    c=visit(firefox[0],firefox[1],@[]);
    Node *commands=[[[theApp.a[@"AXMenuBar"] a][@"AXChildren"] firstObject] a][@"AXChildren"][0];
    commands.a[@"AXChildren"]=@[[commands.a[@"AXChildren"] firstObject],node(@"AXMenuItem",W,@{@"AXTitle":@"New Private Window",@"AXMenuItemCmdChar":@"P",
        @"AXMenuItemCmdModifiers":@1,@"opens":@"Mozilla Firefox \u2014 Private Browsing"},nil)];
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"Firefox"});
    view=seen(go(c,@{@"action":@"new_private_window",@"frame":[c valueForKey:@"_frame"]}));
    check([view[@"private_window"] boolValue] && [view[@"image"] boolValue],@"a private window the job opened in Firefox is its own");
    running=nil;

    // A private job hears of no ordinary window, neither at the start nor later. One the
    // person named, which it was in before, stays.
    for (NSNumber *named in @[@NO,@YES]) {
        c=visit(safari[0],safari[1],@[]);
        openWindow(@"Bank statement");
        view=seen(go(c,@{@"action":@"open",@"frame":@0,@"text":@"Safari"}));
        if (named.boolValue) {
            NSUInteger at=[[view[@"already_open"] valueForKeyPath:@"@unionOfArrays.self"] indexOfObject:@"Diary"]/2+1;
            go(c,@{@"action":@"window",@"frame":[c valueForKey:@"_frame"],@"number":@(at)});
        }
        view=seen(go(c,@{@"action":@"new_private_window",@"frame":[c valueForKey:@"_frame"]}));
        NSArray *offered=[[view[@"other_windows"] valueForKeyPath:@"@unionOfArrays.self"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"self isKindOfClass: %@",NSString.class]];
        check([view[@"private_window"] boolValue] && [offered isEqual:named.boolValue ? @[@"Diary"] : @[]],
              [NSString stringWithFormat:@"a private job is offered %@",named.boolValue ? @"the one ordinary window the person named" : @"no ordinary window"]);
        go(c,@{@"action":@"window",@"frame":[c valueForKey:@"_frame"],@"number":@1});
        check([((Node *)theApp.a[@"AXFocusedWindow"]).a[@"AXTitle"] isEqual:named.boolValue ? @"Diary" : @"Private"],@"what a private job can bring forward");
        // In front of an ordinary window it hears of none either.
        openWindow(@"Letter");
        @try { [c setValue:@0 forKey:@"_acted"]; } @catch (NSException *e) { (void)e; }
        view=seen(go(c,@{@"action":@"screenshot"}));
        check(!view[@"image"] && ![[view[@"already_open"] description] containsString:@"Bank"] && ![[view[@"already_open"] description] containsString:@"Letter"],@"the titles of ordinary windows stay unread");
    }
    running=nil;

    // The command for a private window opens one that does not show itself to be private.
    c=visit(safari[0],safari[1],@[]);
    [[[[[theApp.a[@"AXMenuBar"] a][@"AXChildren"] firstObject] a][@"AXChildren"][0] a][@"AXChildren"][1] a][@"opens"]=@"Start page";
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"Safari"});
    where=[NSMutableArray array];
    view=seen(go(c,@{@"action":@"new_private_window",@"frame":[c valueForKey:@"_frame"]}));
    go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"https://example.org/"});
    check(!where.count && !view[@"image"],@"a private job goes on only in a window that shows itself to be private");
    running=nil;

    // A question of the page or the browser keeps the keyboard: it gets no address and no Return.
    for (NSString *holder in @[@"AXDialog",@"AXWebArea"]) {
        c=visit(@"com.apple.Safari",@"Safari",@[@"Safari"]);
        go(c,@{@"action":@"open",@"frame":@0,@"text":@"Safari"});
        Node *question=node(@"AXTextField",CGRectMake(300,120,400,19),@{@"AXTitle":@"Your name"},nil);
        question.a[@"AXParent"]=node(holder,W,nil,@[question]);
        theApp.a[@"AXFocusedUIElement"]=question;
        landed=[NSMutableArray array];
        codes=[NSMutableArray array];
        deaf=YES;
        view=seen(go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"https://example.org/"}));
        deaf=NO;
        check(!landed.count && ![codes containsObject:@36],@"a question in the way is never answered with an address");
    }
    codes=nil;
    running=nil;

    // A shortcut presses the key it names, a new tab above all.
    c=make(chrome[0],chrome[1],nil);
    codes=[NSMutableArray array];
    for (NSString *letter in @[@"t",@"y",@"l",@"w",@"n"]) {
        go(c,@{@"action":@"screenshot"});
        go(c,@{@"action":@"key",@"frame":[c valueForKey:@"_frame"],@"text":[@"cmd+" stringByAppendingString:letter]});
    }
    check([codes isEqual:@[@(kVK_ANSI_T),@(kVK_ANSI_Y),@(kVK_ANSI_L),@(kVK_ANSI_W),@(kVK_ANSI_N)]],@"each shortcut presses its own key");
    codes=nil;

    // Text waits for the field after a Tab. A menu takes letters.
    Node *phone=node(@"AXTextField",CGRectMake(300,120,400,19),@{@"AXTitle":@"Phone",@"AXValue":@""},nil);
    for (NSArray *next in @[@[@"AXTextField",@"City",@"Ottawa",@[@"Ottawa"]],@[@"AXPopUpButton",@"Country",@"Peru",@[@"P",@"e",@"r",@"u"]]]) {
        c=make(chrome[0],chrome[1],phone);
        theApp.a[@"next"]=node(next[0],CGRectMake(300,160,400,19),@{@"AXTitle":next[1]},nil);
        go(c,@{@"action":@"screenshot"});
        landed=[NSMutableArray array];
        go(c,@{@"action":@"type",@"frame":@1,@"text":[@"555-0142\t" stringByAppendingString:next[2]]});
        NSMutableArray *want=[@[@[@"Phone",@"555-0142"]] mutableCopy];
        for (NSString *part in next[3]) [want addObject:@[next[1],part]];
        check([landed isEqual:want],[next[1] stringByAppendingString:@" gets its own value and Phone keeps its own"]);
        NSArray *steps=record(c)[@"steps"];
        check([[steps valueForKey:@"on"] isEqual:@[@"Phone",next[1]]] && [[steps valueForKey:@"text"] isEqual:@[@"555-0142",next[2]]],
              @"the record names each field and what was typed there");
        afterTab=nil;
    }
    // A box is changed with the key and the record says how it stands.
    for (NSArray *box in @[@[@0,@" ",@"ticked"],@[@1,@" ",@"unticked"],@[@0,@"yes",@""],@[@0,@" ",@"held"]]) {
        c=make(chrome[0],chrome[1],phone);
        Node *samples=node(@"AXCheckBox",CGRectMake(300,160,19,19),@{@"AXTitle":@"Samples",@"AXValue":box[0]},nil);
        BOOL holds=[box[2] isEqual:@"held"];
        if (holds) samples.a[@"held"]=@YES;
        theApp.a[@"next"]=samples;
        go(c,@{@"action":@"screenshot"});
        landed=[NSMutableArray array];
        NSArray *view=go(c,@{@"action":@"type",@"frame":@1,@"text":[@"555-0142\t" stringByAppendingString:box[1]]});
        NSDictionary *last=[record(c)[@"steps"] lastObject];
        check([landed isEqual:@[@[@"Phone",@"555-0142"]]] &&
              ([box[1] isEqual:@"yes"] ? [last[@"did"] isEqual:@"typed"] && [view.firstObject[@"text"] containsString:@"is a checkbox"] :
               holds ? [last[@"did"] containsString:@"not seen"] && [view.firstObject[@"text"] containsString:@"did not show a change"] :
               [last[@"did"] isEqual:box[2]] && [last[@"on"] isEqual:@"Samples"] && [samples.a[@"AXValue"] intValue]==![box[0] intValue]),
              [NSString stringWithFormat:@"a checkbox: %@",box]);
        afterTab=nil;
    }
    // A page can keep the focus where it is, for example to check the value.
    c=make(chrome[0],chrome[1],phone);
    go(c,@{@"action":@"screenshot"});
    landed=[NSMutableArray array];
    NSArray *stayed=go(c,@{@"action":@"type",@"frame":@1,@"text":@"555-0142\tOttawa"});
    check([landed isEqual:@[@[@"Phone",@"555-0142"]]] && [stayed.firstObject[@"text"] containsString:@"did not leave"],
          @"the next value is not typed into a field that kept the focus");

    // Allowed for a time or always no card stands, for no app and also when the
    // permission ends while the job runs. The next job asks again.
    [RVAllow load:nil save:saves];
    for (int way=1;way<=3;way++) {
        [RVAllow askEachJob];
        cards=begun=0;
        if (way>1) [RVAllow pressed:way];
        c=visit(edit,@"TextEdit",@[@"TextEdit"]);
        [c setValue:nil forKey:@"_apps"];
        answer=way==1 ? 1 : -1;
        go(c,@{@"action":@"begin",@"apps":@[@"TextEdit"]});
        [RVAllow askEachJob];
        go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"Calculator"});
        check(cards==(way==1 ? 2 : 0) && begun==(way>1) && [[c valueForKey:@"_apps"] count]==2,
              way==1 ? @"once: a card for the job and one for another app" : @"no card, also not for another app");
        go([RVComputer new],@{@"action":@"begin",@"apps":@[@"TextEdit"]});
        check(cards==(way==1 ? 3 : 1),@"the next job asks again");
    }
    // The card of a job and the one for a further app: the Mac's names its pointer and
    // Esc, the phone's says instead what someone holding the phone can do.
    macFoot=[NSMutableArray array];
    phoneFoot=[NSMutableArray array];
    c=visit(edit,@"TextEdit",@[@"TextEdit"]);
    [c setValue:nil forKey:@"_apps"];
    answer=1;
    go(c,@{@"action":@"begin",@"apps":@[@"TextEdit"]});
    go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"Calculator"});
    NSString *first=@"I can read, type and save, including requested window pictures in Pictures/RichVision. For a time or always also covers other apps and sending email you told me to send. I’ll always ask before other messages, paying or irreversible changes. You handle sign-in. ";
    NSString *further=@"I can read, type and save, including requested window pictures in Pictures/RichVision. I’ll ask before sending, paying or irreversible changes. You handle sign-in. ";
    NSString *keys=@"Move the pointer or press Esc to interrupt. Press Esc twice within one second to stop everything.", *here=@"You can stop me from here.";
    check([macFoot isEqual:@[[first stringByAppendingString:keys],[further stringByAppendingString:keys]]],@"the Mac's own two cards name the pointer and Esc");
    check([phoneFoot isEqual:@[[first stringByAppendingString:here],[further stringByAppendingString:here]]],@"the phone's two cards say what works on the phone");
    // The same panel asks before sending, too: there the phone has the Mac's words.
    told.shared=@"second";
    told.content.foot=@"Cancel skips this action.";
    check([[told told:@"" preview:nil buttons:@[@"Send"] ways:NO][@"foot"] isEqual:@"Cancel skips this action."],@"another card says on the phone what it says on the Mac");
    told=nil;
    // A job without a card keeps to a private window all the same.
    [RVAllow pressed:3];
    c=visit(safari[0],safari[1],@[]);
    [c setValue:nil forKey:@"_apps"];
    view=seen(go(c,@{@"action":@"begin",@"apps":@[@"Safari"],@"private_window_in":@[@"Safari"]}));
    check([[c valueForKey:@"_privateIn"] count]==1,@"private also without a card");
    [RVAllow askEachJob];
    // The card itself can give it for this job already.
    cards=0;
    c=visit(edit,@"TextEdit",@[@"TextEdit"]);
    [c setValue:nil forKey:@"_apps"];
    answer=2;
    go(c,@{@"action":@"begin",@"apps":@[@"TextEdit"]});
    go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"Calculator"});
    check(cards==1,@"a time chosen on the card covers this job's other apps");
    running=nil;

    // Without a card only to exactly whom the person asked for. Each line: allowed for
    // longer, kind, whom Rich says, whom the person asked for, To, Cc, whether a card comes.
    NSString *dana=@"dana@testco.example", *kim=@"kim@testco.example";
    NSString *all3=@"dana@testco.example, kim@testco.example, omar@testco.example";
    for (NSArray *one in @[
        @[@YES,@"mail",dana,@[dana],dana,@"",@0],
        @[@YES,@"mail",dana,@[@"Dana Reed <dana@testco.example>"],dana,@"",@0],
        @[@YES,@"mail",@"Dana Reed, dana@testco.example",@[@"Dana Reed <dana@testco.example>"],@"Dana Reed <dana@testco.example>",@"",@0],
        @[@YES,@"mail",@"Dana Reed",@[@"dana"],@"Dana Reed",@"",@0],
        @[@YES,@"send",@"Dana Reed",@[@"Dana Reed"],@"Dana Reed",@"",@0],
        @[@YES,@"mail",dana,@[dana],@"Dana Reed <dana@testco.example>",@"",@0],
        @[@YES,@"mail",all3,@[dana,kim,@"Omar Haddad <omar@testco.example>"],all3,@"",@0],
        @[@YES,@"mail",all3,@{@"to":@[dana],@"cc":@[@"omar@testco.example",kim]},dana,@"Kim@testco.example; omar@testco.example",@0],
        // They gave an address. It has to be there to read.
        @[@YES,@"mail",@"Dana Reed",@[@"Dana Reed <dana@testco.example>"],@"Dana Reed",@"",@1],
        @[@YES,@"mail",@"Dana Reed",@[dana],@"Dana Reed",@"",@1],
        // They gave a name. An address alone could be another Dana's.
        @[@YES,@"mail",dana,@[@"Dana"],dana,@"",@1],
        @[@YES,@"mail",@"Dana",@[@"Dana Reed"],@"Dana",@"",@1],
        // Each belongs to one they named and none is left over.
        @[@YES,@"mail",@"Alex Smith, Kim Lee",@[@"Alex",@"Alex Smith"],@"Alex Smith",@"Kim Lee",@1],
        @[@YES,@"mail",@"Dana Reed, Dana Smith",@[@"Dana",@"Dana Reed"],@"Dana Reed, Dana Smith",@"",@1],
        @[@YES,@"mail",@"Dana Reed, Dana Smith",@[@"Dana",@"Kim"],@"Dana Reed, Dana Smith",@"",@1],
        @[@YES,@"mail",@"Dana Reed, Kim Osei",@[@"Kim",@"Dana"],@"Dana Reed, Kim Osei",@"",@0],
        // Not asked for, or allowed once only.
        @[@YES,@"mail",dana,@[],dana,@"",@1],
        @[@NO,@"mail",dana,@[dana],dana,@"",@1],
        // The text of the draft names Dana. It goes to Kim.
        @[@YES,@"mail",dana,@[dana],kim,@"",@1],
        @[@YES,@"mail",kim,@[dana],kim,@"",@1],
        // Someone else in copy, one too many, another Dana, another address.
        @[@YES,@"mail",dana,@[dana],dana,kim,@1],
        @[@YES,@"mail",all3,@[dana,kim],all3,@"",@1],
        @[@YES,@"mail",@"Dana Smith",@[@"Dana Reed"],@"Dana Smith",@"",@1],
        @[@YES,@"mail",@"dana@other.example",@[dana],@"dana@other.example",@"",@1],
        @[@YES,@"mail",@"Dana Smith",@[@"Dana Reed <dana@testco.example>"],@"Dana Smith",@"",@1],
        // One of the two they asked for is missing.
        @[@YES,@"mail",dana,@[dana,kim],dana,@"",@1],
        @[@YES,@"mail",@"dana@a.example, dana@b.example",@[dana],@"dana@a.example, dana@b.example",@"",@1],
        // Nobody can say to whom.
        @[@YES,@"mail",dana,@[dana],@"",@"",@1],
        @[@YES,@"mail",dana,@[dana],@"\ufffc",@"",@1],
        // For good or for money it always asks.
        @[@YES,@"pay",dana,@[dana],dana,@"",@1],@[@YES,@"buy",dana,@[dana],dana,@"",@1],
        @[@YES,@"delete",dana,@[dana],dana,@"",@1],@[@YES,@"other",dana,@[dana],dana,@"",@1]]) {
        c=draft(one[4],one[5]);
        [c setValue:one[0] forKey:@"_free"];
        cards=clicks=0;
        answer=-1;
        go(c,@{@"action":@"screenshot"});
        go(c,sending(one[1],one[2],one[3]));
        check(cards==[one[6] intValue] && clicks==!cards,[[one componentsJoinedByString:@" | "] stringByAppendingFormat:@" (%d cards)",cards]);
        NSDictionary *last=[record(c)[@"steps"] lastObject];
        if (!cards) check([last[@"effect"][@"target"] isEqual:one[2]] && [last[@"asked"][@"words"] isEqual:@"send it"] && [last[@"did"] hasPrefix:@"sent"] && !last[@"uncertain"],
            @"the record says to whom and on which words");
    }

    // Each in the field they were meant for. Asked, To, Cc, what a third field is called and
    // holds, whether a card comes.
    NSString *both=[NSString stringWithFormat:@"%@, %@",dana,kim];
    for (NSArray *one in @[
        @[@{@"to":@[dana],@"bcc":@[kim]},dana,@"",@"Bcc",kim,@0],
        @[@{@"to":@[dana],@"bcc":@[kim]},dana,kim,@"Bcc",@"",@1],
        @[@{@"to":@[dana],@"bcc":@[kim]},both,@"",@"Bcc",@"",@1],
        @[@{@"to":@[dana],@"bcc":@[kim]},dana,kim,@"Bcc",kim,@1],
        @[@{@"to":@[dana],@"bcc":@[kim]},kim,@"",@"Bcc",dana,@1],
        @[@{@"to":@[dana]},dana,@"",@"Bcc",kim,@1],
        @[@{@"to":@[dana],@"cc":@[kim]},dana,kim,@"Bcc",@"",@0],
        @[@{@"to":@[dana],@"cc":@[kim]},dana,@"",@"Bcc",kim,@1],
        @[@{@"to":@[dana,kim]},dana,kim,@"Bcc",@"",@1],
        @[@{@"to":@[],@"bcc":@[dana,kim]},@"",@"",@"Bcc recipients",both,@0],
        // Nobody can tell what the field is.
        @[@{@"to":@[dana],@"bcc":@[kim]},dana,@"",@"Cc/Bcc",kim,@1],
        @[@{@"to":@[dana],@"bcc":@[kim]},dana,@"",@"",kim,@1],
        @[@{@"to":@[dana]},dana,@"",@"Others",kim,@1]]) {
        c=draft(one[1],one[2]);
        [c setValue:@YES forKey:@"_free"];
        Node *form=((Node *)theApp.a[@"AXFocusedWindow"]).a[@"AXChildren"][0];
        Node *third=node(@"AXTextField",CGRectMake(80,370,400,19),@{@"AXTitle":one[3],@"AXValue":one[4]},nil);
        form.a[@"AXChildren"]=[form.a[@"AXChildren"] arrayByAddingObject:third];
        // The job typed all of it.
        written=[written arrayByAddingObject:third];
        wrote(c);
        cards=clicks=0;
        answer=-1;
        go(c,@{@"action":@"screenshot"});
        go(c,sending(@"mail",both,one[0]));
        check(cards==[one[5] intValue] && clicks==!cards,[NSString stringWithFormat:@"asked %@, To \"%@\", Cc \"%@\", %@ \"%@\" (%d cards)",
            [[one[0] description] stringByReplacingOccurrencesOfString:@"\n" withString:@""],one[1],one[2],one[3],one[4],cards]);
    }

    // Two messages open side by side: only the one whose Send is pressed counts. A Bcc that
    // stands with neither could be anyone's. Asked, whether the Bcc has a To beside it, cards.
    for (NSArray *one in @[@[@{@"to":@[dana],@"bcc":@[kim]},@YES,@1],@[@{@"to":@[dana]},@YES,@0],@[@{@"to":@[dana],@"bcc":@[kim]},@NO,@1],@[@{@"to":@[dana]},@NO,@1]]) {
        c=draft(dana,@"");
        [c setValue:@YES forKey:@"_free"];
        Node *win=theApp.a[@"AXFocusedWindow"];
        Node *copy=node(@"AXTextField",CGRectMake(700,110,400,19),@{@"AXTitle":@"Bcc",@"AXValue":kim},nil);
        Node *second=node(@"AXGroup",CGRectMake(690,70,480,500),nil,[one[1] boolValue] ?
            @[node(@"AXTextField",CGRectMake(700,80,400,19),@{@"AXTitle":@"To:",@"AXValue":@"omar@testco.example"},nil),copy] : @[copy]);
        copy.a[@"AXParent"]=second;
        second.a[@"AXParent"]=win;
        win.a[@"AXChildren"]=[win.a[@"AXChildren"] arrayByAddingObject:second];
        cards=clicks=0;
        answer=-1;
        go(c,@{@"action":@"screenshot"});
        go(c,sending(@"mail",both,one[0]));
        check(cards==[one[2] intValue] && clicks==!cards,[NSString stringWithFormat:@"a Bcc outside the message, %@ To beside it, asked for %@ (%d cards)",
            [one[1] boolValue] ? @"with a" : @"no",[[one[0] description] stringByReplacingOccurrencesOfString:@"\n" withString:@""],cards]);
    }

    // Apple Mail shows each address as a block below the field, with a mark in its text
    // (read in the test guest on macOS 15.7).
    for (NSArray *blocks in @[@[dana],@[dana,kim]]) {
        c=draft(@"",@"");
        [c setValue:@YES forKey:@"_free"];
        for (Node *n in ((Node *)((Node *)theApp.a[@"AXFocusedWindow"]).a[@"AXChildren"][0]).a[@"AXChildren"])
            if ([n.a[@"AXTitle"] isEqual:@"To:"]) {
                n.a[@"AXValue"]=[@"" stringByPaddingToLength:blocks.count withString:@"\ufffc" startingAtIndex:0];
                NSMutableArray *below=[NSMutableArray array];
                for (NSString *block in blocks) [below addObject:node(@"AXTextField",CGRectMake(82,80,150,19),@{@"AXValue":block},nil)];
                n.a[@"AXChildren"]=below;
            }
        cards=clicks=0;
        answer=-1;
        go(c,@{@"action":@"screenshot"});
        go(c,sending(@"mail",dana,@[dana]));
        check(cards==(blocks.count>1) && clicks==!cards,@"the addresses Mail shows as blocks");
    }

    // On a busy Mac the look is cut short. That is no change of the window.
    c=draft(dana,@"");
    [c setValue:@YES forKey:@"_free"];
    cards=clicks=0;
    busy=6000;
    go(c,@{@"action":@"screenshot"});
    check(![[c valueForKey:@"_allControls"] boolValue],@"the look was cut short");
    go(c,sending(@"mail",dana,@[dana]));
    busy=0;
    check(!cards && clicks==1,@"a look cut short does not keep a message back");

    // One message without a card allows nothing for the next, not even to Dana again.
    c=draft(dana,@"");
    [c setValue:@YES forKey:@"_free"];
    cards=clicks=0;
    answer=-1;
    NSArray *three=@[@{@"target":dana,@"details":@"The plan"},@{@"target":kim,@"details":@"The plan"}];
    go(c,@{@"action":@"screenshot"});
    NSMutableDictionary *list=[sending(@"mail",dana,@[dana]) mutableCopy];
    list[@"effects"]=three;
    go(c,list);
    check(!cards && clicks==1,@"the first of a list, named in their words");
    to(theApp.a[@"AXFocusedWindow"],kim,@"");
    wrote(c);
    list[@"effects"]=@[three[1]];
    list[@"frame"]=[c valueForKey:@"_frame"];
    go(c,list);
    check(cards==1 && clicks==1,@"the second one nobody asked for has its own card");
    c=draft(dana,@"");
    [c setValue:@YES forKey:@"_free"];
    cards=clicks=0;
    for (int i=0;i<2;i++) {
        to(theApp.a[@"AXFocusedWindow"],dana,@"");
        wrote(c);
        go(c,@{@"action":@"screenshot"});
        list=[sending(@"mail",dana,@[dana]) mutableCopy];
        list[@"frame"]=[c valueForKey:@"_frame"];
        go(c,list);
    }
    check(cards==1 && clicks==1,@"an entry is good for one message, a second one to Dana asks");
    // Two entries, two messages, each to its own.
    c=draft(dana,@"");
    [c setValue:@YES forKey:@"_free"];
    cards=clicks=0;
    for (NSString *whom in @[dana,kim,kim]) {
        to(theApp.a[@"AXFocusedWindow"],whom,@"");
        wrote(c);
        go(c,@{@"action":@"screenshot"});
        list=[sending(@"mail",whom,@[]) mutableCopy];
        list[@"asked"]=@[@{@"id":@1,@"to":@[dana],@"what":@"a",@"words":@"b"},@{@"id":@2,@"to":@[kim],@"what":@"a",@"words":@"b"}];
        list[@"frame"]=[c valueForKey:@"_frame"];
        go(c,list);
    }
    check(cards==1 && clicks==2,@"each entry once");

    // Only a message the job wrote itself from an empty one. What stood there before, a
    // text it only added to, an attachment or a picture has a card.
    for (NSArray *one in @[@[@"",@"",@0],@[@"The payroll",@"",@1],@[@"",@"and more",@1],@[@"",@"plan.pdf",@1],@[@"",@"internal-notes.md",@1],@[@"",@"Notes 14 KB",@1],@[@"",@"picture",@1]]) {
        c=draft(dana,@"");
        [c setValue:@YES forKey:@"_free"];
        @try { [c setValue:nil forKey:@"_wrote"]; } @catch (NSException *e) { (void)e; }
        Node *box=written[0], *form=((Node *)theApp.a[@"AXFocusedWindow"]).a[@"AXChildren"][0];
        box.a[@"holds"]=@YES;
        box.a[@"AXValue"]=one[0];
        theApp.a[@"AXFocusedUIElement"]=box;
        cards=clicks=0;
        answer=-1;
        go(c,@{@"action":@"screenshot"});
        go(c,@{@"action":@"type",@"frame":[c valueForKey:@"_frame"],@"text":@"The boxes don't arrive before Friday."});
        // A mail program writes its own quotes.
        box.a[@"AXValue"]=[box.a[@"AXValue"] stringByReplacingOccurrencesOfString:@"'" withString:@"\u2019"];
        if ([one[1] isEqual:@"and more"]) box.a[@"AXValue"]=[box.a[@"AXValue"] stringByAppendingString:one[1]];
        if ([one[1] containsString:@"plan"] || [one[1] containsString:@"otes"]) form.a[@"AXChildren"]=[form.a[@"AXChildren"] arrayByAddingObject:node(@"AXButton",CGRectMake(20,400,100,19),@{@"AXTitle":one[1]},nil)];
        if ([one[1] isEqual:@"picture"]) box.a[@"AXChildren"]=@[node(@"AXImage",CGRectMake(20,200,100,100),nil,nil)];
        go(c,@{@"action":@"screenshot"});
        list=[sending(@"mail",dana,@[dana]) mutableCopy];
        list[@"frame"]=[c valueForKey:@"_frame"];
        go(c,list);
        check(cards==[one[2] intValue] && clicks==!cards,[NSString stringWithFormat:@"what the job did not write: \"%@\" \"%@\" (%d cards)",one[0],one[1],cards]);
    }
    // A message of the person ends the list while the press waits for their hand.
    c=draft(dana,@"");
    [c setValue:@YES forKey:@"_free"];
    go(c,@{@"action":@"screenshot"});
    cards=clicks=0;
    handIn=0;
    change=^{ ended=YES; };
    NSArray *late1=go(c,sending(@"mail",dana,@[dana]));
    check(!cards && !clicks && [late1.firstObject[@"text"] length] && ![record(c)[@"steps"] count],@"a message of the person before the press keeps it back");
    change=nil;
    list=[sending(@"mail",dana,@[dana]) mutableCopy];
    list[@"frame"]=[c valueForKey:@"_frame"];
    go(c,list);
    check(cards==1 && !clicks,@"after that the card comes");
    // The person takes the Mac back before the press: nothing says that it was pressed.
    c=draft(dana,@"");
    [c setValue:@YES forKey:@"_free"];
    go(c,@{@"action":@"screenshot"});
    clicks=0;
    away=YES;
    waited=0;
    go(c,sending(@"mail",dana,@[dana]));
    away=NO;
    check(!clicks && ![record(c)[@"steps"] count],@"a press that never went out is not on the record");
    // The page takes the message and stands ready with the next one.
    c=draft(dana,@"");
    [c setValue:@YES forKey:@"_free"];
    go(c,@{@"action":@"screenshot"});
    after=@"The next one";
    go(c,sending(@"mail",dana,@[dana]));
    after=nil;
    check([[record(c)[@"steps"] lastObject][@"did"] hasPrefix:@"sent"],@"a message that made room for the next one was sent");
    // Sent is said only when it was seen.
    c=draft(dana,@"");
    [c setValue:@YES forKey:@"_free"];
    go(c,@{@"action":@"screenshot"});
    cards=clicks=0;
    refuses=YES;
    late1=go(c,sending(@"mail",dana,@[dana]));
    NSDictionary *unclear=[record(c)[@"steps"] lastObject];
    check(clicks==1 && [unclear[@"uncertain"] boolValue] && ![unclear[@"did"] hasPrefix:@"sent"] && [late1.firstObject[@"text"] containsString:@"not seen to go out"],
          @"a message that stays open is not called sent");
    refuses=NO;
    // The fields are empty, then a window says why it did not go.
    c=draft(dana,@"");
    [c setValue:@YES forKey:@"_free"];
    go(c,@{@"action":@"screenshot"});
    failing=YES;
    go(c,sending(@"mail",dana,@[dana]));
    failing=NO;
    check([[record(c)[@"steps"] lastObject][@"uncertain"] boolValue],@"a window that says it did not go is heard");
    settle=2;
    for (closes=1;closes<=2;closes++) {
        c=draft(dana,@"");
        [c setValue:@YES forKey:@"_free"];
        go(c,@{@"action":@"screenshot"});
        refuses=YES;
        go(c,sending(@"mail",dana,@[dana]));
        refuses=NO;
        check([[record(c)[@"steps"] lastObject][@"uncertain"] boolValue]==(closes==2),closes==2 ? @"a message whose window comes back was not sent" : @"a message whose window is gone was sent");
    }
    closes=0;
    returning=nil;
    under=nil;
    written=nil;
    // In a chat nobody can read who is in it: a group can carry one person's name. Every
    // message has its card, in a chat app and on a web page with a To and no subject.
    for (NSArray *one in @[@[@"com.apple.MobileSMS",@"Messages"],@[@"com.tinyspeck.slackmacgap",@"Slack"],chrome]) {
        c=make(one[0],one[1],nil);
        Node *win=theApp.a[@"AXFocusedWindow"];
        to(win,@"Dana Reed",@"");
        win.a[@"AXTitle"]=@"Dana Reed";
        Node *form=win.a[@"AXChildren"][0];
        form.a[@"AXChildren"]=[form.a[@"AXChildren"] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(Node *n, NSDictionary *b) {
            (void)b; return ![n.a[@"AXTitle"] isEqual:@"Subject"]; }]];
        wrote(c);
        [c setValue:@YES forKey:@"_free"];
        cards=clicks=0;
        answer=-1;
        go(c,@{@"action":@"screenshot"});
        go(c,sending(@"send",@"Dana Reed",@[@"Dana Reed"]));
        check(cards==1 && !clicks,[@"a chat always asks: " stringByAppendingString:one[1]]);
    }
    under=nil;
    written=nil;

    // A hand on the mouse between the look and the act: nothing is done on the old
    // view, nothing is uncertain and the job hears that it goes on by itself.
    c=make(chrome[0],chrome[1],phone);
    go(c,@{@"action":@"screenshot"});
    landed=[NSMutableArray array];
    clicks=0;
    handIn=0;
    NSArray *held1=go(c,@{@"action":@"left_click",@"frame":@1,@"coordinate":@[@20,@20]});
    check(!clicks && [held1.firstObject[@"text"] hasPrefix:@"Nothing was clicked."] && [seen(held1)[@"image"] boolValue] && ![record(c)[@"steps"] count],
          @"a click that never went out is not uncertain and a fresh view follows");
    hands++;
    held1=go(c,@{@"action":@"type",@"frame":[c valueForKey:@"_frame"],@"text":@"555"});
    check(!landed.count && [held1.firstObject[@"text"] hasPrefix:@"Nothing was done."],@"what was planned before the hand came is not done after it");
    handIn=1;
    held1=go(c,@{@"action":@"type",@"frame":[c valueForKey:@"_frame"],@"text":@"The boxes arrived on Tuesday."});
    check([landed isEqual:@[@[@"Phone",@"The boxes arrive"]]] && [held1.firstObject[@"text"] hasPrefix:@"Typed up to “The boxes arrive”."],
          @"typing stops at the hand and says where");

    // What was approved is sent once after the hand, unless something changed.
    for (NSNumber *moved in @[@NO,@YES]) {
        c=draft(dana,@"");
        [c setValue:@YES forKey:@"_free"];
        go(c,@{@"action":@"screenshot"});
        cards=clicks=0;
        handIn=0;
        change=!moved.boolValue ? nil : ^{ theApp.a[@"AXFocusedWindow"]=theApp.a[@"AXMainWindow"]=node(@"AXWindow",W,@{@"AXTitle":@"Another"},@[]); };
        held1=go(c,sending(@"mail",dana,@[dana]));
        check(clicks==!moved.boolValue && !cards,moved.boolValue ? @"never into a window that came meanwhile" : @"an approved press is done after the hand, once");
    }
    change=nil;
    under=nil;
    // Nothing is opened or raised while the hand is there.
    c=visit(edit,@"TextEdit",@[@"TextEdit"]);
    waits=0;
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"TextEdit"});
    check(waits>=4,@"opening, the new window and raising it each wait for the hand");
    running=nil;

    if (!failed) puts("computer: no needless card, no message to anyone the person did not name, card first, the person's windows, one-line fields, menus, message boxes, browsers");
    return failed ? 1 : 0;
}}
