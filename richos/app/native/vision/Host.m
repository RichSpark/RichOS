#import "Panel.h"
#import "Form.h"

// One callback scoped to a synchronous native call. No retained Rust
// references, AX objects, image paths or approval tokens in JavaScript.
typedef bool (*RVLive)(void *);
@interface RVWork : NSObject
@property(nonatomic,strong) RVPanel *panel;
@property(nonatomic,strong) RVControl *control;
@property(nonatomic,strong) RVSelection *target;
@property(nonatomic,strong) RVChart *chart API_AVAILABLE(macos(14.0));
@property(nonatomic,strong) RVDraft *draft;
@property(nonatomic,strong) RVForm *form;
@property(nonatomic,copy) NSString *formSummary;
@property(nonatomic,copy) NSString *task;
@end
@implementation RVWork
@end

static char *json(id value) {
    if (!value) return NULL;
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    return bytes ? strdup([[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding].UTF8String) : NULL;
}

static NSString *source(RVWork *job) {
    return [NSString stringWithFormat:@"%@ · %@",job.target.browser,job.target.site];
}

// No prompt at launch. One missing permission per deliberate request,
// never retry work after Settings opens or after a permission changes.
static void explain(RVPanel *panel, BOOL screen) {
    NSString *title = nil, *reason = nil;
    if (!AXIsProcessTrusted() || !CGPreflightPostEventAccess()) {
        title = @"Accessibility";
        reason = screen ? @"RichOS needs Accessibility to check the selected window, move the pointer once and verify the new TextEdit draft." :
            @"RichOS needs Accessibility to check the selected window and enter only the two fields you approve.";
    } else if (screen && !CGPreflightScreenCaptureAccess()) {
        title = @"Screen Recording";
        reason = @"RichOS needs Screen Recording to preview the selected chart and read its tooltip. You choose what to share.";
    } else if (!CGPreflightListenEventAccess()) {
        title = @"Input Monitoring";
        reason = @"RichOS needs to detect Escape and your own input to stop immediately. No keystrokes are saved.";
    } else return;
    NSInteger result = [panel ask:title text:[reason stringByAppendingString:
        @" You can also send a cropped RichGlance picture for help without giving control."]
        preview:nil buttons:@[@"Open System Settings",@"Cancel"] while:^BOOL {return RVControl.explaining;}];
    [panel close];
    if (result != 1) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *pane;
        if ([title isEqual:@"Accessibility"]) {
            NSDictionary *options = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@YES};
            AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
            pane = @"Privacy_Accessibility";
        } else if ([title isEqual:@"Screen Recording"]) {
            CGRequestScreenCaptureAccess();
            pane = @"Privacy_ScreenCapture";
        } else {
            CGRequestListenEventAccess();
            pane = @"Privacy_ListenEvent";
        }
        NSString *url = [@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:pane];
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:url]];
    });
}

void *rv_begin(const char *company, const char *task, bool screen) {
    @autoreleasepool {
        if (NSThread.isMainThread || !company || !task) return NULL;
        RVWork *job = [RVWork new];
        job.task = [NSString stringWithUTF8String:task];
        job.panel = [RVPanel new];
        job.panel.company = [NSString stringWithUTF8String:company];
        job.control = [RVControl beginWithScreen:screen];
        if (!job.control) {
            [RVControl explainIfIdle:^{ explain(job.panel,screen); }];
            return NULL;
        }
        job.panel.control = job.control;
        __weak RVPanel *panel = job.panel;
        job.control.onStop = ^{ [panel close]; };
        return (__bridge_retained void *)job;
    }
}

void rv_end(void *ctx) {
    @autoreleasepool {
        RVWork *job = CFBridgingRelease(ctx);
        [job.control stop];
        [job.panel close];
        [job.control finish];
    }
}

bool rv_live(void *ctx) {
    @autoreleasepool { return [(__bridge RVWork *)ctx control].live; }
}

int rv_destination(void *ctx) {
    @autoreleasepool {
        RVWork *job = (__bridge RVWork *)ctx;
        if (!job.control.live) return -1;
        if (![NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.TextEdit"].count) {
            [job.panel progress:@"Starting TextEdit in the background"
                text:@"No document until you approve the chart. Esc to interrupt"];
        }
        if (!job.control.live) return -1;
        BOOL (^live)(void) = ^BOOL { return job.control.live; };
        job.draft = [RVDraft prepareWhile:live];
        if (!live()) return -1;
        if (!job.draft) return 0;
        OSStatus status = [job.draft permissionAsking:NO];
        if (status == errAEEventWouldRequireUserConsent && live()) {
            NSInteger choice = [job.panel ask:@"Create drafts in TextEdit?"
                text:@"macOS will ask to let RichOS control TextEdit. RichVision uses this to create one new, unsaved document after you review the chart and choose Allow once."
                preview:nil buttons:@[@"Continue",@"Cancel"] while:live];
            [job.panel close];
            if (choice != 1 || !live()) return -1;
            status = [job.draft permissionAsking:YES];
        }
        if (!live()) return -1;
        if (status == errAEEventNotPermitted) {
            NSInteger choice = [job.panel ask:@"TextEdit access is off"
                text:@"To create a draft, enable TextEdit under RichOS in Privacy & Security › Automation. You can still use a RichGlance picture to ask about the chart."
                preview:nil buttons:@[@"Open System Settings",@"Cancel"] while:live];
            if (choice == 1 && live()) dispatch_async(dispatch_get_main_queue(), ^{
                [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
                    @"x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"]];
            });
            return -2;
        }
        if (status != noErr) fprintf(stderr,"[richvision] TextEdit permission check %d\n",(int)status);
        return status == noErr ? 1 : 0;
    }
}

char *rv_select(void *ctx, RVLive live, void *caller) {
    @autoreleasepool {
        if (@available(macOS 14.0,*)) {
            RVWork *job = (__bridge RVWork *)ctx;
            BOOL (^check)(void) = ^BOOL { return job.control.live && live(caller); };
            NSInteger response = [job.panel ask:@"Choose the chart" text:
                @"Bring Safari or Chrome to the front. Choose Select area, then drag around the chart, including its labels and where the tooltip will appear. Leave private details out."
                preview:nil buttons:@[@"Select area",@"Cancel"] while:check];
            if (response != 1 || ![job.panel selectArea:check]) return NULL;
            [job.panel progress:@"Checking your selection" text:@"Only on this Mac · Esc to interrupt"];
            job.target = [RVSelection bind:job.panel.region owner:job.panel.pid live:job.control];
            if (!job.target || !check()) return NULL;
            job.chart = [job.target chart:job.control];
            NSData *data = job.chart.png;
            if (!data || data.length > 4500000 || !check()) return NULL;
            NSString *message = [NSString stringWithFormat:@"%@\n%@\n\nOnly the selected chart and your request go to Anthropic. They and the result can remain in provider records and the Mac session transcript. The tooltip is read locally. Nothing moves until you allow it.",source(job),job.task];
            response = [job.panel ask:@"Share this chart?" text:message preview:data
                  buttons:@[@"Send",@"Cancel"] while:check];
            if (response != 1 || !check() || ![job.chart matchesPreview] || !check()) return NULL;
            [job.panel progress:@"Finding the point" text:[source(job) stringByAppendingString:@" · Anthropic · Esc to interrupt"]];
            return json(@{@"png":[data base64EncodedStringWithOptions:0],
                @"site":job.target.site, @"width":@(job.panel.region.size.width),
                @"height":@(job.panel.region.size.height)});
        }
        return NULL;
    }
}

char *rv_labels(void *ctx) {
    @autoreleasepool {
        if (@available(macOS 14.0,*)) return json([(__bridge RVWork *)ctx chart].labels);
        return NULL;
    }
}

int rv_review(void *ctx, const char *subject, RVLive live, void *caller) {
    @autoreleasepool {
        if (@available(macOS 14.0,*)) {
            RVWork *job = (__bridge RVWork *)ctx;
            if (!job.draft) return -2;
            BOOL (^check)(void) = ^BOOL { return job.control.live && live(caller); };
            if (!check() || !job.target.current) return -1;
            NSString *summary = [NSString stringWithFormat:@"%@\n%@\n\nBring the chart to the front. I’ll use your pointer now to read the tooltip, then put the verified total and source in one new unsaved TextEdit document.\n\nChart shared with Anthropic. Move the mouse to take over. Esc interrupts. Press twice within a second to stop everything.",
                source(job),[NSString stringWithUTF8String:subject]];
            NSInteger decision = [job.panel ask:@"Review before Rich uses your pointer" text:summary
                preview:job.chart.png buttons:@[@"Allow once",@"Change",@"Cancel"] while:check];
            return (int)decision;
        }
        return -1;
    }
}

char *rv_read(void *ctx, uint32_t x, uint32_t y, RVLive live, void *caller) {
    @autoreleasepool {
        if (@available(macOS 14.0,*)) {
            RVWork *job = (__bridge RVWork *)ctx;
            [job.panel progress:@"Rich has the pointer" text:[source(job) stringByAppendingString:@" · Esc to interrupt"]];
            if (!live(caller) || !job.control.live) return NULL;
            NSArray *lines = [job.chart readAt:CGPointMake(x,y) using:job.control sampled:^(CGPoint point) {
                [job.panel pointAt:CGRectMake(point.x-7,point.y-7,14,14)];
                [job.panel progress:@"Checking the total" text:@"Pointer released · Esc to interrupt"];
            }];
            if (!lines || !live(caller) || !job.control.live) return NULL;
            return json(lines);
        }
        return NULL;
    }
}

// Only the latest verified draft is reachable. Nothing here survives a restart.
static RVDraft *lastDraft;
static NSString *lastTurn;

bool rv_open_draft(const char *turn) {
    @autoreleasepool {
        RVDraft *draft;
        @synchronized (RVDraft.class) {
            if (![lastTurn isEqual:[NSString stringWithUTF8String:turn]]) return false;
            draft = lastDraft;
        }
        return [draft reveal];
    }
}

bool rv_create(void *ctx, const char *turn, const char *contents, RVLive live, void *caller) {
    @autoreleasepool {
        RVWork *job = (__bridge RVWork *)ctx;
        [job.panel progress:@"Writing one draft" text:@"TextEdit · Esc to interrupt"];
        BOOL verified = [job.draft write:[NSString stringWithUTF8String:contents] whileCurrent:^BOOL {
            return job.control.live && live(caller);
        }];
        if (verified) {
            @synchronized (RVDraft.class) {
                lastTurn = [NSString stringWithUTF8String:turn];
                lastDraft = job.draft;
            }
        }
        return verified;
    }
}

// Only the two proposed changes in the current conversation can reach here.
// No screenshot, hover, form submission or arbitrary typing.
bool rv_form_select(void *ctx, const char *proposal, RVLive live, void *caller) {
    @autoreleasepool {
        RVWork *job = (__bridge RVWork *)ctx;
        BOOL (^check)(void) = ^BOOL { return job.control.live && live(caller); };
        if (!proposal || !check()) return false;
        NSDictionary *edit = [NSJSONSerialization JSONObjectWithData:
            [NSData dataWithBytes:proposal length:strlen(proposal)] options:0 error:nil];
        if (!edit) return false;
        NSInteger response = [job.panel ask:@"Choose the record" text:
            @"Bring Safari or Chrome forward. Drag around the record heading and both fields. RichOS checks the fields on this Mac. No picture is taken."
            preview:nil buttons:@[@"Select area",@"Cancel"] while:check];
        if (response != 1 || ![job.panel selectArea:check]) return false;
        [job.panel progress:@"Checking the two fields" text:@"Only on this Mac · Esc to interrupt"];
        job.target = [RVSelection bind:job.panel.region owner:job.panel.pid live:job.control];
        if (!job.target || !check()) {
            fprintf(stderr,"[richvision] form window unavailable before review\n");
            return false;
        }
        job.form = [RVForm bind:job.target proposal:edit];
        if (!job.form || !check()) return false;
        NSMutableString *summary = [NSMutableString stringWithFormat:@"%@\n%@\n",source(job),edit[@"record"]];
        for (NSDictionary *field in edit[@"fields"]) {
            [summary appendFormat:@"\n%@  ·  %@ → %@",field[@"name"],field[@"from"],field[@"to"]];
        }
        [summary appendString:@"\n\nThis page may save these changes immediately. Allow once lets me select and replace both values, including immediate saving. I won’t press Save or Submit. For a draft only, choose Keep in RichOS. Esc interrupts. Press twice within one second to stop everything."];
        job.formSummary = summary;
        return check();
    }
}

int rv_form_review(void *ctx, RVLive live, void *caller) {
    @autoreleasepool {
        RVWork *job = (__bridge RVWork *)ctx;
        BOOL (^check)(void) = ^BOOL { return job.control.live && live(caller); };
        if (!job.formSummary || !job.form || !check()) return -1;
        NSInteger choice = [job.panel ask:@"Review before Rich fills these fields" text:job.formSummary
            preview:nil buttons:@[@"Allow once",@"Keep in RichOS",@"Change",@"Cancel"] while:check];
        if (choice == 1 && job.control.readyForEntry && check()) {
            [job.panel progress:@"Filling two fields" text:@"Esc to interrupt"];
            return 1;
        }
        return choice == 2 ? 3 : choice == 3 ? 2 : 0;
    }
}

int rv_enter_field(void *ctx, uint32_t index, RVLive live, void *caller) {
    @autoreleasepool {
        RVWork *job = (__bridge RVWork *)ctx;
        return [job.form enter:index using:job.control point:^(CGRect rect) {
            [job.panel pointAt:rect];
        } live:^BOOL {
            return job.control.readyForEntry && live(caller);
        }];
    }
}
