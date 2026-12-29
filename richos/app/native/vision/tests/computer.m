// The real Computer.m on an accessibility tree in memory. No window, app,
// picture or input: the system calls below are stand-ins. Field values and
// sizes are the ones Safari and Chrome gave in the test guest on macOS 15.7.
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
static int switched, reads, looks, silent;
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
    // An app that was out of sight for long lets the first questions run out.
    if (silent && [(__bridge NSString *)k isEqual:@"AXMenuBar"] && silent--) return kAXErrorCannotComplete;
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
static CFArrayRef fList(CGWindowListOption option, CGWindowID relative) {
    (void)relative;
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
        openWindow(@"Untitled");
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
- (void)openApplicationAtURL:(id)a configuration:(id)b completionHandler:(void (^)(FApp *,NSError *))c {
    (void)a; (void)b;
    // As Launch Services does it: the app comes forward with all it has. One
    // that was closed comes with what the person had open last.
    if (!running) running=closed;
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
static BOOL held, late, asked;
static int cards, clicks, begun, waits, hands, looked;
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

static NSMutableArray *sent, *landed, *where;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation RVControl
- (BOOL)sendKey:(CGKeyCode)c flags:(CGEventFlags)f text:(NSString *)t pid:(pid_t)p current:(BOOL (^)(void))cur {
    (void)p; (void)cur;
    if (handNow()) return NO;
    if (c==48 && theApp.a[@"next"]) { reads=0; afterTab=theApp.a[@"next"]; }
    if (t) [where addObject:((Node *)theApp.a[@"AXFocusedWindow"]).a[@"AXTitle"] ?: @""];
    if (t) [landed addObject:@[((Node *)theApp.a[@"AXFocusedUIElement"]).a[@"AXTitle"] ?: @"",t]];
    [sent addObject:t ?: c==36 ? (f&kCGEventFlagMaskShift ? @"<shift-return>" : @"<return>") : @"<key>"];
    return YES;
}
- (BOOL)prepareComputer { return YES; }
- (BOOL)goAhead { begun++; return YES; }
- (BOOL)ready:(BOOL (^)(void))cur { waits++; return cur(); }
- (void)look { looked=hands; }
- (BOOL)handed { return looked!=hands; }
- (BOOL)pressed { return NO; }
- (BOOL)pauseForApproval { return YES; }
- (BOOL)pointer:(NSString *)a from:(CGPoint)f to:(CGPoint)t scroll:(int)d current:(BOOL (^)(void))cur {
    (void)a; (void)f; (void)t; (void)d; (void)cur;
    if (handNow()) return NO;
    clicks++;
    return YES;
}
- (BOOL)beginComputer { return YES; }
- (BOOL)live { return YES; }
@end
static NSInteger answer=2;
@implementation RVCard
@end
@implementation RVPanel
- (NSInteger)ask:(NSString *)t text:(NSString *)x preview:(NSData *)i buttons:(NSArray *)b while:(BOOL (^)(void))c {
    (void)t; (void)x; (void)i; (void)b; (void)c;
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

static AXUIElementRef fWide(void) { return (AXUIElementRef)CFBridgingRetain(theApp); }
static AXError fAt(AXUIElementRef a, float x, float y, AXUIElementRef *hit) {
    (void)a; (void)x; (void)y;
    *hit=(AXUIElementRef)CFBridgingRetain(theApp.a[@"AXFocusedWindow"]);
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
    RVPanel *panel=[RVPanel new];
    panel.control=[RVControl new];
    panel.content=[RVCard new];
    panel.content.company=@"Acme";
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
static void openWindow(NSString *title) {
    Node *win=node(@"AXWindow",W,@{@"AXTitle":title},@[]);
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
    Node *item=node(@"AXMenuItem",W,@{@"AXMenuItemCmdChar":@"N",@"AXMenuItemCmdModifiers":@0},nil);
    theApp.a[@"AXMenuBar"]=node(@"AXMenuBar",W,nil,@[node(@"AXMenuBarItem",W,nil,@[node(@"AXMenu",W,nil,@[item])])]);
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

    // An address opens beside the person's tabs, never among them.
    c=visit(@"com.apple.Safari",@"Safari",@[]);
    where=[NSMutableArray array];
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"https://example.org/"});
    check(!addresses.count && [[sent componentsJoinedByString:@""] containsString:@"https://example.org/"] &&
          [[NSSet setWithArray:where] isEqual:[NSSet setWithObject:@"Untitled"]] && [raised isEqual:@[@"Untitled"]],
          @"an address goes to a window of the job");
    // Once the job is in a private window it stays there.
    openWindow(@"Private");
    where=[NSMutableArray array];
    go(c,@{@"action":@"screenshot"});
    go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"https://example.com/"});
    check(!addresses.count && where.count && [[NSSet setWithArray:where] isEqual:[NSSet setWithObject:@"Private"]],
          @"a private window of the job keeps the next address");
    running=nil;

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
    // A page can keep the focus where it is, for example to check the value.
    c=make(chrome[0],chrome[1],phone);
    go(c,@{@"action":@"screenshot"});
    landed=[NSMutableArray array];
    NSArray *stayed=go(c,@{@"action":@"type",@"frame":@1,@"text":@"555-0142\tOttawa"});
    check([landed isEqual:@[@[@"Phone",@"555-0142"]]] && [stayed.firstObject[@"text"] containsString:@"did not leave"],
          @"the next value is not typed into a field that kept the focus");

    // Allowed for a time or always no card stands, for no app and also when the
    // permission ends while the job runs. The next job asks again.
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
    // The card itself can give it for this job already.
    cards=0;
    c=visit(edit,@"TextEdit",@[@"TextEdit"]);
    [c setValue:nil forKey:@"_apps"];
    answer=2;
    go(c,@{@"action":@"begin",@"apps":@[@"TextEdit"]});
    go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"Calculator"});
    check(cards==1,@"a time chosen on the card covers this job's other apps");
    running=nil;

    // Sending what the person's words asked for. Never paying or deleting and
    // never where nobody can see to whom it goes.
    Node *to=node(@"AXStaticText",CGRectMake(300,120,400,19),@{@"AXValue":@"To: Dana Reed <dana@testco.example>"},nil);
    for (NSArray *one in @[@[@YES,@"mail",@"dana@testco.example",@YES,@0],@[@YES,@"send",@"Dana Reed",@YES,@0],
                           @[@YES,@"mail",@"dana@testco.example",@NO,@1],@[@NO,@"mail",@"dana@testco.example",@YES,@1],
                           @[@YES,@"mail",@"kim@testco.example",@YES,@1],@[@YES,@"pay",@"Dana Reed",@YES,@1],
                           @[@YES,@"buy",@"Dana Reed",@YES,@1],@[@YES,@"delete",@"Dana Reed",@YES,@1],@[@YES,@"other",@"Dana Reed",@YES,@1]]) {
        c=make(@"com.apple.mail",@"Mail",to);
        [c setValue:one[0] forKey:@"_free"];
        cards=clicks=0;
        answer=-1;
        go(c,@{@"action":@"screenshot"});
        go(c,@{@"action":@"confirm_click",@"frame":@1,@"coordinate":@[@20,@20],@"kind":one[1],@"told":one[3],
            @"effects":@[@{@"target":one[2],@"details":@"The delivery plan"}]});
        check(cards==[one[4] intValue] && clicks==!cards,[one componentsJoinedByString:@" "]);
        if (!cards) check([[record(c)[@"steps"] lastObject][@"effect"][@"target"] isEqual:one[2]],@"the record says to whom");
    }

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
        c=make(@"com.apple.mail",@"Mail",to);
        [c setValue:@YES forKey:@"_free"];
        go(c,@{@"action":@"screenshot"});
        cards=clicks=0;
        handIn=0;
        change=!moved.boolValue ? nil : ^{ theApp.a[@"AXFocusedWindow"]=theApp.a[@"AXMainWindow"]=node(@"AXWindow",W,@{@"AXTitle":@"Another"},@[to]); };
        held1=go(c,@{@"action":@"confirm_click",@"frame":@1,@"coordinate":@[@20,@20],@"kind":@"mail",@"told":@YES,
            @"effects":@[@{@"target":@"dana@testco.example",@"details":@"The delivery plan"}]});
        check(clicks==!moved.boolValue && !cards,moved.boolValue ? @"never into a window that came meanwhile" : @"an approved press is done after the hand, once");
    }
    change=nil;
    // Nothing is opened or raised while the hand is there.
    c=visit(edit,@"TextEdit",@[@"TextEdit"]);
    waits=0;
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"TextEdit"});
    check(waits>=4,@"opening, the new window and raising it each wait for the hand");
    running=nil;

    if (!failed) puts("computer: no needless card, card first, the person's windows, one-line fields, menus, message boxes, browsers");
    return failed ? 1 : 0;
}}
