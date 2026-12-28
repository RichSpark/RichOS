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

static RVForm *bindTest(NSArray *nodes, NSString *name, BOOL choice) {
    Browser *page = [Browser new];
    page.web = @{@"AXRole":@"AXWebArea", @"AXChildren":nodes};
    NSMutableDictionary *change = [@{@"name":name, @"to":@"York"} mutableCopy];
    RVForm *result = [RVForm bind:(id)page proposal:@{@"fields":@[change]} panel:(id)page
        live:^BOOL{return YES;}];
    assert(page.asked == choice);
    return result;
}

int main(void) {
    @autoreleasepool {
        NSString *text = @"AXTextField";
        NSDictionary *hint = field(text,@"Job title",@"Title",20);
        assert(!bindTest(@[hint],@"Title",NO));
        assert(!bindTest(@[field(text,@"",@"City",20)],@"City",NO));
        NSDictionary *menu = field(@"AXPopUpButton",@"Title",@"",80);
        assert(!bindTest(@[menu,hint],@"Title",NO));

        NSDictionary *other = field(text,@"City",@"",20);
        for (NSString *title in @[@"* City:", @"：City＊", @"City (required) *", @"City Required question"]) {
            NSDictionary *labeled = field(text,title,@"",100);
            RVForm *form = bindTest(@[labeled],@"City",NO);
            assert([form.rows.firstObject.firstObject isEqual:title]);
            assert(bindTest(@[other],@"* City:",NO));
            assert(bindTest(@[other,labeled],@"City",YES));
        }
        assert(!bindTest(@[field(text,@"Phone (work)",@"",20)],@"Phone",NO));
    }
}
