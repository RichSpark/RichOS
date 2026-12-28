// The real Computer.m on an accessibility tree in memory. No window, app,
// picture or input: the system calls below are stand-ins. Field values and
// sizes are the ones Safari and Chrome gave in the test guest on macOS 15.7.
#import "../Panel.h"
#import "../Computer.h"
#import <ApplicationServices/ApplicationServices.h>

@interface Node : NSObject
@property(nonatomic,strong) NSMutableDictionary *a;
@end
@implementation Node
@end
static const CGRect W={{0,0},{1200,800}};
static Node *node(NSString *role, CGRect r, NSDictionary *more, NSArray *kids) {
    Node *n=[Node new];
    n.a=[@{@"AXRole":role,@"AXChildren":kids ?: @[]} mutableCopy];
    n.a[@"AXPosition"]=CFBridgingRelease(AXValueCreate(kAXValueCGPointType,&r.origin));
    n.a[@"AXSize"]=CFBridgingRelease(AXValueCreate(kAXValueCGSizeType,&r.size));
    if (more) [n.a addEntriesFromDictionary:more];
    return n;
}
static Node *theApp;
static int switched;
static AXError fSet(AXUIElementRef e, CFStringRef k, CFTypeRef v) {
    (void)e; (void)v;
    if ([(__bridge NSString *)k isEqual:@"AXEnhancedUserInterface"]) switched++;
    return kAXErrorSuccess;
}
static AXError fCopy(AXUIElementRef e, CFStringRef k, CFTypeRef *out) {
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
@end
@implementation FApp
@end
static FApp *front;
@interface FWorkspace : NSObject
@end
@implementation FWorkspace
+ (FWorkspace *)sharedWorkspace { return [FWorkspace new]; }
- (id)frontmostApplication { return front; }
- (NSURL *)URLForApplicationToOpenURL:(NSURL *)u { (void)u; return [NSURL fileURLWithPath:@"/Applications/Safari.app"]; }
- (NSURL *)URLForApplicationWithBundleIdentifier:(NSString *)b { (void)b; return nil; }
- (void)openURLs:(id)a withApplicationAtURL:(id)b configuration:(id)c completionHandler:(id)d { (void)a; (void)b; (void)c; (void)d; }
- (void)openApplicationAtURL:(id)a configuration:(id)b completionHandler:(id)c { (void)a; (void)b; (void)c; }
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
    w.frame=W; w.windowID=7; w.isOnScreen=YES; w.title=@"Page"; w.owningApplication=front;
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

static NSMutableArray *sent;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation RVControl
- (BOOL)sendKey:(CGKeyCode)c flags:(CGEventFlags)f text:(NSString *)t pid:(pid_t)p current:(BOOL (^)(void))cur {
    (void)p; (void)cur;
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
#define NSWorkspace FWorkspace
#define SCContentFilter FFilter
#define rvCaptureAtScale fCapture
#include "../Computer.m"
#undef NSWorkspace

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
    RVComputer *c=[RVComputer new];
    [c setValue:@{name:url.URLByResolvingSymlinksInPath} forKey:@"_apps"];
    [c setValue:[RVControl new] forKey:@"_control"];
    sent=[NSMutableArray array];
    return c;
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
    if (!failed) puts("computer: card first, one-line fields, message boxes, browsers");
    return failed ? 1 : 0;
}}
