#import "Panel.h"
#import "Form.h"
#import "Computer.h"
#import "Allow.h"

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
@property(nonatomic,strong) RVComputer *computer API_AVAILABLE(macos(14.0));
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
        reason = screen ? @"RichOS needs Accessibility to check controls and use the pointer and keyboard for the job you approve." :
            @"RichOS needs Accessibility to check the selected window and enter only the fields you approve.";
    } else if (screen && !CGPreflightScreenCaptureAccess()) {
        title = @"Screen Recording";
        reason = @"RichOS needs Screen Recording to see the window or area you approve.";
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

void *rv_begin(const char *company, const char *task, bool screen, bool light, const uint8_t *icon, size_t len) {
    @autoreleasepool {
        if (NSThread.isMainThread || !company || !task) return NULL;
        RVWork *job = [RVWork new];
        job.task = [NSString stringWithUTF8String:task];
        job.panel = [RVPanel new];
        job.panel.content = [RVCard new];
        job.panel.content.light = light;
        job.panel.content.icon = [NSData dataWithBytes:icon length:len];
        job.panel.content.company = [NSString stringWithUTF8String:company];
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

// What the person allowed, from RichOS's settings and back to them.
void rv_setup(const char *saved, bool (*save)(const char *)) {
    @autoreleasepool { [RVAllow load:saved ? [NSString stringWithUTF8String:saved] : nil save:save]; }
}
char *rv_allowed(void) {
    @autoreleasepool { return json(RVAllow.state); }
}
bool rv_ask_each_job(void) {
    @autoreleasepool { return [RVAllow askEachJob]; }
}
bool rv_show(const char *what) {
    @autoreleasepool {
        if (![RVAllow setShow:[NSString stringWithUTF8String:what]]) return false;
        [RVPanel formChanged];
        return true;
    }
}

bool rv_asking(void) { return RVPanel.asking; }

// A card of a job is told to RichOS when it opens and when it closes, so the paired
// phone can show it. Its answer from there is a press on that same card.
void rv_cards(void (*tell)(const char *)) { rvCardTold = tell; }
bool rv_answer(const char *card, const char *answer, long length, bool hours) {
    @autoreleasepool {
        if (!card || !answer) return false;
        return [RVPanel answer:[NSString stringWithUTF8String:card] with:[NSString stringWithUTF8String:answer]
                        length:length hours:hours];
    }
}

bool rv_paused(void *ctx) {
    return [(__bridge RVWork *)ctx control].paused;
}

bool rv_pause(void *ctx, const char *question, bool signIn) {
    @autoreleasepool {
        if (@available(macOS 14.0,*)) {
            RVWork *job=(__bridge RVWork *)ctx;
            [job.control interrupt];
            if (!job.control.paused) return false;
            [job.computer pause];
            [job.panel showPause:question ? [NSString stringWithUTF8String:question] : nil signIn:signIn];
            return job.control.paused;
        }
        return false;
    }
}

bool rv_resume(void *ctx, bool fromChat, bool contextOnly) {
    @autoreleasepool {
        if (@available(macOS 14.0,*)) {
            RVWork *job=(__bridge RVWork *)ctx;
            if (!fromChat && !job.panel.continueChosen) return false;
            __block BOOL ok=NO;
            dispatch_sync(dispatch_get_main_queue(), ^{ ok=[job.control resumeComputer:contextOnly]; });
            if (!ok) return false;
            [job.computer keepAwake];
            [job.panel working];
            return true;
        }
        return false;
    }
}

char *rv_computer(void *ctx, const char *input, RVLive live, void *caller, bool (*still)(void *, uint64_t), void *list) {
    @autoreleasepool {
        if (@available(macOS 14.0,*)) {
            RVWork *job = (__bridge RVWork *)ctx;
            if (!input || !live(caller)) return NULL;
            NSData *data = [NSData dataWithBytes:input length:strlen(input)];
            NSDictionary *request = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (![request isKindOfClass:NSDictionary.class]) return NULL;
            if (!job.computer && [request[@"action"] isEqual:@"begin"]) job.computer = [RVComputer new];
            job.computer.stillAsked = ^BOOL(NSNumber *entry){ return still(list,entry.unsignedLongLongValue); };
            NSArray *result = [job.computer step:request panel:job.panel task:job.task current:^BOOL{
                return !job.control.paused && live(caller);
            }];
            job.computer.stillAsked = nil;
            if (!result || !live(caller)) return NULL;
            NSData *encoded = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
            NSString *answer = [[NSString alloc] initWithData:encoded encoding:NSUTF8StringEncoding];
            return answer ? strdup(answer.UTF8String) : NULL;
        }
        return NULL;
    }
}

// What the job did and whether the person ended it, for the message Rich
// gets when no receipt comes. Never a picture and nothing read after a stop.
char *rv_record(void *ctx) {
    @autoreleasepool {
        if (@available(macOS 14.0,*)) {
            RVWork *job=(__bridge RVWork *)ctx;
            NSMutableDictionary *record=[[job.computer record] mutableCopy];
            record[@"stopped_by_person"]=@(job.control.emergency);
            return json(record);
        }
        return NULL;
    }
}

void rv_end(void *ctx) {
    @autoreleasepool {
        RVWork *job = CFBridgingRelease(ctx);
        [job.control stop];
        if (@available(macOS 14.0,*)) [job.computer giveBack];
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
            // The selected chart always goes to the native Anthropic
            // locator. A different recipient or terms must use a new key.
            NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
            NSString *terms = @"RichVision.chart.Anthropic.v2";
            BOOL first = ![prefs boolForKey:terms];
            RVCard *card = job.panel.content;
            card.kicker = @"needs a chart";
            card.foot = first ? @"macOS may ask to bypass its private window picker. RichOS needs direct access to preview the area you choose and read its tooltip. You can decline and send a cropped picture instead." :
                @"macOS may ask again for screen access. You can decline and send a cropped picture instead.";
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
            card.kicker = @"ready to share";
            card.rows = @[@[@"Company",card.company],@[@"Where",source(job)],@[@"Request",job.task],@[@"Goes to",@"Anthropic"]];
            card.foot = @"Only if you choose Allow once, I’ll share the same area with its tooltip. Nothing else on the page goes to Anthropic.";
            NSString *message = first ?
                @"Your message and this chart go to Anthropic. Anthropic can keep them in its records. Your message stays in this Mac’s session transcript. No other windows or tabs are shared." :
                @"This chart and your request go to Anthropic.";
            response = [job.panel ask:@"Share this chart?" text:message preview:data
                  buttons:@[@"Send",@"Cancel"] while:check];
            if (response != 1 || !check() || ![job.chart matchesPreview] || !check()) return NULL;
            [prefs setBool:YES forKey:terms];
            [job.panel progress:@"Finding the point" text:[source(job) stringByAppendingString:@" · Anthropic · Esc to interrupt"]];
            return json(@{@"png":[data base64EncodedStringWithOptions:0],
                @"site":job.target.site, @"width":@(job.panel.region.size.width),
                @"height":@(job.panel.region.size.height)});
        }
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
            RVCard *card = job.panel.content;
            card.kicker = @"needs your pointer";
            NSString *chart = [NSString stringWithUTF8String:subject];
            card.rows = @[@[@"Company",card.company],@[@"Where",source(job)],@[@"Chart",chart],
                @[@"Can change",@"Only the selected chart when the tooltip appears"],
                @[@"Goes to",@"Anthropic · this chart and its tooltip"],@[@"Result",@"One new, unsaved TextEdit document"]];
            card.foot = @"One hover. No click or typing in the browser. Move the mouse to take it back. Esc interrupts. Press twice within one second to stop everything.";
            NSInteger decision = [job.panel ask:@"I need your pointer now. I’ll share just this chart and its tooltip with Anthropic and put the result in one new, unsaved TextEdit document." text:@""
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
            [job.panel progress:@"Rich has your pointer" text:[source(job) stringByAppendingString:@" · Esc to interrupt"]];
            if (!live(caller) || !job.control.live) return NULL;
            NSData *data = [job.chart readAt:CGPointMake(x,y) using:job.control pointing:^CGWindowID(CGPoint point) {
                return [job.panel pointAt:CGRectMake(point.x-7,point.y-7,14,14)];
            }];
            if (!data || data.length > 4500000 || !live(caller) || !job.control.live) return NULL;
            [job.panel progress:@"Checking the total" text:@"Pointer released · Esc to interrupt"];
            return json(@{@"png":[data base64EncodedStringWithOptions:0]});
        }
        return NULL;
    }
}

bool rv_confirm(void *ctx, uint32_t x, uint32_t y, const char *line, const char *amount, bool *quote) {
    @autoreleasepool {
        RVWork *job = (__bridge RVWork *)ctx;
        if (@available(macOS 14.0,*)) {
            return job.control.live && [job.chart confirm:@(amount) inLine:@(line) at:CGPointMake(x,y) quote:quote];
        }
        return false;
    }
}

void rv_unclear(void *ctx, const char *png, RVLive live, void *caller) {
    @autoreleasepool {
        RVWork *job = (__bridge RVWork *)ctx;
        if (!job.control.live || !live(caller)) return;
        NSData *image = [[NSData alloc] initWithBase64EncodedString:[NSString stringWithUTF8String:png] options:0];
        [job.panel close];
        job.panel.content.kicker = @"needs a check";
        [job.panel ask:@"Which figure did you mean?" text:@"I couldn’t verify the figure in this tooltip. No draft was started. Tell me the series and period in the conversation."
              preview:image buttons:@[@"Back to chat"] while:^BOOL {return job.control.live && live(caller);}];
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

// Only the proposed changes in the current conversation can reach here.
// No screenshot, hover, form submission or arbitrary typing.
char *rv_form_select(void *ctx, const char *proposal, RVLive live, void *caller) {
    @autoreleasepool {
        RVWork *job = (__bridge RVWork *)ctx;
        BOOL (^check)(void) = ^BOOL { return job.control.live && live(caller); };
        if (!proposal || !check()) return NULL;
        NSDictionary *edit = [NSJSONSerialization JSONObjectWithData:
            [NSData dataWithBytes:proposal length:strlen(proposal)] options:0 error:nil];
        if (!edit) return NULL;
        NSInteger response = [job.panel ask:@"Choose the record" text:
            @"Bring Safari or Chrome forward. Drag around the fields and their heading if there is one. RichOS checks the fields on this Mac. No picture is taken."
            preview:nil buttons:@[@"Select area",@"Cancel"] while:check];
        if (response != 1 || ![job.panel selectArea:check]) return NULL;
        [job.panel progress:@"Checking the selected fields" text:@"Only on this Mac · Esc to interrupt"];
        job.target = [RVSelection bind:job.panel.region owner:job.panel.pid live:job.control];
        if (!job.target || !check()) {
            fprintf(stderr,"[richvision] form window unavailable before review\n");
            return NULL;
        }
        job.form = [RVForm bind:job.target proposal:edit panel:job.panel live:check];
        if (!job.form || !check()) return NULL;
        // A no-op has no native approval card. Show the same record row
        // in the local receipt. Never return old field values.
        return json(@[@(job.form.editMask), job.form.editMask ? @"" : (job.form.recordRow ?: @"")]);
    }
}

int rv_form_review(void *ctx, RVLive live, void *caller) {
    @autoreleasepool {
        RVWork *job = (__bridge RVWork *)ctx;
        BOOL (^check)(void) = ^BOOL { return job.control.live && live(caller); };
        int count = __builtin_popcount(job.form.editMask);
        if (!count || !check()) return -1;
        RVCard *card = job.panel.content;
        card.kicker = count==1 ? @"will change one field" :
            [NSString stringWithFormat:@"will change %d fields",count];
        NSMutableArray *rows = [@[@[@"Company",card.company],@[@"Where",source(job)]] mutableCopy];
        if (job.form.recordRow) [rows addObject:@[@"Record",job.form.recordRow]];
        [rows addObject:@[@"Goes to",@"This website · no picture shared"]];
        card.rows = rows;
        card.fields = job.form.rows;
        card.foot = @"For a draft only, choose Keep in RichOS. Esc interrupts. Press twice within one second to stop everything.";
        NSInteger choice = [job.panel ask:@"This page may save these changes immediately."
            text:@"Allow once approves every change shown here, including immediate saving. I won’t press Save or Submit."
            preview:nil buttons:@[@"Allow once",@"Keep in RichOS",@"Change",@"Cancel"] while:check];
        if (choice == 1 && job.control.readyForEntry && check()) {
            [job.panel progress:@"Filling the form" text:@"Esc to interrupt"];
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
