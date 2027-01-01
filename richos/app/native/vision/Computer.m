#import "Computer.h"
#import "Allow.h"
#import "Recipients.h"
#import "Ax.h"
#import <ApplicationServices/ApplicationServices.h>
#import <unistd.h>

// Only the approved foreground window is sampled. No desktop, clipboard,
// browser debugging port, provider credential or second model connection.
static BOOL secure(id item) {
    return [attr(item,kAXSubroleAttribute) isEqual:@"AXSecureTextField"] ||
        [attr(item,CFSTR("AXProtectedContent")) boolValue];
}

static id activeWindow(id app) {
    id window=attr(app,kAXFocusedWindowAttribute);
    if (window && !CGRectIsEmpty(frameOf(window)) && ![attr(window,kAXRoleAttribute) isEqual:@"AXMenu"]) return window;
    return attr(app,kAXMainWindowAttribute);
}

static NSArray *windowsOf(id app) {
    NSMutableArray *list=[NSMutableArray array];
    for (id window in attr(app,kAXWindowsAttribute))
        if ([attr(window,kAXRoleAttribute) isEqual:@"AXWindow"]) [list addObject:window];
    return list;
}

// The windows macOS itself knows of an app, front to back. Accessibility can
// leave out those of an app that is out of sight.
static NSArray<NSDictionary *> *numbered(pid_t pid, BOOL shown) {
    NSArray *all=CFBridgingRelease(CGWindowListCopyWindowInfo(shown ? kCGWindowListOptionOnScreenOnly : kCGWindowListOptionAll,kCGNullWindowID));
    return [all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *window, NSDictionary *names) {
        (void)names;
        return [window[(id)kCGWindowOwnerPID] intValue]==pid && ![window[(id)kCGWindowLayer] intValue];
    }]];
}

// Bring only the front window of an app forward. An app can refuse to give way
// when another one asks to be activated from behind it, as RichOS is during a
// job. This call is older and does not ask.
static void frontWindowOnly(NSRunningApplication *app) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    ProcessSerialNumber number;
    if (GetProcessForPID(app.processIdentifier,&number) ||
        SetFrontProcessWithOptions(&number,kSetFrontProcessFrontWindowOnly)) [app activateWithOptions:0];
#pragma clang diagnostic pop
}

// The command an app puts on Command-N, whatever its language calls it. In a
// browser the one with Shift opens a private window.
static id newItem(id app, NSString *letter, int modifiers) {
    for (id menu in attr(attr(app,kAXMenuBarAttribute),kAXChildrenAttribute))
        for (id list in attr(menu,kAXChildrenAttribute))
            for (id item in attr(list,kAXChildrenAttribute)) {
                id key=attr(item,kAXMenuItemCmdCharAttribute);
                if ([key isKindOfClass:NSString.class] && [[key uppercaseString] isEqual:letter] &&
                    [attr(item,kAXMenuItemCmdModifiersAttribute) intValue]==modifiers) return item;
            }
    return nil;
}

// Everything below ROOT the time allows. VISIT says whether to look into an item too.
static void walk(id root, BOOL (^visit)(id item, NSString *role)) {
    NSMutableArray *line=[NSMutableArray arrayWithObject:root];
    double until=NSProcessInfo.processInfo.systemUptime+.5;
    for (NSUInteger i=0;i<line.count && i<800 && NSProcessInfo.processInfo.systemUptime<until;i++)
        if (!i || visit(line[i],attr(line[i],kAXRoleAttribute) ?: @"")) [line addObjectsFromArray:attr(line[i],kAXChildrenAttribute) ?: @[]];
}

static BOOL allowedURL(NSURL *url) {
    return [url.scheme.lowercaseString isEqual:@"https"] && url.host.length &&
        !url.user && !url.password && (!url.port || url.port.integerValue==443);
}

static NSArray *note(NSString *text) {
    return @[@{@"type":@"text",@"text":text}];
}

static NSString *jsonText(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

static NSURL *findApplication(NSString *name) {
    if (!name.length || name.length>128 || [name hasPrefix:@"."] ||
        [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/:\\"]].location!=NSNotFound ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return nil;
    NSWorkspace *ws = NSWorkspace.sharedWorkspace;
    if ([name caseInsensitiveCompare:@"Default browser"]==NSOrderedSame)
        return [ws URLForApplicationToOpenURL:[NSURL URLWithString:@"https://example.org/"]];
    NSString *key=name.lowercaseString;
    if ([key isEqual:@"finder"]) return [ws URLForApplicationWithBundleIdentifier:@"com.apple.finder"];
    NSString *alias=@{@"chrome":@"Google Chrome",@"vs code":@"Visual Studio Code",@"zoom":@"zoom.us",
        @"word":@"Microsoft Word",@"excel":@"Microsoft Excel",@"powerpoint":@"Microsoft PowerPoint",
        @"outlook":@"Microsoft Outlook",@"teams":@"Microsoft Teams"}[key];
    NSString *full=alias ?: name;
    NSArray *roots=@[@"/System/Applications",@"/Applications",@"/System/Applications/Utilities",
                     [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]];
    NSFileManager *files=NSFileManager.defaultManager;
    for (NSString *base in roots) {
        NSString *path=[[base stringByAppendingPathComponent:full] stringByAppendingPathExtension:@"app"];
        if ([files fileExistsAtPath:path]) return [NSURL fileURLWithPath:path isDirectory:YES];
    }
    // Prefer an exact name. A fragment must identify just one app.
    NSMutableSet *exact=[NSMutableSet set], *words=[NSMutableSet set], *partial=[NSMutableSet set];
    for (NSString *base in roots) {
        for (NSString *file in [files contentsOfDirectoryAtPath:base error:nil]) {
            if (![file.pathExtension isEqual:@"app"] || [file hasPrefix:@"."]) continue;
            NSURL *url=[NSURL fileURLWithPath:[base stringByAppendingPathComponent:file] isDirectory:YES];
            NSBundle *app=[NSBundle bundleWithURL:url];
            if (!app.bundleIdentifier) continue;
            for (NSString *label in @[file.stringByDeletingPathExtension,
                   [app objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: @"",
                   [app objectForInfoDictionaryKey:@"CFBundleName"] ?: @""]) {
                if (![label isKindOfClass:NSString.class]) continue;
                if ([label caseInsensitiveCompare:name]==NSOrderedSame) [exact addObject:url];
                else if ([[label.lowercaseString componentsSeparatedByCharactersInSet:
                           NSCharacterSet.alphanumericCharacterSet.invertedSet] containsObject:key]) [words addObject:url];
                else if (!alias && key.length>=3 && [label localizedCaseInsensitiveContainsString:name]) [partial addObject:url];
            }
        }
    }
    NSSet *matches=exact.count ? exact : (words.count ? words : partial);
    return matches.count==1 ? matches.anyObject : nil;
}

static BOOL chatApp(NSString *bundle) {
    return [@[@"com.apple.mobilesms",@"com.apple.ichat",@"com.tinyspeck.slackmacgap",
           @"net.whatsapp.whatsapp",@"net.whatsapp.whatsappsmb",@"com.microsoft.teams",
           @"com.microsoft.teams2",@"ru.keepcoder.telegram",@"com.tdesktop.telegram",
           @"us.zoom.xos",@"org.whispersystems.signal-desktop",@"com.hnc.discord",@"com.discord.discord",
           @"com.facebook.archon",@"com.facebook.archon.developerid"]
            containsObject:bundle.lowercaseString];
}

static BOOL prohibited(NSString *bundle) {
    if (!bundle.length || [bundle isEqual:NSBundle.mainBundle.bundleIdentifier]) return YES;
    return [@[@"com.apple.Terminal",@"com.googlecode.iterm2",@"com.apple.ScriptEditor2",
            @"com.apple.Automator",@"com.apple.shortcuts",@"com.apple.systempreferences",
            @"com.apple.Passwords",@"com.apple.keychainaccess",@"com.agilebits.onepassword7",
            @"com.1password.1password",@"com.bitwarden.desktop",@"com.apple.SecurityAgent"] containsObject:bundle];
}

// Inspect visible labels only. The screenshot remains authoritative when controls are absent.
// WHOLE says whether SECONDS were enough. What was read until then is always the
// same first part.
static NSArray *labels(id root, CGRect region, double scale, double seconds, BOOL *whole) {
    NSMutableArray *stack = [NSMutableArray arrayWithObject:root], *out = [NSMutableArray array];
    double until = NSProcessInfo.processInfo.systemUptime + seconds;
    if (whole) *whole = YES;
    for (int i=0; stack.count && i<500 && out.count<64; i++) {
        if (NSProcessInfo.processInfo.systemUptime >= until) {
            if (whole) *whole = NO;
            break;
        }
        id el = stack.lastObject;
        [stack removeLastObject];
        NSString *role = attr(el,kAXRoleAttribute);
        if (!role || [role isEqual:@"AXToolbar"] || [role isEqual:@"AXMenuBar"]) continue;
        CGRect rect = frameOf(el);
        if (!CGRectIsEmpty(rect) && !CGRectIntersectsRect(rect,region)) continue;
        if (secure(el)) return nil;
        if ([@[@"AXButton",@"AXLink",@"AXStaticText",@"AXTextField",@"AXTextArea",@"AXCheckBox",
               @"AXRadioButton",@"AXPopUpButton"] containsObject:role] && CGRectContainsRect(region,rect)) {
            id text = attr(el,kAXTitleAttribute) ?: attr(el,kAXDescriptionAttribute);
            if (![text isKindOfClass:NSString.class] || ![text length]) text = attr(el,kAXValueAttribute);
            if ([text isKindOfClass:NSString.class] && [text length]) {
                [out addObject:@[role,@(lround((CGRectGetMidX(rect)-region.origin.x)*scale)),
                    @(lround((CGRectGetMidY(rect)-region.origin.y)*scale)),
                    [text substringToIndex:MIN((NSUInteger)180,[text length])]]];
            }
        }
        NSArray *children = attr(el,kAXChildrenAttribute);
        for (id child in children.reverseObjectEnumerator) {
            if (stack.count>=500) break;
            [stack addObject:child];
        }
    }
    return out;
}

// A committed address can be a link, button or static label. Search
// independently of the short hint list. Exclude unrelated inbox rows
// and dialogs. Require the same visible element after the decision.
static id destination(id window, CGRect region, NSString *target, CGPoint point, BOOL mail) {
    NSMutableArray *stack=[NSMutableArray arrayWithObject:window];
    double end=NSProcessInfo.processInfo.systemUptime+1.;
    for (int i=0;stack.count && i<1500 && NSProcessInfo.processInfo.systemUptime<end;i++) {
        id item=stack.lastObject;
        [stack removeLastObject];
        NSString *role=attr(item,kAXRoleAttribute);
        if (!role || [role isEqual:@"AXToolbar"] || [role isEqual:@"AXMenuBar"]) continue;
        CGRect frame=frameOf(item);
        if (!CGRectIsEmpty(frame) && !CGRectIntersectsRect(region,frame)) continue;
        if (secure(item)) return nil;
        if (!CGRectIsEmpty(frame)) {
            if (!CGRectContainsPoint(frame,point) &&
                ([role isEqual:@"AXSheet"] || [role isEqual:@"AXDialog"] ||
                 (mail && [role isEqual:@"AXRow"]))) continue;
            if (CGRectContainsRect(region,frame) &&
                ([target isEqual:attr(item,kAXValueAttribute)] ||
                 [target isEqual:attr(item,kAXTitleAttribute)] ||
                 [target isEqual:attr(item,kAXDescriptionAttribute)])) return item;
        }
        for (id child in attr(item,kAXChildrenAttribute)) {
            if (stack.count>=1500) break;
            [stack addObject:child];
        }
    }
    return nil;
}

@implementation RVComputer {
    NSDictionary<NSString *, NSURL *> *_apps;
    NSSet<NSString *> *_newIn;
    // Every window an app had when the job first came to it is the person's.
    // A picture is only taken of one the job opened or the person meant.
    NSMutableDictionary<NSNumber *, NSSet<NSNumber *> *> *_before;
    NSMutableArray *_ours, *_chosen, *_recent;
    // Browsers the person wants a private window in, and those windows.
    NSMutableSet<NSURL *> *_privateIn;
    NSMutableArray *_private;
    NSMutableDictionary<NSNumber *, NSArray<NSString *> *> *_privateWords;
    // Windows a hidden app would have shown, put aside until the job ends.
    NSMutableArray *_aside;
    NSRunningApplication *_choosing;
    NSSet<NSNumber *> *_visible;
    NSArray *_otherWindows;
    NSRunningApplication *_owner;
    id _app, _window, _focus;
    BOOL _web, _chromium;
    CGRect _box, _region;
    CGWindowID _windowID;
    NSUInteger _frame;
    double _scale;
    RVControl *_control;
    id _activity;
    NSInteger _copied;
    NSMutableArray<NSDictionary *> *_remaining;
    NSArray *_controls;
    BOOL _allControls;
    pid_t _effectApp;
    NSString *_recipientRole;
    CGRect _recipientArea;
    NSString *_kind;
    NSBitmapImageRep *_image;
    BOOL _covered, _protected;
    NSString *_unavailable, *_refusal, *_hit;
    id _hitItem;
    // The entries of the person's list that are used up, and the one this press uses.
    NSMutableSet<NSNumber *> *_used;
    // What the job typed into each field that was empty before it. NSNull when it was not.
    NSMapTable *_wrote;
    NSMutableArray<NSMutableDictionary *> *_record;
    BOOL _dropped;
    // Allowed for a time or always when the job began. It stays so to its end.
    BOOL _free;
    NSUInteger _typed;
    double _acted;
}

// Every input so far, kept on this Mac. If the job ends without a receipt,
// Rich can say what was done and what stands in the last field.
- (NSMutableDictionary *)did:(NSString *)what to:(NSString *)name {
    _acted=NSProcessInfo.processInfo.systemUptime;
    if (!_record) _record=[NSMutableArray array];
    if (_record.count==200) { [_record removeObjectAtIndex:0]; _dropped=YES; }
    NSMutableDictionary *entry=[@{@"did":what,@"app":_owner.localizedName ?: @""} mutableCopy];
    if (name.length) entry[@"on"]=name;
    [_record addObject:entry];
    return entry;
}
- (NSDictionary *)record {
    return @{@"steps":_record ?: @[],@"complete":_dropped ? @NO : @YES};
}

- (void)dealloc {
    [self giveBack];
    if (_activity) [NSProcessInfo.processInfo endActivity:_activity];
}

- (void)pause {
    if (_activity) [NSProcessInfo.processInfo endActivity:_activity];
    _activity=nil;
    _image=nil;
    _controls=nil;
    _remaining=nil;
    _copied=0;
    _acted=0;
    _frame++;
}
- (void)keepAwake {
    // What is there when the person hands the Mac back is theirs, unless the
    // job had it already.
    for (NSNumber *pid in _before.allKeys)
        _before[pid]=[NSSet setWithArray:[numbered(pid.intValue,NO) valueForKey:(id)kCGWindowNumber]];
    if (!_activity) _activity=[NSProcessInfo.processInfo beginActivityWithOptions:
        NSActivityUserInitiated | NSActivityIdleDisplaySleepDisabled reason:@"RichVision is using the Mac"];
}

// In which apps the job starts something new and in which browsers only in private.
- (void)windowsFor:(NSDictionary *)request {
    _newIn=[NSSet setWithArray:request[@"new_window_in"] ?: @[]];
    for (NSString *name in request[@"private_window_in"]) {
        NSURL *url=findApplication(name).URLByResolvingSymlinksInPath;
        if (url) [self keepPrivate:url];
    }
}

- (BOOL)approve:(NSDictionary *)request panel:(RVPanel *)panel task:(NSString *)task current:(BOOL (^)(void))current {
    BOOL extra=_apps!=nil;
    NSMutableDictionary *apps = extra ? _apps.mutableCopy : [NSMutableDictionary dictionary];
    NSMutableArray *display = [NSMutableArray array];
    for (NSString *name in request[@"apps"]) {
        NSURL *url = findApplication(name).URLByResolvingSymlinksInPath;
        if (!url || prohibited([NSBundle bundleWithURL:url].bundleIdentifier)) {
            _unavailable=name;
            return NO;
        }
        apps[name]=url;
        [display addObject:url.lastPathComponent.stringByDeletingPathExtension];
    }
    _control=panel.control;
    // No card for a job that begins now, nor for another app it needs later.
    if (!extra) _free=RVAllow.given;
    if (!(extra && _free) && ![_control prepareComputer]) return NO;
    // Enumerating windows alone does not prompt on macOS 15. Exercise
    // the capture path on RichOS itself before the user hands over input,
    // while the card is read. macOS can hold this for a second or more.
    // Neither another app's pixels nor a model response are needed here.
    if (!extra) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        for (SCWindow *window in rvSources().windows) {
            if (window.owningApplication.processID!=getpid() || window.windowLayer!=0) continue;
            SCContentFilter *own=[[SCContentFilter alloc] initWithDesktopIndependentWindow:window];
            (void)rvCaptureAtScale(own,CGRectMake(0,0,2,2),YES,1);
            break;
        }
    });
    if (_free) {
        if (!current() || (!extra && ![_control goAhead])) return NO;
        [self keepAwake];
        _apps=apps.copy;
        if (!extra) {
            [self windowsFor:request];
            [panel working];
        }
        return YES;
    }
    RVCard *card=panel.content;
    card.kicker=nil;
    BOOL explain=![NSUserDefaults.standardUserDefaults boolForKey:@"RichVisionDisclosureShown"];
    card.rows=@[@[@"Company",card.company],@[@"The job",task],@[extra ? @"Also allow" : @"Apps",[display componentsJoinedByString:@", "]],
        @[@"Goes to",explain ? @"Anthropic · pictures and text from windows, tabs and menus in these apps. The written result stays in chat. Edits may autosave." : @"Anthropic · pictures and text from these apps"]];
    NSString *may=extra ? @"I can read, type and save, including requested window pictures in Pictures/RichVision. I’ll ask before sending, paying or irreversible changes. You handle sign-in. " :
        @"I can read, type and save, including requested window pictures in Pictures/RichVision. For a time or always also covers other apps and sending email you told me to send. I’ll always ask before other messages, paying or irreversible changes. You handle sign-in. ";
    card.foot=[may stringByAppendingString:@"Move the pointer or press Esc to interrupt. Press Esc twice within one second to stop everything."];
    panel.sharedFoot=[may stringByAppendingString:@"You can stop me from here."];
    panel.authorizing=extra;
    panel.shared=extra ? @"app" : @"first";
    NSInteger reply=extra ? [panel ask:@"Let Rich use this app too?" text:@"Move the mouse or press Esc to take it back."
        preview:nil buttons:@[@"Allow once",@"Cancel"] while:current] :
        [panel askWays:@"Let Rich use your Mac for this job?" while:current];
    panel.shared=panel.sharedFoot=nil;
    panel.authorizing=NO;
    if (reply<1 || (extra && reply!=1) || !current() || ![_control beginComputer]) return NO;
    _free=reply>1;
    if (explain) [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"RichVisionDisclosureShown"];
    [self keepAwake];
    _apps=apps.copy;
    if (!extra) [self windowsFor:request];
    // Launching an application can resize the Dock. Each action already
    // rechecks the frame, geometry and recipient, including after a move.
    card.rows=nil;
    card.foot=nil;
    [panel working];
    return YES;
}

// The entry of what the person asked to be sent that this email is: it goes to
// exactly those, each in the field they were meant for, the job wrote all of it and nobody has got it yet. FIELDS are the
// ones it wrote. nil when a card has to ask, also when any of that cannot be read. The
// list came with the job from Rich.
- (NSDictionary *)askedFor:(NSDictionary *)step fields:(NSArray **)fields {
    if (!_free || !self.stillAsked || ![@[@"mail",@"send"] containsObject:step[@"kind"]] || ![step[@"asked"] isKindOfClass:NSArray.class]) return nil;
    // A chat shows a name, not who is in it. A group can carry anyone's.
    if (chatApp(_owner.bundleIdentifier)) return nil;
    NSDictionary *to=nil;
    for (NSDictionary *one in step[@"asked"]) {
        if (!one[@"id"] || [_used containsObject:one[@"id"]] || !self.stillAsked(one[@"id"])) continue;
        if (!to) to=rvRecipients(_window,_hitItem);
        if (!rvExactly(to,[step[@"effects"] firstObject][@"target"],one)) continue;
        NSArray *mine=rvWritten(_window,_hitItem,_wrote);
        if (fields) *fields=mine;
        return mine ? one : nil;
    }
    return nil;
}

// Called before the first letters go into a field.
- (void)writesIn:(id)field {
    if (!field) return;
    if (!_wrote) _wrote=[NSMapTable strongToStrongObjectsMapTable];
    NSString *words=rvWords(field), *mine=[_wrote objectForKey:field];
    if (words && rvSame(words,@"")) [_wrote setObject:@"" forKey:field];
    else if (!words || ![mine isKindOfClass:NSString.class] || !rvSame(words,mine)) [_wrote setObject:NSNull.null forKey:field];
}

// Apple Mail holds a message back for ten seconds, so that it can be undone, and only
// then hears from its server. If that refuses it, the window comes back.
static double settle=14;

// Whether the message was seen to go: its window is gone or the fields it was written
// in are gone, empty or hold the next one. Read twice, because a slow app can leave a question open. A
// window that comes right after it, beside those that were THERE, is the program's word
// that something is wrong.
- (BOOL)wentOut:(NSArray *)fields there:(NSSet *)there current:(BOOL (^)(void))current {
    BOOL (^gone)(id)=^BOOL(id item) {
        CFTypeRef role=NULL;
        AXError error=AXUIElementCopyAttributeValue((__bridge AXUIElementRef)item,kAXRoleAttribute,&role);
        if (role) CFRelease(role);
        return error==kAXErrorInvalidUIElement;
    };
    int seen=0;
    BOOL closed=NO;
    double begun=NSProcessInfo.processInfo.systemUptime, since=begun, now=begun;
    for (;current() && now<begun+(closed ? settle+4 : 8);usleep(200000),now=NSProcessInfo.processInfo.systemUptime) {
        BOOL left=NO, away=gone(_window);
        if (!away) for (id field in fields) {
            if (gone(field)) continue;
            NSString *words=attr(field,kAXRoleAttribute) ? rvWords(field) : nil;
            if (!words || rvSame(words,[_wrote objectForKey:field])) left=YES;
        }
        NSSet *shown=[self shown];
        BOOL back=[shown containsObject:@(_windowID)];
        if ((seen && ![shown isSubsetOfSet:there]) || (closed && back)) return NO;
        if (away && !back) closed=YES;
        if (left || !seen) since=now;
        seen=left ? 0 : seen+1;
        if (seen>1 && now-since>=(closed ? settle : .2)) return YES;
    }
    return NO;
}
- (NSSet *)shown {
    return [NSSet setWithArray:[numbered(_owner.processIdentifier,YES) valueForKey:(id)kCGWindowNumber]];
}

// Approve an explicit ordered list once. Each verified target consumes
// the next item before dispatch. A change cannot spend a different item.
- (BOOL)confirm:(NSArray<NSDictionary *> *)effects kind:(NSString *)kind
          panel:(RVPanel *)panel current:(BOOL (^)(void))current {
    // The draft or order is the preview. The button alone cannot tell a
    // person what will be sent. Include the details as accessible text.
    NSData *preview=[_image representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@.8}];
    if (!preview || ![_control pauseForApproval]) return NO;
    RVCard *card=panel.content;
    BOOL batch=effects.count>1;
    NSDictionary *choices=@{
        @"mail":@[batch ? @"Send these emails?" : @"Send this email?",@"Send"],
        @"send":@[batch ? @"Send these items?" : @"Send this item?",@"Send"],
        @"pay":@[batch ? @"Make these payments?" : @"Make this payment?",@"Pay"],
        @"buy":@[batch ? @"Place these orders?" : @"Place this order?",@"Buy"],
        @"delete":@[batch ? @"Delete these items permanently?" : @"Delete this permanently?",@"Delete"]
    };
    NSArray *choice=choices[kind] ?: @[batch ? @"Allow these actions?" : @"Allow this action?",@"Allow once"];
    NSMutableArray *rows=[NSMutableArray arrayWithObjects:@[@"Company",card.company],
        @[@"App",_owner.localizedName ?: @""],nil];
    for (NSDictionary *effect in effects)
        [rows addObject:@[[kind isEqual:@"mail"] ? @"Email" : @"Action",
            [NSString stringWithFormat:@"%@\n%@",effect[@"target"],effect[@"details"]]]];
    card.rows=rows;
    card.foot=batch ? @"This approves all listed actions. Rich checks each one before acting." : @"Cancel skips this action.";
    panel.authorizing=YES;
    panel.shared=@"second";
    NSInteger reply=[panel ask:choice[0] text:@"" preview:preview buttons:@[choice[1],@"Cancel"] while:current];
    panel.shared=nil;
    panel.authorizing=NO;
    if (reply!=1 || !current() || ![_control beginComputer]) return NO;
    card.rows=nil;
    card.foot=nil;
    [panel working];
    return YES;
}

// An app that was out of sight for a while answers slowly. No answer must not
// read as no window.
- (id)elementFor:(NSRunningApplication *)app {
    id element=CFBridgingRelease(AXUIElementCreateApplication(app.processIdentifier));
    if (element) AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)element,3);
    return element;
}

// A hidden app shows every window it has at once. The person's wait in the Dock
// and are as they were when the job ends.
- (void)setAside:(NSRunningApplication *)app except:(id)kept {
    if (!_aside) _aside=[NSMutableArray array];
    for (id window in windowsOf([self elementFor:app])) {
        if ([window isEqual:kept] || [attr(window,kAXMinimizedAttribute) boolValue]) continue;
        [_aside addObject:@[app,window]];
        AXUIElementSetAttributeValue((__bridge AXUIElementRef)window,kAXMinimizedAttribute,kCFBooleanTrue);
    }
}

- (void)giveBack {
    NSArray *aside=_aside;
    _aside=nil;
    NSRunningApplication *front=NSWorkspace.sharedWorkspace.frontmostApplication;
    NSMutableArray *apps=[NSMutableArray array];
    for (NSArray *pair in aside) {
        if ([pair[0] isTerminated]) continue;
        AXUIElementSetAttributeValue((__bridge AXUIElementRef)pair[1],kAXMinimizedAttribute,kCFBooleanFalse);
        for (int i=0;i<20 && [attr(pair[1],kAXMinimizedAttribute) boolValue];i++) usleep(50000);
        // Put aside while the app was hidden, it is shown again only when asked for.
        AXUIElementPerformAction((__bridge AXUIElementRef)pair[1],kAXRaiseAction);
        if (![apps containsObject:pair[0]]) [apps addObject:pair[0]];
    }
    for (NSRunningApplication *app in apps) {
        // Hidden again unless the result of the job is there to be seen.
        id result=[self jobWindowIn:app own:YES];
        if (result) AXUIElementPerformAction((__bridge AXUIElementRef)result,kAXRaiseAction);
        else {
            [app hide];
            for (int i=0;i<20 && numbered(app.processIdentifier,YES).count;i++) usleep(50000);
            if ([app isEqual:front]) front=nil;
        }
    }
    if (!apps.count) return;
    if (!front) {
        // What is on the screen now has to take the keyboard.
        for (NSDictionary *shown in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,kCGNullWindowID))) {
            if ([shown[(id)kCGWindowLayer] intValue]) continue;
            front=[NSRunningApplication runningApplicationWithProcessIdentifier:[shown[(id)kCGWindowOwnerPID] intValue]];
            if (front.activationPolicy==NSApplicationActivationPolicyRegular) break;
            front=nil;
        }
    }
    if (front) frontWindowOnly(front);
}

// Only this window comes forward. The others of the same app stay where they are.
- (BOOL)bring:(id)window of:(NSRunningApplication *)app current:(BOOL (^)(void))current {
    if (![_control ready:current]) return NO;
    id element=[self elementFor:app];
    if (app.hidden) [self setAside:app except:window];
    if ([attr(window,kAXMinimizedAttribute) boolValue])
        AXUIElementSetAttributeValue((__bridge AXUIElementRef)window,kAXMinimizedAttribute,kCFBooleanFalse);
    if (![_control ready:current]) return NO;
    AXUIElementPerformAction((__bridge AXUIElementRef)window,kAXRaiseAction);
    AXUIElementSetAttributeValue((__bridge AXUIElementRef)window,kAXMainAttribute,kCFBooleanTrue);
    if (![_control ready:current]) return NO;
    frontWindowOnly(app);
    double start=NSProcessInfo.processInfo.systemUptime;
    while (current() && !app.terminated && NSProcessInfo.processInfo.systemUptime-start<8) {
        if (app.active && [window isEqual:activeWindow(element)]) return YES;
        usleep(50000);
    }
    return NO;
}

// Remember what was there before the job. Once for each app.
- (NSSet<NSNumber *> *)beforeIn:(NSRunningApplication *)app {
    if (!_before) {
        _before=[NSMutableDictionary dictionary];
        _ours=[NSMutableArray array];
        _chosen=[NSMutableArray array];
    }
    NSNumber *pid=@(app.processIdentifier);
    if (!_before[pid]) _before[pid]=[NSSet setWithArray:[numbered(app.processIdentifier,NO) valueForKey:(id)kCGWindowNumber]];
    return _before[pid];
}

// The number of the window in front of an app, or 0 while that is not certain.
- (CGWindowID)numberOf:(id)window in:(NSRunningApplication *)app {
    CGRect frame=frameOf(window), box=CGRectZero;
    for (NSDictionary *shown in numbered(app.processIdentifier,YES))
        if (CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)shown[(id)kCGWindowBounds],&box) &&
            CGRectEqualToRect(box,frame)) return [shown[(id)kCGWindowNumber] unsignedIntValue];
    return 0;
}

// From now on this job uses only private windows of this browser.
- (void)keepPrivate:(NSURL *)application {
    if (!_privateIn) { _privateIn=[NSMutableSet set]; _private=[NSMutableArray array]; }
    [_privateIn addObject:application];
}
- (BOOL)isPrivate:(NSRunningApplication *)app {
    NSURL *url=app.bundleURL.URLByResolvingSymlinksInPath;
    return url && [_privateIn containsObject:url];
}
- (BOOL)isBrowser:(NSRunningApplication *)app {
    return [@[@"com.google.Chrome",@"com.brave.Browser",@"com.microsoft.edgemac",@"company.thebrowser.Browser",@"com.vivaldi.Vivaldi",
              @"com.apple.Safari",@"org.mozilla.firefox"] containsObject:app.bundleIdentifier] ||
        [app.bundleURL isEqual:[NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:[NSURL URLWithString:@"https://example.org/"]]];
}

// Whether WINDOW is a private one, by the browser's own sign. What a page calls itself never
// counts. In whatever language the sign has a word that only the app's command for a
// private window has. Read in the test guest on macOS 15.7:
// Safari     "Recipes, Private Browsing", address field "smart search field in a private window"
// Chrome     "Recipes - Google Chrome (Incognito)", in German "(anonym)" beside a button "Inkognito"
// Edge       "Recipes - Microsoft Edge (InPrivate)"    Brave "Recipes - Brave (Private)"
// Firefox    "Recipes — Private Browsing"
// An ordinary Safari or Firefox window has nothing but the page's title, so without a page
// to compare it with a title proves nothing, except in a window the job has JUST opened.
- (BOOL)showsPrivate:(id)window of:(NSRunningApplication *)app just:(BOOL)just {
    NSString *title=attr(window,kAXTitleAttribute);
    if (![title isKindOfClass:NSString.class]) return NO;
    NSArray *words=[self privateWords:app];
    BOOL (^says)(id)=^BOOL(id text) {
        if ([text isKindOfClass:NSString.class]) for (NSString *part in words) if ([text localizedCaseInsensitiveContainsString:part]) return YES;
        return NO;
    };
    BOOL (^bracket)(NSString *)=^BOOL(NSString *text) { return [text hasSuffix:@")"] || [text hasSuffix:@"\uff09"]; };
    if (!says(title) && !bracket(title)) return NO;
    BOOL safari=[app.bundleIdentifier isEqual:@"com.apple.Safari"];
    // These always end the title with their own name.
    BOOL named=[@[@"com.google.Chrome",@"com.brave.Browser",@"com.microsoft.edgemac"] containsObject:app.bundleIdentifier];
    if (just && !safari && !named) return says(title);
    __block BOOL bar=NO;
    __block NSString *page=@"";
    walk(window,^BOOL(id item, NSString *role) {
        if ([role isEqual:@"AXWebArea"]) {
            for (id name in @[attr(item,kAXTitleAttribute) ?: @"",attr(item,kAXDescriptionAttribute) ?: @""]) {
                if (![name isKindOfClass:NSString.class] || [name length]<=page.length || ![title hasPrefix:name]) continue;
                NSString *rest=[[title substringFromIndex:[name length]] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if (!rest.length || ![NSCharacterSet.alphanumericCharacterSet characterIsMember:[rest characterAtIndex:0]]) page=name;
            }
            return NO;
        }
        if (![role isEqual:@"AXToolbar"]) return YES;
        walk(item,^BOOL(id part, NSString *kind) {
            BOOL field=[kind isEqual:@"AXTextField"];
            if (field==safari && ![kind isEqual:@"AXRadioButton"] && says(safari ? attr(part,kAXDescriptionAttribute) : nameOf(part))) bar=YES;
            return YES;
        });
        return NO;
    });
    if (safari) return bar;
    NSRange dash=[title rangeOfString:@" - " options:NSBackwardsSearch];
    NSString *own=page.length ? [title substringFromIndex:page.length] : named && dash.length ? [title substringFromIndex:NSMaxRange(dash)] : @"";
    return says(own) || (bracket(own) && bar);
}
- (NSArray<NSString *> *)privateWords:(NSRunningApplication *)app {
    if (!_privateWords) _privateWords=[NSMutableDictionary dictionary];
    NSNumber *pid=@(app.processIdentifier);
    if (_privateWords[pid]) return _privateWords[pid];
    id element=[self elementFor:app];
    id command=attr(newItem(element,[app.bundleIdentifier isEqual:@"org.mozilla.firefox"] ? @"P" : @"N",kAXMenuItemModifierShift),kAXTitleAttribute);
    id plain=attr(newItem(element,@"N",0),kAXTitleAttribute);
    if (![command isKindOfClass:NSString.class] || ![plain isKindOfClass:NSString.class]) return nil;
    NSMutableArray *parts=[NSMutableArray array];
    for (NSString *word in [command componentsSeparatedByCharactersInSet:NSCharacterSet.letterCharacterSet.invertedSet]) {
        // Chinese and Japanese say in two characters what takes others five letters.
        NSUInteger n=word.length && [word characterAtIndex:0]>=0x3000 ? 2 : 5;
        for (NSUInteger i=0;i+n<=word.length;i++) {
            NSString *part=[word substringWithRange:NSMakeRange(i,n)];
            if (![plain localizedCaseInsensitiveContainsString:part]) [parts addObject:part];
        }
    }
    return _privateWords[pid]=parts;
}

// Whether the job hears of WINDOW. One that works in private hears of private windows
// only, and of an ordinary one it was in for the person before that.
- (BOOL)offers:(id)window of:(NSRunningApplication *)app {
    return ![self isPrivate:app] || [_private containsObject:window] || [_chosen containsObject:window] || [self showsPrivate:window of:app just:NO];
}

// Only for the window in front of an app. A new one belongs to the job when it
// comes right after something the job did.
- (BOOL)owns:(id)window of:(NSRunningApplication *)app {
    NSSet *before=[self beforeIn:app];
    if ([_ours containsObject:window] || [_chosen containsObject:window]) return YES;
    CGWindowID number=[self numberOf:window in:app];
    if (!number || [before containsObject:@(number)] || NSProcessInfo.processInfo.systemUptime-_acted>10) return NO;
    if ([self isPrivate:app] && ![self showsPrivate:window of:app just:YES]) return NO;
    [_ours addObject:window];
    if ([self isPrivate:app]) [_private addObject:window];
    return YES;
}

// The one the job was in last, never just the first of a list.
- (id)jobWindowIn:(NSRunningApplication *)app own:(BOOL)own {
    BOOL private=[self isPrivate:app];
    NSArray *there=windowsOf([self elementFor:app]), *mine=private ? _private : _ours;
    for (id window in [(_recent.reverseObjectEnumerator.allObjects ?: @[]) arrayByAddingObjectsFromArray:there])
        if ([there containsObject:window] && ([mine containsObject:window] || (!own && !private && [_chosen containsObject:window])))
            return window;
    return nil;
}

- (id)newWindowIn:(NSRunningApplication *)app current:(BOOL (^)(void))current {
    id element=[self elementFor:app];
    [self beforeIn:app];
    // An app that was out of sight for long can take many seconds to answer.
    double asked=NSProcessInfo.processInfo.systemUptime;
    while (!attr(element,kAXMenuBarAttribute) && current() && !app.terminated &&
           NSProcessInfo.processInfo.systemUptime-asked<30) usleep(50000);
    BOOL private=[self isPrivate:app];
    id item=newItem(element,private && [app.bundleIdentifier isEqual:@"org.mozilla.firefox"] ? @"P" : @"N",private ? kAXMenuItemModifierShift : 0);
    if (private && [attr(item,kAXEnabledAttribute) isEqual:@NO]) return nil;
    NSArray *listed=windowsOf(element);
    if (!item || ![_control ready:current]) return nil;
    BOOL hidden=app.hidden;
    if (hidden) [self setAside:app except:nil];
    AXUIElementPerformAction((__bridge AXUIElementRef)item,kAXPressAction);
    double start=NSProcessInfo.processInfo.systemUptime, other=0;
    while (current() && !app.terminated && NSProcessInfo.processInfo.systemUptime-start<30) {
        id window=activeWindow(element);
        _acted=NSProcessInfo.processInfo.systemUptime;
        if (window && ![listed containsObject:window] && [self owns:window of:app]) {
            // More of the person's can have come into sight beside it.
            if (hidden && [_control ready:current]) [self setAside:app except:window];
            return window;
        }
        // A new one came and does not turn out to be private.
        if (private && window && ![listed containsObject:window]) {
            if (!other) other=_acted;
            if (_acted-other>3) return nil;
        }
        usleep(50000);
    }
    return nil;
}

// The address is typed into the job's own window. A browser that is handed one
// picks the window itself and never a private one, so it could take the person's.
- (BOOL)visit:(NSURL *)page in:(id)window of:(NSRunningApplication *)app fresh:(BOOL)fresh current:(BOOL (^)(void))current {
    _owner=app;
    _app=[self elementFor:app];
    _window=window;
    _box=frameOf(window);
    [_control look];
    if (!fresh) {
        while (![self key:@"cmd+t" string:nil current:current]) if (![self lookAgain:current]) return NO;
        usleep(300000);
    }
    // Typed again from its first letter when a hand came in between. Nothing has
    // happened before the last key.
    while (![self typeAddress:page.absoluteString current:current]) if (![self lookAgain:current]) return NO;
    return YES;
}

- (BOOL)typeAddress:(NSString *)address current:(BOOL (^)(void))current {
    if (![self key:@"cmd+l" string:nil current:current]) return NO;
    BOOL there=NO;
    for (int i=0;i<30 && current() && !(there=[self inAddress]);i++) usleep(50000);
    if (!there) return NO;
    for (NSUInteger i=0;i<address.length;i+=16)
        if (![self inAddress] || ![self key:nil string:[address substringWithRange:NSMakeRange(i,MIN((NSUInteger)16,address.length-i))] current:current]) return NO;
    // The browser may have completed it from the person's history.
    return [self inAddress] && [self key:@"forward_delete" string:nil current:current] &&
        [self inAddress] && [self key:@"return" string:nil current:current];
}

// Whether the keyboard writes into the browser's own address field. A question of the
// page or of the browser can hold it, and it is never answered with an address.
- (BOOL)inAddress {
    id item=attr(_app,kAXFocusedUIElementAttribute);
    if (![@[@"AXTextField",@"AXComboBox"] containsObject:attr(item,kAXRoleAttribute) ?: @""]) return NO;
    for (int i=0;item && i<40;i++,item=attr(item,kAXParentAttribute)) {
        NSString *role=attr(item,kAXRoleAttribute);
        if ([@[@"AXWebArea",@"AXSheet",@"AXDialog",@"AXWindow"] containsObject:role ?: @""]) return NO;
        if ([role isEqual:@"AXToolbar"]) return YES;
    }
    return NO;
}

// After a hand was on the mouse: whether the window Rich works in is still the
// same one in front. NO when it was no hand that held him back.
- (BOOL)lookAgain:(BOOL (^)(void))current {
    if (!_control.handed || ![_control ready:current]) return NO;
    [_control look];
    return [self sameWindow];
}

// The first window can take long to come. An app that was closed brings back
// what the person had open, so what it starts with is looked at afterwards.
- (NSRunningApplication *)start:(NSURL *)application cold:(BOOL)cold current:(BOOL (^)(void))current {
    if (![_control ready:current]) return nil;
    dispatch_semaphore_t ready=dispatch_semaphore_create(0);
    __block NSRunningApplication *launched=nil;
    void (^completed)(NSRunningApplication *,NSError *)=^(NSRunningApplication *app,NSError *error){
        if (!error) launched=app;
        dispatch_semaphore_signal(ready);
    };
    NSWorkspaceOpenConfiguration *options=NSWorkspaceOpenConfiguration.configuration;
    // What an app brings back at its start stays behind the front window.
    options.activates=!cold;
    [NSWorkspace.sharedWorkspace openApplicationAtURL:application configuration:options completionHandler:completed];
    // A successful launch only hands us a process. On first use, the
    // window can arrive much later. Wait locally, never reopen or send keys
    // while the process starts. A running app can have no document at all.
    double start=NSProcessInfo.processInfo.systemUptime;
    while (dispatch_semaphore_wait(ready,dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC)))
        if (!current() || NSProcessInfo.processInfo.systemUptime-start>30) return nil;
    if (!launched || !current()) return nil;
    id targetApp=[self elementFor:launched];
    while (current() && !launched.terminated) {
        if ((cold ? launched.finishedLaunching : launched.active) && activeWindow(targetApp)) return launched;
        // Some show a window only once they are in front.
        if (cold && launched.finishedLaunching && !launched.active && NSProcessInfo.processInfo.systemUptime-start>5 &&
            [_control ready:current]) frontWindowOnly(launched);
        if (NSProcessInfo.processInfo.systemUptime-start>(!cold && launched.finishedLaunching ? 2. : 30.)) break;
        usleep(100000);
    }
    return current() && !launched.terminated ? launched : nil;
}

- (BOOL)open:(NSString *)target current:(BOOL (^)(void))current {
    NSURL *application = _apps[target], *page=nil;
    if (!application) {
        page=[NSURL URLWithString:target];
        if (!allowedURL(page)) return NO;
        for (NSString *key in _apps) {
            NSURL *url=_apps[key];
            if ([_privateIn containsObject:url]) { application=url; break; }
        }
        for (NSString *key in application ? @{} : _apps) {
            NSURL *url=_apps[key];
            if ([_owner.bundleURL.URLByResolvingSymlinksInPath isEqual:url] && _web) { application=url; break; }
            if ([[NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:page].URLByResolvingSymlinksInPath isEqual:url]) application=url;
        }
    }
    if (!application || ![_control ready:current]) return NO;
    _choosing=nil;
    NSRunningApplication *running=[NSRunningApplication runningApplicationsWithBundleIdentifier:
        [NSBundle bundleWithURL:application].bundleIdentifier].firstObject;
    BOOL private=[_privateIn containsObject:application];
    if (!running) {
        running=[self start:application cold:YES current:current];
        if (!running) return NO;
        id element=[self elementFor:running];
        BOOL browser=[self isBrowser:running];
        // What it brings back is the person's and can come one after the other. In a
        // browser none of it is ever the job's.
        NSUInteger count=0;
        double calm=NSProcessInfo.processInfo.systemUptime, end=calm+(browser ? 12 : 1);
        while (current() && NSProcessInfo.processInfo.systemUptime<end && NSProcessInfo.processInfo.systemUptime-calm<(browser ? 2 : .5)) {
            NSUInteger now=numbered(running.processIdentifier,NO).count;
            if (now!=count) { count=now; calm=NSProcessInfo.processInfo.systemUptime; }
            usleep(50000);
        }
        [self beforeIn:running];
        // An empty document an editor starts with is nobody's yet.
        id first=activeWindow(element), focus=attr(element,kAXFocusedUIElementAttribute);
        if (!browser && first && [attr(focus,kAXRoleAttribute) isEqual:@"AXTextArea"] && [attr(focus,kAXValueAttribute) isEqual:@""] &&
            !attr(first,kAXDocumentAttribute)) [_ours addObject:first];
    }
    [self beforeIn:running];
    BOOL fresh=page || private || [_newIn containsObject:target];
    if (running.hidden && !fresh && !windowsOf([self elementFor:running]).count) {
        // Its titles are needed to name one. Nothing is pictured.
        if (![_control ready:current]) return NO;
        [running unhide];
        for (int n=0;n<10 && current();n++) usleep(50000);
    }
    // An address never becomes a tab among the person's. A browser that lists no
    // window may still have theirs, so an address always asks for its own.
    BOOL bare=!running.hidden && !windowsOf([self elementFor:running]).count;
    if (fresh || !bare) {
        id window=[self jobWindowIn:running own:page!=nil];
        BOOL made=!window && fresh;
        if (made) window=[self newWindowIn:running current:current];
        // An app that has no command for a window shows its own when opened.
        if (!window && bare && !page && !private) return [self reopen:application current:current];
        if (!window) {
            // Nothing comes forward and nothing is pictured before the job
            // names a window of the person's or asks for a new one.
            _choosing=running;
            return YES;
        }
        if (![self bring:window of:running current:current]) return NO;
        return !page || [self visit:page in:window of:running fresh:made current:current];
    }
    return [self reopen:application current:current];
}

// What an app without a window shows when it is opened again is the job's.
- (BOOL)reopen:(NSURL *)application current:(BOOL (^)(void))current {
    if (![self start:application cold:NO current:current]) return NO;
    _acted=NSProcessInfo.processInfo.systemUptime;
    return YES;
}

// Titles only. No picture of a window the job has not chosen.
- (NSArray *)choose:(NSRunningApplication *)app {
    _choosing=app;
    _owner=app;
    NSMutableArray *windows=[NSMutableArray array], *titles=[NSMutableArray array];
    for (id window in windowsOf([self elementFor:app])) {
        id title=attr(window,kAXTitleAttribute);
        if (![title isKindOfClass:NSString.class] || ![title length] || windows.count==64 || ![self offers:window of:app]) continue;
        [windows addObject:window];
        [titles addObject:@[@(windows.count),[title substringToIndex:MIN((NSUInteger)180,[title length])]]];
    }
    _otherWindows=windows;
    NSString *info=jsonText(@{@"app":app.localizedName ?: @"",@"frame":@(++_frame),@"already_open":titles,
        @"next":[self isPrivate:app] ? @"no private window is open: new_private_window. If none comes, finish and say so. Never use an ordinary window for it" :
            @"window for one the job means, otherwise new_window"});
    return info ? note(info) : nil;
}

- (BOOL)sameWindow {
    if (!_owner.active || _owner.terminated || ![_window isEqual:activeWindow(_app)] ||
        !CGRectEqualToRect(_box,frameOf(_window)) || secure(attr(_app,kAXFocusedUIElementAttribute))) return NO;
    return YES;
}

// Use a window filter even on a shared screen. A menu or sheet can be a
// separate surface. Include only surfaces from the approved front process.
- (NSBitmapImageRep *)capture {
    if (![self sameWindow]) return nil;
    SCShareableContent *sources=rvSources();
    SCWindow *main=nil;
    NSMutableArray *windows=[NSMutableArray array];
    NSMutableSet *ids=[NSMutableSet set];
    for (SCWindow *w in sources.windows) {
        if (w.owningApplication.processID!=_owner.processIdentifier || !CGRectIntersectsRect(w.frame,_box)) continue;
        if (!main && CGRectEqualToRect(w.frame,_box) && _windowID==w.windowID) main=w;
        else if (w.windowLayer<=0) continue;
        [windows addObject:w];
        [ids addObject:@(w.windowID)];
    }
    if (!main || (_visible && ![ids isEqual:_visible])) return nil;
    _visible=ids.copy;
    if (windows.count==1) {
        SCContentFilter *filter=[[SCContentFilter alloc] initWithDesktopIndependentWindow:main];
        return rvCaptureAtScale(filter,(CGRect){CGPointZero,_box.size},YES,filter.pointPixelScale);
    }
    for (SCDisplay *display in sources.displays) {
        if (!CGRectContainsRect(display.frame,_box)) continue;
        SCContentFilter *filter=[[SCContentFilter alloc] initWithDisplay:display includingWindows:windows];
        return rvCaptureAtScale(filter,CGRectOffset(_box,-display.frame.origin.x,-display.frame.origin.y),NO,filter.pointPixelScale);
    }
    return nil;
}

- (NSArray *)observe:(BOOL (^)(void))current {
    _image=nil;
    if (_choosing && current() && !_choosing.terminated) return [self choose:_choosing];
    _owner=NSWorkspace.sharedWorkspace.frontmostApplication;
    if (!current() || !_owner || ![_apps.allValues containsObject:_owner.bundleURL.URLByResolvingSymlinksInPath])
        return note(@"No approved window in front. Activate an approved app by name. No image shared.");
    AXUIElementRef ref=AXUIElementCreateApplication(_owner.processIdentifier);
    if (!ref) return nil;
    _app=CFBridgingRelease(ref);
    AXUIElementSetMessagingTimeout(ref,.2);
    // Ask Chromium browsers to expose page controls before reading focus.
    _chromium=[@[@"com.google.Chrome",@"com.brave.Browser",@"com.microsoft.edgemac",
                  @"company.thebrowser.Browser",@"com.vivaldi.Vivaldi"]
                containsObject:_owner.bundleIdentifier];
    if (_chromium &&
        ![attr(_app,CFSTR("AXEnhancedUserInterface")) isEqual:@YES])
        AXUIElementSetAttributeValue(ref,CFSTR("AXEnhancedUserInterface"),kCFBooleanTrue);
    _window=activeWindow(_app);
    _focus=attr(_app,kAXFocusedUIElementAttribute);
    _box=frameOf(_window);
    if (!_window || CGRectIsEmpty(_box)) return note(@"No window yet. Wait or open an approved app.");
    // A window that is still opening has no settled place yet.
    CGWindowID number=0;
    for (int i=0;i<20 && current() && !(number=[self numberOf:_window in:_owner]);i++) {
        usleep(50000);
        _box=frameOf(_window);
    }
    if (!number) return note(@"The view changed. Look again.");
    if (![self owns:_window of:_owner]) return [self choose:_owner];
    if (!_recent) _recent=[NSMutableArray array];
    [_recent removeObject:_window];
    [_recent addObject:_window];
    if (secure(_focus)) return @[@{@"sign_in":@YES}];
    _windowID=number;
    _visible=nil;
    _web=_chromium || [@[@"com.apple.Safari",@"org.mozilla.firefox"] containsObject:_owner.bundleIdentifier] ||
        [_owner.bundleURL isEqual:[NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:[NSURL URLWithString:@"https://example.org/"]]];
    _region=_box;
    if (CGRectIsEmpty(_region) || _region.size.width>8192 || _region.size.height>8192) return nil;
    double width=_region.size.width,height=_region.size.height;
    _scale=MIN(1.,MIN(1568./MAX(width,height),sqrt(1150000./(width*height))));
    BOOL whole=NO;
    NSArray *controls=labels(_window,_region,_scale,.25,&whole);
    if (!current()) return nil;
    if (!controls) return @[@{@"sign_in":@YES}];
    NSBitmapImageRep *image=[self capture];
    if (!image || ![self sameWindow] || !current()) return note(@"The view changed. Look again.");
    size_t w=floor(width*_scale),h=floor(height*_scale);
    if (!w || !h) return nil;
    CGColorSpaceRef space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx=CGBitmapContextCreate(NULL,w,h,8,4*w,space,(CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(space);
    if (!ctx) return nil;
    CGContextDrawImage(ctx,CGRectMake(0,0,w,h),image.CGImage);
    CGImageRef small=CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!small) return nil;
    NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithCGImage:small];
    CGImageRelease(small);
    NSData *jpeg=[rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@.82}];
    if (!jpeg || jpeg.length>2500000 || !current() || ![self sameWindow]) return nil;
    _image=image;
    _controls=controls;
    _allControls=whole;
    // Include the current public path when exposed, never the query,
    // fragment or credentials. Do not gate a menu or tab on its presence.
    id document=_web ? attr(_window,kAXDocumentAttribute) : nil;
    NSURL *url=[document isKindOfClass:NSString.class] ? [NSURL URLWithString:document] : nil;
    NSString *address=allowedURL(url) ? [[url.absoluteString componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"?#"]] firstObject] : @"";
    // Titles of the app's other windows. No image of one is taken until the
    // job has chosen it.
    NSMutableArray *others=[NSMutableArray array], *windows=[NSMutableArray array];
    for (id other in windowsOf(_app)) {
        id title=attr(other,kAXTitleAttribute);
        if ([other isEqual:_window] || ![title isKindOfClass:NSString.class] || ![title length] || windows.count==64 || ![self offers:other of:_owner]) continue;
        [windows addObject:other];
        [others addObject:@[@(windows.count),[title substringToIndex:MIN((NSUInteger)180,[title length])]]];
    }
    _otherWindows=windows;
    NSString *info=jsonText(@{@"other_windows":others,@"app":_owner.localizedName ?: @"",@"frame":@(++_frame),@"url":address,
        @"size":@[@(w),@(h)],@"controls":controls,@"private_window":@([_private containsObject:_window])});
    if (!info) return nil;
    return @[@{@"type":@"text",@"text":info},@{@"type":@"image",@"mimeType":@"image/jpeg",@"data":[jpeg base64EncodedStringWithOptions:0]}];
}

// Compare the area around a pointer target again just before dispatch.
// No hash of an entire animated page and no stale coordinate retry.
- (BOOL)matches:(NSBitmapImageRep *)fresh point:(CGPoint)p {
    // Input and preview geometry use points. Only the two original bitmaps
    // use backing pixels, including when this window is on a Retina display.
    int x=(int)p.x, y=(int)p.y, width=(int)_box.size.width, height=(int)_box.size.height;
    if (!fresh || !_image || x<0 || y<0 || x>=width || y>=height ||
        _image.pixelsWide!=fresh.pixelsWide || _image.pixelsHigh!=fresh.pixelsHigh) return NO;
    for (int j=MAX(0,y-18);j<MIN(y+18,height);j+=2) {
        for (int i=MAX(0,x-36);i<MIN(x+36,width);i+=2) {
            NSInteger px=i*fresh.pixelsWide/width, py=j*fresh.pixelsHigh/height;
            if (![[_image colorAtX:px y:py] isEqual:[fresh colorAtX:px y:py]]) return NO;
        }
    }
    return YES;
}

- (BOOL)point:(NSArray *)pair image:(NSBitmapImageRep *)fresh result:(CGPoint *)result {
    if (pair.count!=2 || !_scale) return NO;
    CGPoint local=CGPointMake([pair[0] doubleValue]/_scale,[pair[1] doubleValue]/_scale);
    CGPoint p=CGPointMake(local.x+_region.origin.x,local.y+_region.origin.y);
    if (!CGRectContainsPoint(_region,p) || ![self matches:fresh point:local]) return NO;
    // The Dock can own a transparent full-display surface. Ask macOS which
    // process would receive an event here instead of guessing from layer order.
    AXUIElementRef system=AXUIElementCreateSystemWide(), hit=NULL;
    AXUIElementSetMessagingTimeout(system,.25);
    AXError error=AXUIElementCopyElementAtPosition(system,p.x,p.y,&hit);
    CFRelease(system);
    if (error || !hit) return NO;
    pid_t pid=0;
    error=AXUIElementGetPid(hit,&pid);
    id target=CFBridgingRelease(hit);
    _hit=nameOf(target);
    _hitItem=target;
    if (!error && pid==getpid()) _covered=YES;
    if (error || pid!=_owner.processIdentifier) return NO;
    *result=p;
    return YES;
}

- (BOOL)key:(NSString *)text string:(NSString *)insert current:(BOOL (^)(void))current {
    // Translate the last key independently of modifiers. Deliver to the
    // observed process only. Text uses Unicode regardless of keyboard layout.
    NSDictionary *keys=@{@"escape":@53,@"esc":@53,@"tab":@48,@"return":@36,@"enter":@36,
        @"space":@49,@"backspace":@51,@"delete":@51,@"forward_delete":@117,
        @"left":@123,@"right":@124,@"up":@126,@"down":@125,@"page_down":@121,@"page_up":@116,
        @"home":@115,@"end":@119,@"f1":@122,@"f2":@120,@"f3":@99,@"f4":@118,@"f5":@96,@"f6":@97,
        @"f7":@98,@"f8":@100,@"f9":@101,@"f10":@109,@"f11":@103,@"f12":@111,
        @"a":@0,@"s":@1,@"d":@2,@"f":@3,@"h":@4,@"g":@5,@"z":@6,@"x":@7,@"c":@8,@"v":@9,
        @"b":@11,@"q":@12,@"w":@13,@"e":@14,@"r":@15,@"t":@17,@"y":@16,@"1":@18,@"2":@19,@"3":@20,
        @"4":@21,@"6":@22,@"5":@23,@"=":@24,@"9":@25,@"7":@26,@"-":@27,@"8":@28,@"0":@29,@"]":@30,
        @"o":@31,@"u":@32,@"[":@33,@"i":@34,@"p":@35,@"l":@37,@"j":@38,@"'":@39,@"k":@40,@";":@41,
        @"\\":@42,@",":@43,@"/":@44,@"n":@45,@"m":@46,@".":@47,@"`":@50};
    NSArray *parts=[text.lowercaseString componentsSeparatedByString:@"+"];
    NSString *key=parts.lastObject;
    NSNumber *code=insert ? @0 : keys[key];
    if (!code || !current() || ![self sameWindow]) return NO;
    CGEventFlags flags=0;
    for (NSUInteger i=0;i+1<parts.count;i++) {
        NSString *mod=parts[i];
        if ([mod isEqual:@"cmd"] || [mod isEqual:@"command"]) flags|=kCGEventFlagMaskCommand;
        else if ([mod isEqual:@"shift"]) flags|=kCGEventFlagMaskShift;
        else if ([mod isEqual:@"alt"] || [mod isEqual:@"option"]) flags|=kCGEventFlagMaskAlternate;
        else if ([mod isEqual:@"ctrl"] || [mod isEqual:@"control"]) flags|=kCGEventFlagMaskControl;
        else return NO;
    }
    BOOL command=(flags & kCGEventFlagMaskCommand)!=0;
    // In a chat Return can send even with modifiers. Use the visible
    // Send button with a review. A newline is always available via type.
    if (code.unsignedShortValue==36 && chatApp(_owner.bundleIdentifier)) return NO;
    // Global session controls are never app shortcuts.
    BOOL option=(flags & kCGEventFlagMaskAlternate)!=0;
    BOOL control=(flags & kCGEventFlagMaskControl)!=0;
    BOOL shift=(flags & kCGEventFlagMaskShift)!=0;
    if (command && (([key isEqual:@"q"] && (control || shift)) ||
        (option && code.unsignedShortValue==53))) return NO;
    // System screenshot shortcuts are outside the approved window.
    if (command && shift && [@[@"3",@"4",@"5",@"6"] containsObject:key]) return NO;
    BOOL copy=command && ([key isEqual:@"c"] || [key isEqual:@"x"]);
    BOOL paste=command && [key isEqual:@"v"];
    if (paste && (!_copied || NSPasteboard.generalPasteboard.changeCount!=_copied)) return NO;
    NSInteger before=copy ? NSPasteboard.generalPasteboard.changeCount : 0;
    if (copy) _copied=0;
    BOOL ok=[_control sendKey:code.unsignedShortValue flags:flags text:insert pid:_owner.processIdentifier current:current];
    // Check only the sequence number. Never read the pasteboard itself.
    if (ok && copy) {
        for (int i=0;i<20 && current() && [self sameWindow];i++) {
            NSInteger after=NSPasteboard.generalPasteboard.changeCount;
            if (after!=before) { _copied=after; break; }
            usleep(15000);
        }
        return _copied!=0;
    }
    return ok;
}

// What the page says about the field with the focus. A text field is one line
// unless it holds a break, which Safari's plain-text message boxes do even when
// they are empty. In a Chromium browser only a one-line input is a combo box.
// Safari calls a message box with suggestions that too and says no more about
// it, so there the text is typed as it is rather than refused.
- (BOOL)oneLine {
    NSString *role=attr(_focus,kAXRoleAttribute);
    if (_chromium && [role isEqual:@"AXComboBox"]) return YES;
    if (!_web || ![role isEqual:@"AXTextField"]) return NO;
    id value=attr(_focus,kAXValueAttribute);
    return ![value isKindOfClass:NSString.class] ||
        [value rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location==NSNotFound;
}

// A page moves its focus a moment after the Tab. Text sent before that lands
// in the field just left. A page that checks a value can also keep it there.
// Only in a document does a Tab belong to the text.
- (BOOL)leaves:(id)before current:(BOOL (^)(void))current {
    if (!_web) return YES;
    for (int i=0;i<20 && current();i++) {
        id now=attr(_app,kAXFocusedUIElementAttribute);
        if (now && ![now isEqual:before]) return YES;
        usleep(15000);
    }
    NSString *role=attr(before,kAXRoleAttribute);
    return !role || [@[@"AXTextArea",@"AXWebArea",@"AXGroup"] containsObject:role];
}

// A page changes a box only for the key itself. Typed text does nothing there.
- (BOOL)box:(id)field space:(NSString *)text current:(BOOL (^)(void))current {
    NSString *name=nameOf(field);
    if (![text isEqual:@" "]) {
        _refusal=[NSString stringWithFormat:@"“%@” is a checkbox. One space changes it. Nothing was typed there or after it. Look at the fields before it.",name];
        return NO;
    }
    id before=attr(field,kAXValueAttribute);
    if (![self key:@"space" string:nil current:current]) return NO;
    for (int i=0;i<40 && current();i++) {
        id now=attr(field,kAXValueAttribute);
        if (now && ![now isEqual:before]) {
            [self did:[now intValue] ? @"ticked" : @"unticked" to:name];
            return YES;
        }
        usleep(25000);
    }
    [self did:@"pressed space, effect not seen" to:name];
    _refusal=[NSString stringWithFormat:@"The checkbox “%@” did not show a change. Nothing after it was typed. Look at it before you go on.",name];
    return NO;
}

- (BOOL)type:(NSString *)text current:(BOOL (^)(void))current {
    if (!_focus || ![_focus isEqual:attr(_app,kAXFocusedUIElementAttribute)]) return NO;
    // AppKit can interpret a chunk starting with a newline as a
    // single key and discard the text after it. Keep breaks separate.
    // Shift-Return avoids sending drafts but moves up in spreadsheets.
    text=[[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
          stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    // Return can submit a one-line form or move a spreadsheet selection.
    // Ignore trailing breaks there and refuse a list before editing any cell.
    if ([self oneLine]) {
        NSCharacterSet *lines=NSCharacterSet.newlineCharacterSet;
        NSUInteger end=[text rangeOfCharacterFromSet:lines].location;
        if (end!=NSNotFound) {
            if ([[text substringFromIndex:end] rangeOfCharacterFromSet:lines.invertedSet].location!=NSNotFound) {
                _refusal=@"No input sent. This field takes one line. Type one line at a time without line breaks.";
                return NO;
            }
            text=[text substringToIndex:end];
            if (!text.length) {
                _refusal=@"No input sent. This field takes one line and no line break.";
                return NO;
            }
        }
    }
    NSMutableCharacterSet *breaks=[NSMutableCharacterSet characterSetWithCharactersInString:@"\t"];
    [breaks formUnionWithCharacterSet:NSCharacterSet.newlineCharacterSet];
    CGEventFlags newline=(_web || chatApp(_owner.bundleIdentifier)) ? kCGEventFlagMaskShift : 0;
    NSMutableDictionary *entry=nil;
    NSUInteger i=0;
    while (i<text.length) {
        _typed=i;
        if (!current() || ![self sameWindow]) return NO;
        unichar c=[text characterAtIndex:i];
        if ([breaks characterIsMember:c]) {
            if (c=='\t') {
                id before=attr(_app,kAXFocusedUIElementAttribute);
                if (![self key:@"tab" string:nil current:current]) return NO;
                if (![self leaves:before current:current]) {
                    _refusal=[NSString stringWithFormat:@"Typed up to “%@”. Tab did not leave that field, so nothing after it was typed. Look at what the page says.",nameOf(before)];
                    return NO;
                }
                entry=nil;
            } else if (![_control sendKey:36 flags:newline text:nil
                                      pid:_owner.processIdentifier current:current]) return NO;
            else if (entry) entry[@"text"]=[entry[@"text"] stringByAppendingString:@"\n"];
            i++;
            continue;
        }
        // A menu picks its option from single letters. It does not
        // take a longer piece. Chrome puts that into the text field before it.
        id field=attr(_app,kAXFocusedUIElementAttribute);
        if ([attr(field,kAXRoleAttribute) isEqual:@"AXCheckBox"]) {
            NSUInteger end=[text rangeOfCharacterFromSet:breaks options:0 range:NSMakeRange(i,text.length-i)].location;
            if (end==NSNotFound) end=text.length;
            if (![self box:field space:[text substringWithRange:NSMakeRange(i,end-i)] current:current]) return NO;
            entry=nil;
            i=end;
            continue;
        }
        BOOL menu=[@[@"AXPopUpButton",@"AXMenuButton"] containsObject:attr(field,kAXRoleAttribute) ?: @""];
        NSUInteger len=MIN((NSUInteger)(menu ? 1 : 16),text.length-i);
        NSRange r=[text rangeOfCharacterFromSet:breaks options:0 range:NSMakeRange(i,len)];
        if (r.location!=NSNotFound) len=r.location-i;
        if (len && CFStringIsSurrogateHighCharacter([text characterAtIndex:i+len-1])) len--;
        NSString *part=[text substringWithRange:NSMakeRange(i,len)];
        if (!entry) [self writesIn:field];
        if (!len || ![self key:nil string:part current:current]) return NO;
        id mine=[_wrote objectForKey:field];
        if ([mine isKindOfClass:NSString.class]) [_wrote setObject:[mine stringByAppendingString:part] forKey:field];
        if (!entry) entry=[self did:@"typed" to:nameOf(field)];
        entry[@"text"]=[entry[@"text"] ?: @"" stringByAppendingString:part];
        i+=len;
    }
    return YES;
}

- (NSArray *)refresh:(BOOL (^)(void))current {
    if (![_control ready:current]) return nil;
    [_control look];
    NSArray *result=[self observe:current];
    BOOL wasProtected=_protected;
    _protected=[result.firstObject[@"sign_in"] boolValue];
    if (_protected && wasProtected)
        result=note(@"A protected field is still visible. No image shared. Open another approved app or page if possible.");
    if (_choosing) return result;
    if (!result && current()) result=note(@"No usable picture. Look again.");
    if (result.count==1 && result[0][@"text"]) {
        NSString *reason=result[0][@"text"];
        return note([NSString stringWithFormat:@"%@ Frame %lu. Only switch apps or look again.",reason,(unsigned long)++_frame]);
    }
    return result;
}

- (NSArray *)refused:(NSString *)reason current:(BOOL (^)(void))current {
    NSArray *view=[self refresh:current];
    if ([view.firstObject[@"sign_in"] boolValue]) return view;
    return view ? [note(reason) arrayByAddingObjectsFromArray:view] : nil;
}

- (NSArray *)declined:(RVPanel *)panel current:(BOOL (^)(void))current {
    if (!current()) return nil;
    _remaining=nil;
    panel.content.rows=nil;
    panel.content.foot=nil;
    [panel working];
    return [self refused:@"The person declined this request. Do not retry it. Continue any independent work within the approved scope." current:current];
}

// A hand came before this went out. That is no uncertain change: Rich looks and
// does it again.
- (NSArray *)handed:(NSString *)did current:(BOOL (^)(void))current {
    return [self refused:[did stringByAppendingString:@" The person’s hand was on the mouse. This is a fresh view. Check it, then go on with the job yourself."] current:current];
}

- (NSArray *)changed:(BOOL (^)(void))current {
    return [self refused:_covered ? @"No input sent. RichVision’s bar covers that target. Scroll or use an ordinary navigation shortcut." :
        @"No input sent. The old target changed or is covered. Use this fresh view." current:current];
}

- (NSArray *)step:(NSDictionary *)step panel:(RVPanel *)panel task:(NSString *)task current:(BOOL (^)(void))current {
    _covered=NO;
    _refusal=nil;
    NSString *action=step[@"action"], *text=step[@"text"];
    if ([action isEqual:@"begin"]) {
        if (_apps) return [self refresh:current];
        if (![self approve:step panel:panel task:task current:current]) {
            if (!_unavailable) return nil;
            NSString *reason=[NSString stringWithFormat:@"Cannot identify an available app named “%@”. No approval requested. Correct the app list and call begin again.",_unavailable];
            return @[@{@"unavailable":@YES,@"text":reason}];
        }
        if (![self open:[step[@"apps"] firstObject] current:current])
            return [self refused:@"The app did not open. Check the current view or open another approved app." current:current];
        usleep(400000);
    } else if ([action isEqual:@"screenshot"]) {
        // A fresh action result is the normal next view. If an app is
        // still loading, waiting and observing are a single operation.
        for (int i=0;i<6 && current();i++) usleep(50000);
    } else {
        if (![_control ready:current]) return nil;
        if (_control.handed) return [self handed:@"Nothing was done." current:current];
        if ([step[@"frame"] unsignedIntegerValue]!=_frame)
            return [self changed:current];
        if ([action isEqual:@"save_picture"]) {
            // Return the original pixels behind the observed preview, never
            // another capture of whatever is on screen a moment later.
            if (!_image || ![self sameWindow]) return [self changed:current];
            NSData *png=[_image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            if (!png.length || !current()) return note(@"Could not prepare that picture.");
            return @[@{@"png":[png base64EncodedStringWithOptions:0]}];
        }
        if ([@[@"window",@"new_window",@"new_private_window"] containsObject:action]) {
            NSRunningApplication *app=_choosing ?: _owner;
            // An app in front without a window can still be asked for a new one.
            BOOL none=![action isEqual:@"window"] && app.active && !activeWindow([self elementFor:app]) &&
                [_apps.allValues containsObject:app.bundleURL.URLByResolvingSymlinksInPath];
            if (!app || (!_choosing && !none && (!_image || ![self sameWindow]))) return [self changed:current];
            id window=nil;
            if ([action isEqual:@"new_private_window"]) {
                if (![self isBrowser:app]) return [self refused:@"This app has no private windows. Open an approved browser first." current:current];
                [self keepPrivate:app.bundleURL.URLByResolvingSymlinksInPath];
            }
            if ([action isEqual:@"window"]) {
                NSUInteger number=[step[@"number"] unsignedIntegerValue];
                if (!number || number>_otherWindows.count) return [self changed:current];
                window=_otherWindows[number-1];
                [self beforeIn:app];
                [_chosen addObject:window];
            } else window=[self newWindowIn:app current:current];
            _choosing=nil;
            if (!window || ![self bring:window of:app current:current]) {
                if (!current()) return nil;
                if (!window) _choosing=app;
                return [self refused:@"That window did not open. Choose from what the app has or finish." current:current];
            }
            [self did:@"brought forward" to:attr(window,kAXTitleAttribute)];
        } else if ([action isEqual:@"open"]) {
            _image=nil;
            if (!_apps[text] && ![text containsString:@":"]) {
                NSURL *app=findApplication(text).URLByResolvingSymlinksInPath;
                if (_apps.count>=6 || !app || prohibited([NSBundle bundleWithURL:app].bundleIdentifier))
                    return [self refused:[NSString stringWithFormat:@"Cannot add “%@”. Use an approved app or finish.",text] current:current];
                if ([_apps.allValues containsObject:app])
                    text=[_apps allKeysForObject:app].firstObject;
                else if (![self approve:@{@"apps":@[text]} panel:panel task:task current:current])
                    return [self declined:panel current:current];
            }
            if (![self open:text current:current]) return note(@"Could not open that app or address. Look again within the approved scope.");
            [[self did:@"opened" to:text] removeObjectForKey:@"app"];
        } else {
            if (!_image || ![self sameWindow]) return [self changed:current];
            BOOL ok=NO;
            if ([action isEqual:@"type"] || [action isEqual:@"key"]) {
                if ((_focus || attr(_app,kAXFocusedUIElementAttribute)) && ![_focus isEqual:attr(_app,kAXFocusedUIElementAttribute)])
                    return [self changed:current];
                if ([action isEqual:@"type"]) ok=[self type:text current:current];
                else {
                    // The shortcuts for a new window, however they are written.
                    NSArray *parts=[text.lowercaseString componentsSeparatedByString:@"+"];
                    if ([self isBrowser:_owner] && ([parts containsObject:@"cmd"] || [parts containsObject:@"command"])) {
                        BOOL shift=[parts containsObject:@"shift"], firefox=[_owner.bundleIdentifier isEqual:@"org.mozilla.firefox"];
                        if (shift && [parts.lastObject isEqual:firefox ? @"p" : @"n"]) [self keepPrivate:_owner.bundleURL.URLByResolvingSymlinksInPath];
                        else if (!shift && [parts.lastObject isEqual:@"n"] && [self isPrivate:_owner])
                            return [self refused:@"No input sent. That opens an ordinary window. This job uses private ones: new_private_window." current:current];
                    }
                    NSMutableDictionary *entry=[self did:@"pressed a key" to:nameOf(_focus)];
                    entry[@"key"]=text;
                    ok=[self key:text string:nil current:current];
                    if (!ok && _control.handed) [_record removeObjectIdenticalTo:entry];
                    else if (!ok) entry[@"uncertain"]=@YES;
                }
                if (!ok && _control.handed) {
                    NSString *part=[action isEqual:@"type"] ? [text substringToIndex:MIN(_typed,text.length)] : @"";
                    return [self handed:part.length ? [NSString stringWithFormat:@"Typed up to “%@”. The rest was not typed.",
                        [part substringFromIndex:part.length-MIN((NSUInteger)60,part.length)]] : @"Nothing was typed." current:current];
                }
            } else {
                NSBitmapImageRep *fresh=[self capture];
                CGPoint point=CGPointZero, start=CGPointZero;
                NSDictionary *unasked=nil;
                NSArray *fields=nil;
                NSArray *same=nil;
                id addressed=nil;
                NSString *whom=nil;
                BOOL mail=NO;
                if (![self point:step[@"coordinate"] image:fresh result:&point] ||
                    (step[@"start_coordinate"] && ![self point:step[@"start_coordinate"] image:fresh result:&start]))
                    return [self changed:current];
                if ([action isEqual:@"confirm_click"]) {
                    // On a busy Mac the look can have been cut short. Then its part has to
                    // be the same. What is compared from here on is read to the end.
                    NSArray *before=labels(_window,_region,_scale,3,NULL);
                    NSArray *effects=step[@"effects"];
                    NSArray *part=!_allControls && before.count>_controls.count ? [before subarrayWithRange:NSMakeRange(0,_controls.count)] : before;
                    if (!before || !effects.count || ![part isEqual:_controls]) return [self changed:current];
                    // For a batch, later drafts will not have a new preview.
                    // Match a visible destination, never just a Send button or a
                    // claim from the model. A missing destination stops the batch.
                    // A name in the sidebar cannot verify the active conversation.
                    // Show its preview for each message, even if sent as a list.
                    if ([step[@"kind"] isEqual:@"send"] || chatApp(_owner.bundleIdentifier))
                        effects=@[effects.firstObject];
                    mail=[step[@"kind"] isEqual:@"mail"];
                    id field=nil;
                    NSString *target=effects.firstObject[@"target"];
                    // Allowed for a time or always, a message goes without a card when the
                    // person asked for it. Each is held against their list by itself and
                    // allows nothing for the next.
                    BOOL listed=_remaining.count && [_remaining isEqual:effects];
                    unasked=listed ? nil : [self askedFor:step fields:NULL];
                    if (!unasked && (effects.count>1 || _remaining.count)) {
                        field=destination(_window,_region,target,point,mail);
                        // Later drafts get no preview. A matching address
                        // in another pane cannot stand in for the recipient.
                        if (mail && field) {
                            CGRect area=CGRectOffset(frameOf(field),-_region.origin.x,-_region.origin.y);
                            NSString *role=attr(field,kAXRoleAttribute);
                            if (!_remaining.count) {
                                _recipientRole=role;
                                _recipientArea=area;
                            } else if (![_recipientRole isEqual:role] ||
                                       !CGRectIntersectsRect(area,_recipientArea)) field=nil;
                        }
                        if (!field) {
                            _remaining=nil;
                            return [self refused:@"No click. Show the destination. Use its exact visible address, name or item label for a new review. Never repeat a sent item." current:current];
                        }
                    }
                    if (!unasked && !_remaining.count) {
                        if (![self confirm:effects kind:step[@"kind"] panel:panel current:current])
                            return [self declined:panel current:current];
                        _kind=step[@"kind"];
                        _effectApp=_owner.processIdentifier;
                        _remaining=effects.mutableCopy;
                    }
                    if (unasked) _remaining=nil;
                    else if (_effectApp!=_owner.processIdentifier || ![_kind isEqual:step[@"kind"]] || ![_remaining isEqual:effects]) {
                        _remaining=nil;
                        return [self refused:@"No click. The approved list changed. Verify the remaining items before a new review." current:current];
                    }
                    same=before;
                    addressed=field;
                    whom=target;
                    if (!unasked) [_remaining removeObjectAtIndex:0];
                    action=@"left_click";
                }
                int dy=55*[step[@"scroll_amount"] intValue]*([step[@"scroll_direction"] isEqual:@"down"] ? -1 : 1);
                if (!current()) return nil;
                if (![self sameWindow]) { _remaining=nil; return [self changed:current]; }
                NSMutableDictionary *entry=same || [@[@"mouse_move",@"scroll"] containsObject:action] ? nil : [self did:action to:_hit];
                // What the person approved or asked for is sent once everything is still
                // as it was, looked at after each wait: the press on the card is a hand
                // on the mouse too.
                NSSet *there=unasked ? [self shown] : nil;
                do {
                    if (same) {
                        if (![_control ready:current]) return nil;
                        [_control look];
                        if (![self sameWindow] || ![same isEqual:labels(_window,_region,_scale,3,NULL)] ||
                            (addressed && ![addressed isEqual:destination(_window,_region,whom,point,mail)]) ||
                            ![self point:step[@"coordinate"] image:[self capture] result:&point] ||
                            (unasked && ![[self askedFor:step fields:&fields][@"id"] isEqual:unasked[@"id"]])) {
                            _image=nil;
                            _remaining=nil;
                            return [self refused:unasked ? @"The view changed. Nothing clicked. Check whom the message goes to in this fresh view, then go on." : @"The view changed during approval. Nothing clicked. Report the change." current:current];
                        }
                    }
                    ok=[_control pointer:action from:start to:point scroll:dy current:^BOOL{
                        // Up to the press itself: a message of the person ends the list.
                        return current() && self->_owner.active && (!unasked || (self.stillAsked && self.stillAsked(unasked[@"id"])));
                    }];
                } while (same && !ok && !_control.pressed && _control.handed);
                // On the record only once the press went out.
                if (same && _control.pressed) {
                    entry=[self did:unasked ? @"pressed Send for a message the person asked for, not seen to go out" : @"clicked after the second approval" to:_hit];
                    entry[@"effect"]=[step[@"effects"] firstObject];
                    // On which words of theirs, for the report.
                    if (unasked) { entry[@"asked"]=unasked; entry[@"uncertain"]=@YES; }
                }
                if (unasked && _control.pressed) {
                    if (!_used) _used=[NSMutableSet set];
                    [_used addObject:unasked[@"id"]];
                    if ([self wentOut:fields there:there current:current]) {
                        entry[@"did"]=@"sent without another question, as the person asked";
                        [entry removeObjectForKey:@"uncertain"];
                    } else if (current()) {
                        _image=nil;
                        return [self refused:@"Send was pressed. The message was not seen to go out. Read what the window says and report it. Never press Send for it again." current:current];
                    }
                } else if (unasked) {
                    _image=nil;
                    return [self refused:@"Nothing was clicked. The person wrote something or the window changed. Look at this fresh view." current:current];
                }
                if (!ok && _control.handed && !same) {
                    if (_control.pressed) entry[@"uncertain"]=@YES;
                    else [_record removeObjectIdenticalTo:entry];
                    return [self handed:_control.pressed ? @"The drag was let go before its end. Start it again from where things are now." :
                        [action isEqual:@"scroll"] ? @"Nothing was scrolled." : @"Nothing was clicked." current:current];
                }
                if (!ok) entry[@"uncertain"]=@YES;
            }
            _image=nil;
            if (!ok) {
                _remaining=nil;
                return [self refused:_refusal ?: @"Input refused or incomplete. Verify the destination. Never repeat an uncertain change." current:current];
            }
        }
        usleep([action isEqual:@"open"] ? 450000 : 160000);
    }
    return [self refresh:current];
}

@end
