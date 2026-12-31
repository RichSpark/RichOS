#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

// A signed, noninteractive child. Only the bundled bridge runs in the
// page. It builds a worker from in-memory files under the page's CSP.
static void fail(NSError *error) {
    NSString *reason = error.userInfo[@"WKJavaScriptExceptionMessage"] ?: error.localizedDescription;
    fprintf(stderr, "%s\n", reason.UTF8String ?: "unable to draw frame");
    exit(4);
}
@interface PlaceRenderer : NSObject <WKNavigationDelegate>
@property(nonatomic, strong) WKWebView *page;
@property(nonatomic, strong) NSDictionary *data;
@property(nonatomic, strong) NSString *program;
@property(nonatomic) NSInteger index;
@property(nonatomic) NSInteger count;
@end

@implementation PlaceRenderer
- (void)nextFrame {
    if (self.count > 0 && self.index == self.count) {
        exit(fflush(stdout) == 0 ? 0 : 6);
    }
    [self.page callAsyncJavaScript:@"return window.placeFrame(index)"
                        arguments:@{@"index": @(self.index)}
                          inFrame:nil inContentWorld:WKContentWorld.pageWorld
                completionHandler:^(id result, NSError *error) {
        if (error || ![result isKindOfClass:NSString.class]) fail(error);
        if (![result length]) {
            if (self.count || !self.index) fail(nil);
            exit(fflush(stdout) == 0 ? 0 : 6);
        }
        // WebKit has already returned the full string. Decode in complete base64
        // groups so the next copy stays bounded even for a dense frame.
        NSString *encoded = result;
        const NSUInteger chunk = 1024 * 1024;
        for (NSUInteger pos = 0; pos < encoded.length; pos += chunk) {
            @autoreleasepool {
                NSRange range = NSMakeRange(pos, MIN(chunk, encoded.length - pos));
                NSString *part = [encoded substringWithRange:range];
                NSData *bytes = [[NSData alloc] initWithBase64EncodedString:part options:0];
                if (!bytes.length || fwrite(bytes.bytes, 1, bytes.length, stdout) != bytes.length) exit(5);
            }
        }
        self.index++;
        [self nextFrame];
    }];
}

- (void)webView:(WKWebView *)page didFinishNavigation:(WKNavigation *)navigation {
    (void)navigation;
    [page evaluateJavaScript:self.program completionHandler:^(id result, NSError *error) {
        (void)result;
        if (error) fail(error);
        [page callAsyncJavaScript:@"await window.placeSetup(input)" arguments:@{@"input":self.data}
                inFrame:nil inContentWorld:WKContentWorld.pageWorld
                completionHandler:^(id value, NSError *failure) {
            (void)value;
            if (failure) fail(failure);
            [self nextFrame];
        }];
    }];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)page {
    (void)page;
    exit(4);
}
@end

int richos_render_place(const char *program, size_t length) {
    @autoreleasepool {
        NSData *input = [[NSFileHandle fileHandleWithStandardInput] readDataToEndOfFile];
        if (!input.length) return 2;
        id data = [NSJSONSerialization JSONObjectWithData:input options:0 error:nil];
        if (![data isKindOfClass:NSDictionary.class] || ![data[@"frames"] isKindOfClass:NSNumber.class]) return 2;
        NSInteger frames = [data[@"frames"] integerValue];
        double fps = [data[@"fps"] ?: @24 doubleValue];
        if (frames <= 0 || !isfinite(fps) || fps <= 0 || (frames > 1 && frames / fps > 180.0)) return 2;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        PlaceRenderer *renderer = [PlaceRenderer new];
        renderer.page = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 720) configuration:config];
        renderer.page.navigationDelegate = renderer;
        // Pull the scene stream until the worker signals completion.
        renderer.count = [data[@"trace"] boolValue] ? 0 : frames;
        renderer.data = data;
        renderer.program = [[NSString alloc] initWithBytes:program length:length encoding:NSUTF8StringEncoding];
        [renderer.page loadHTMLString:@"<!doctype html><meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; worker-src blob:; img-src data:; connect-src 'none'; base-uri 'none'; form-action 'none'\"><body>" baseURL:nil];
        [NSApp run];
        return 7;
    }
}
