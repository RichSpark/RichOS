// Bind the real review to synthetic AX nodes. No running browser, screen or input.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <assert.h>

static AXError copyTestValue(AXUIElementRef node, CFStringRef key, CFTypeRef *out) {
    id value = ((__bridge NSDictionary *)node)[(__bridge NSString *)key];
    if (value == NSNull.null) return kAXErrorCannotComplete;
    if (!value) return kAXErrorNoValue;
    *out = CFBridgingRetain(value);
    return kAXErrorSuccess;
}

static AXError testWritable(AXUIElementRef node, CFStringRef key, Boolean *out) {
    *out = node && CFEqual(key,kAXValueAttribute);
    return kAXErrorSuccess;
}

@interface Browser : NSObject
@property(nonatomic,strong) NSDictionary *web;
@property(nonatomic) BOOL asked;
@end

@implementation Browser
+ (Browser *)sharedWorkspace { return [Browser new]; }
- (Browser *)frontmostApplication { return self; }
- (pid_t)processIdentifier { return 12; }
- (pid_t)pid { return self.processIdentifier; }
- (BOOL)current { return YES; }
- (CGRect)region { return CGRectMake(0,0,640,480); }
- (id)window { return @"test"; }
- (NSInteger)ask:(NSString *)t text:(NSString *)x preview:(NSData *)p buttons:(NSArray *)b while:(BOOL (^)(void))current {
    self.asked = YES;
    return current() ? 2 : 0;
}
- (void)progress:(NSString *)title text:(NSString *)text {}
@end

#define NSWorkspace Browser
#define AXUIElementCopyAttributeValue copyTestValue
#define AXUIElementIsAttributeSettable testWritable
#import "../Form.m"

static NSMutableDictionary *field(NSString *role, NSString *title, NSString *hint, CGFloat y) {
    CGPoint p = {30,y};
    CGSize s = {215,22};
    return [@{@"AXRole":role, @"AXTitle":title, @"AXPlaceholderValue":hint, @"AXValue":@"",
        @"AXEnabled":@YES, @"AXWindow":@"test", @"AXChildren":@[],
        @"AXPosition":CFBridgingRelease(AXValueCreate(kAXValueCGPointType,&p)),
        @"AXSize":CFBridgingRelease(AXValueCreate(kAXValueCGSizeType,&s))} mutableCopy];
}

static bool ordinary(const char *label) { return strcmp(label,"Password") != 0; }

static RVForm *bindTest(NSArray *nodes, NSString *name, NSString *from, BOOL choice) {
    Browser *page = [Browser new];
    page.web = @{@"AXRole":@"AXWebArea", @"AXChildren":nodes};
    NSMutableDictionary *change = [@{@"name":name, @"to":@"York"} mutableCopy];
    if (from) change[@"from"] = from;
    RVForm *result = [RVForm bind:(id)page proposal:@{@"fields":@[change]} panel:(id)page
        safeLabel:ordinary live:^BOOL{return YES;}];
    assert(page.asked == choice);
    return result;
}

int main(void) {
    @autoreleasepool {
        NSString *text = @"AXTextField";
        // Invoice description, contact title and company lookup must never
        // hand their values to a different field with a matching hint.
        for (NSArray *pair in @[@[@"AXTextArea",@"Description"], @[@"AXPopUpButton",@"Title"],
                                @[@"AXComboBox",@"Company"]]) {
            NSDictionary *control = field(pair[0],pair[1],@"",20);
            NSDictionary *other = field(text,@"Job title",pair[1],65);
            assert(!bindTest(@[control,other],pair[1],nil,NO));
            assert(!bindTest(@[other,control],pair[1],nil,NO));
        }
        // A visible caption need not be associated with its control in HTML.
        for (NSArray *item in @[@[@"Description",@"AXTextArea",@"Description",@""],
                                 @[@"Company *",text,@"Company",@""],
                                 @[@"Title",@"AXButton",@"Title",@"Job title"]]) {
            NSMutableDictionary *caption = field(@"AXStaticText",@"",@"",10);
            caption[@"AXValue"] = item[0];
            NSMutableDictionary *control = field(item[1],@"",@"",45);
            if ([item[1] isEqual:@"AXButton"]) control[@"AXValue"] = @"Mr";
            NSDictionary *other = field(text,item[3],item[2],200);
            assert(!bindTest(@[caption,control,other],item[2],nil,NO));
            assert(!bindTest(@[other,caption],item[2],nil,NO));
            caption[@"AXTitle"] = @"Other";
            caption[@"AXDescription"] = item[0];
            caption[@"AXValue"] = @"";
            assert(!bindTest(@[caption,other],item[2],nil,NO));
        }
        NSMutableDictionary *note = field(@"AXGroup",@"Other",@"",30);
        NSDictionary *empty = field(text,@"",@"City",70);
        note[@"AXValue"] = NSNull.null;
        assert(!bindTest(@[note,empty],@"City",nil,NO));
        note[@"AXValue"] = @"City";
        assert(!bindTest(@[note,empty],@"City",nil,NO));
        note[@"AXValue"] = @"Place";
        assert(bindTest(@[note,empty],@"City",nil,NO));
        NSMutableDictionary *city = field(text,@"",@"City",20);
        city[@"AXValue"] = @"Leeds";
        NSDictionary *other = field(text,@"",@"City",65);
        assert(!bindTest(@[city,other],@"City",@"Leeds",NO));
        assert(!bindTest(@[city],@"City",nil,NO));
        assert(!bindTest(@[field(text,@"Password",@"City",20)],@"City",nil,NO));
        assert(!bindTest(@[city,other],@"City",nil,NO));
        city[@"AXValue"] = @"";
        assert(bindTest(@[city,other],@"City",nil,YES));
        NSDictionary *labeled = field(text,@"* City:",@"",100);
        RVForm *form = bindTest(@[other,labeled],@"City",nil,NO);
        assert([form.rows.firstObject.firstObject isEqual:@"* City:"]);
        NSMutableDictionary *email = field(text,@"Email *",@"：Email Address＊",40);
        form = bindTest(@[email],@"Email Address",nil,NO);
        assert([form.rows.firstObject.firstObject isEqual:@"Email *\n：Email Address＊"]);
        email[@"AXPlaceholderValue"] = @"Different";
        assert(![form currentAfter:0]);
    }
}
