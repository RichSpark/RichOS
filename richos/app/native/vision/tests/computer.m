// The real Computer.m on an accessibility tree in memory. No window, app,
// picture or input: the system calls below are stand-ins. Field values and
// sizes are the ones Safari and Chrome gave in the test guest on macOS 15.7.
#import <Carbon/Carbon.h>
#import "../Panel.h"
#import "../Computer.h"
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
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation RVControl
- (BOOL)sendKey:(CGKeyCode)c flags:(CGEventFlags)f text:(NSString *)t pid:(pid_t)p current:(BOOL (^)(void))cur {
    (void)p; (void)cur;
    if (c==48 && theApp.a[@"next"]) { reads=0; afterTab=theApp.a[@"next"]; }
    if (t) [where addObject:((Node *)theApp.a[@"AXFocusedWindow"]).a[@"AXTitle"] ?: @""];
    if (t) [landed addObject:@[((Node *)theApp.a[@"AXFocusedUIElement"]).a[@"AXTitle"] ?: @"",t]];
    [codes addObject:@(c)];
    // A box changes for the key alone, unless the page holds it.
    Node *at=theApp.a[@"AXFocusedUIElement"];
    if (c==49 && !t && [at.a[@"AXRole"] isEqual:@"AXCheckBox"] && !at.a[@"held"]) at.a[@"AXValue"]=@(![at.a[@"AXValue"] intValue]);
    [sent addObject:t ?: c==36 ? (f&kCGEventFlagMaskShift ? @"<shift-return>" : @"<return>") : @"<key>"];
    return YES;
}
- (BOOL)prepareComputer { return YES; }
- (BOOL)beginComputer { return YES; }
- (BOOL)live { return YES; }
@end
@implementation RVCard
@end
@implementation RVPanel
- (NSInteger)ask:(NSString *)t text:(NSString *)x preview:(NSData *)i buttons:(NSArray *)b while:(BOOL (^)(void))c {
    (void)t; (void)x; (void)i; (void)b; (void)c;
    asked=YES;
    dispatch_semaphore_signal(cardUp);
    return 2;
}
- (void)progress:(NSString *)t text:(NSString *)x { (void)t; (void)x; }
@end
#pragma clang diagnostic pop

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
    theApp.a[@"AXMenuBar"]=node(@"AXMenuBar",W,nil,@[node(@"AXMenuBarItem",W,nil,@[node(@"AXMenu",W,nil,@[item,
        node(@"AXMenuItem",W,@{@"AXMenuItemCmdChar":@"N",@"AXMenuItemCmdModifiers":@1,@"opens":@"Private"},nil)])])]);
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
    // The browser is closed: it starts without an ordinary window.
    c=visit(chrome[0],chrome[1],@[]);
    closed=running;
    @try { [c setValue:[NSMutableSet setWithObject:running.bundleURL.URLByResolvingSymlinksInPath] forKey:@"_privateIn"];
        [c setValue:[NSMutableArray array] forKey:@"_private"]; } @catch (NSException *e) { (void)e; }
    running=nil;
    theApp.a[@"AXWindows"]=@[];
    [theApp.a removeObjectsForKeys:@[@"AXFocusedWindow",@"AXMainWindow"]];
    where=[NSMutableArray array];
    go(c,@{@"action":@"open",@"frame":@0,@"text":@"Google Chrome"});
    go(c,@{@"action":@"open",@"frame":[c valueForKey:@"_frame"],@"text":@"https://example.org/"});
    check(where.count && [[NSSet setWithArray:titles()] isEqual:[NSSet setWithObject:@"Private"]] && [titles() count]==1,
          @"a closed browser starts with the private window alone");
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

    if (!failed) puts("computer: card first, the person's windows, one-line fields, menus, message boxes, browsers");
    return failed ? 1 : 0;
}}
