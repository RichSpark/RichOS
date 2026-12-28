#import "Form.h"

static id attr(id element, CFStringRef name) {
    CFTypeRef value = NULL;
    if (!element || AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element,name,&value)) return nil;
    return CFBridgingRelease(value);
}

// Log only the stage of refusal. Never log text, a URL or an AX object.
static id unavailable(const char *reason) {
    fprintf(stderr,"[richvision] form check: %s\n", reason);
    return nil;
}

static CGRect bounds(id element) {
    id p = attr(element,kAXPositionAttribute), s = attr(element,kAXSizeAttribute);
    CGRect rect;
    return p && s && CFGetTypeID((__bridge CFTypeRef)p)==AXValueGetTypeID() &&
        CFGetTypeID((__bridge CFTypeRef)s)==AXValueGetTypeID() &&
        AXValueGetValue((__bridge AXValueRef)p,kAXValueCGPointType,&rect.origin) &&
        AXValueGetValue((__bridge AXValueRef)s,kAXValueCGSizeType,&rect.size) &&
        !CGRectIsEmpty(rect) ? rect : CGRectZero;
}
static BOOL inside(id element, CGRect region) {
    CGRect rect = bounds(element);
    return !CGRectIsEmpty(rect) && CGRectContainsRect(region,rect);
}

static NSString *label(id element) {
    id name = attr(element,kAXTitleAttribute);
    if (![name isKindOfClass:NSString.class] || ![name length]) name = attr(element,kAXDescriptionAttribute);
    return [name isKindOfClass:NSString.class] ? name : nil;
}

static NSString *headingText(id element) {
    NSString *text = label(element);
    if (text.length) return text;
    NSArray *children = attr(element,kAXChildrenAttribute);
    if (children.count != 1 || ![attr(children.firstObject,kAXRoleAttribute) isEqual:@"AXStaticText"]) return nil;
    id title = attr(children.firstObject,kAXValueAttribute);
    return [title isKindOfClass:NSString.class] ? title : nil;
}

static BOOL sameName(NSString *a, NSString *b) {
    return a.length && b.length && [a caseInsensitiveCompare:b] == NSOrderedSame;
}

// Only ignore presentational markers during discovery. "Phone (work)"
// and "Phone (home)" must stay distinct. Keep the full label for review.
static NSString *trimMarkers(NSString *text) {
    NSCharacterSet *markers = [NSCharacterSet characterSetWithCharactersInString:@" *:：＊\u00a0"];
    return [text stringByTrimmingCharactersInSet:markers];
}

static BOOL hinted(NSString *hint, NSString *name) {
    return hint.length <= 160 && sameName(trimMarkers(hint),trimMarkers(name));
}

static BOOL named(NSString *title, NSString *name) {
    if (!title.length || title.length > 160) return NO;
    NSString *base = trimMarkers(title);
    name = trimMarkers(name);
    while (base.length) {
        if (sameName(base,name)) return YES;
        NSUInteger end = base.length;
        for (NSString *suffix in @[@"(optional)",@"(required)",@" required question"]) {
            if ([base.lowercaseString hasSuffix:suffix]) {
                end -= suffix.length;
                break;
            }
        }
        if (end == base.length) break;
        base = trimMarkers([base substringToIndex:end]);
    }
    return NO;
}

static NSString *placeholder(id element) {
    id hint = attr(element,CFSTR("AXPlaceholderValue"));
    return [hint isKindOfClass:NSString.class] ? hint : nil;
}

// A caption may live on any node, even one with a different title. Only
// compare presentation text. If ruling out a collision would require reading
// an unrelated control's value, leave the hint unbound.
static BOOL excludesAttribute(id node, CFStringRef key, NSString *name) {
    CFTypeRef value = NULL;
    AXError result = AXUIElementCopyAttributeValue((__bridge AXUIElementRef)node,key,&value);
    if (result) return result == kAXErrorNoValue || result == kAXErrorAttributeUnsupported;
    id text = CFBridgingRelease(value);
    if ([text isKindOfClass:NSNumber.class]) return YES;
    return [text isKindOfClass:NSString.class] && !named(text,name);
}

static BOOL excludesName(id node, NSString *name, NSArray *candidates) {
    if (!excludesAttribute(node,kAXTitleAttribute,name) ||
        !excludesAttribute(node,kAXDescriptionAttribute,name)) return NO;
    // Candidate values are checked for emptiness after the credential guard.
    if ([candidates containsObject:node]) return YES;
    NSString *role = attr(node,kAXRoleAttribute);
    if ([role isEqual:@"AXTextField"] || [role isEqual:@"AXTextArea"])
        return [attr(node,kAXNumberOfCharactersAttribute) isEqual:@0];
    if (![@[@"AXWebArea",@"AXGroup",@"AXForm",@"AXHeading",@"AXStaticText"] containsObject:role])
        return NO;
    return excludesAttribute(node,kAXValueAttribute,name);
}

static BOOL editable(id element, NSString *name, RVSelection *target) {
    Boolean writable = false;
    return [attr(element,kAXRoleAttribute) isEqual:@"AXTextField"] &&
        ![attr(element,kAXSubroleAttribute) isEqual:@"AXSecureTextField"] &&
        ![attr(element,CFSTR("AXProtectedContent")) isEqual:@YES] &&
        [(label(element) ?: @"") isEqual:name] && inside(element,target.region) &&
        [attr(element,kAXEnabledAttribute) isEqual:@YES] &&
        [attr(element,kAXWindowAttribute) isEqual:target.window] &&
        !AXUIElementIsAttributeSettable((__bridge AXUIElementRef)element,kAXValueAttribute,&writable) && writable;
}

static BOOL selected(id field, NSString *old) {
    id value = attr(field,kAXSelectedTextRangeAttribute);
    CFRange range;
    return value && CFGetTypeID((__bridge CFTypeRef)value)==AXValueGetTypeID() &&
        AXValueGetValue((__bridge AXValueRef)value,kAXValueCFRangeType,&range) &&
        range.location==0 && range.length==(CFIndex)old.length &&
        (!old.length || [attr(field,kAXSelectedTextAttribute) isEqual:old]);
}

@implementation RVForm {
    RVSelection *_target;
    NSArray *_fields, *_bound, *_originals, *_labels, *_hints;
    NSArray *_headings, *_headingTexts;
    NSUInteger _next;
}

// Discover labels once. Never read values of unrelated controls, use
// coordinates to type, or resolve a replacement element after approval.
+ (instancetype)bind:(RVSelection *)target proposal:(NSDictionary *)proposal
               panel:(RVPanel *)panel safeLabel:(bool (*)(const char *))safeLabel live:(BOOL (^)(void))live {
    NSArray *fields = proposal[@"fields"];
    NSString *record = proposal[@"record"];
    if (!target || fields.count < 1 || fields.count > 6 || !live() || !target.current) return nil;
    if (NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != target.pid) return nil;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:target.web];
    NSMutableDictionary *matches = [NSMutableDictionary new];
    NSMutableDictionary *alternates = [NSMutableDictionary new];
    for (NSDictionary *field in fields) {
        matches[field[@"name"]] = [NSMutableArray new];
        alternates[field[@"name"]] = [NSMutableArray new];
    }
    NSMutableArray *selection = [NSMutableArray new];
    NSMutableArray *headings = [NSMutableArray new];
    NSMapTable *section = [NSMapTable strongToStrongObjectsMapTable];
    NSUInteger primary = 0, prefix = NSNotFound;
    NSUInteger seen = 0, visited = 0, forms = 0;
    double end = NSProcessInfo.processInfo.systemUptime + 3;
    while (stack.count) {
        id element = stack.lastObject;
        [stack removeLastObject];
        if (NSProcessInfo.processInfo.systemUptime > end || (++visited%32==0 && !live()))
            return unavailable("read limit");
        // Discard unrelated branches before applying the selection's limits.
        // Containers without geometry may still have visible children.
        CGRect rect = bounds(element);
        if (!CGRectIsEmpty(rect) && !CGRectIntersectsRect(rect,target.region)) continue;
        if (++seen > 1024) return unavailable("read limit");
        NSString *role = attr(element,kAXRoleAttribute);
        NSString *subrole = attr(element,kAXSubroleAttribute);
        if (!role || ([role isEqual:@"AXWebArea"] && element != target.web) ||
            [role isEqual:@"AXSheet"] || [role isEqual:@"AXDialog"] ||
            [subrole isEqual:@"AXSecureTextField"] || [attr(element,CFSTR("AXProtectedContent")) isEqual:@YES])
            return unavailable("sheet, frame or secure control");
        if (([role isEqual:@"AXForm"] || [subrole isEqual:@"AXLandmarkForm"]) && ++forms > 1)
            return unavailable("multiple forms");
        BOOL contained = !CGRectIsEmpty(rect) && CGRectContainsRect(target.region,rect);
        if (contained && [role isEqual:@"AXHeading"]) {
            if ([attr(element,kAXValueAttribute) isEqual:@1] && ++primary > 1)
                return unavailable("multiple record headings");
            [headings addObject:element];
        }
        if (contained && [role isEqual:@"AXTextField"]) {
            if (prefix == NSNotFound) prefix = headings.count;
            NSString *title = label(element);
            NSString *hint = placeholder(element);
            for (NSString *name in matches) {
                if (named(title,name)) [matches[name] addObject:element];
                else if (hinted(hint,name)) [alternates[name] addObject:element];
                else continue;
                if (headings.count) [section setObject:@(headings.count-1) forKey:element];
            }
        }
        [selection addObject:element];
        NSArray *children = attr(element,kAXChildrenAttribute);
        if (![children isKindOfClass:NSArray.class])
            return unavailable("incomplete tree");
        for (id child in children.reverseObjectEnumerator) [stack addObject:child];
    }
    if (!target.current || !live()) return unavailable("changed page");
    RVForm *form = [RVForm new];
    form->_target = target;
    form->_fields = fields;
    NSMutableArray *labels = [NSMutableArray new], *hints = [NSMutableArray new];
    NSMutableArray *bound = [NSMutableArray new], *originals = [NSMutableArray new], *rows = [NSMutableArray new];
    for (NSDictionary *field in fields) {
        NSString *name = field[@"name"];
        NSArray *options = matches[name];
        BOOL byHint = !options.count;
        if (byHint) {
            if (field[@"from"] || ![alternates[name] count]) return unavailable("no matching label");
            for (id node in selection) {
                if (NSProcessInfo.processInfo.systemUptime > end || !live()) return unavailable("read limit");
                if (!excludesName(node,name,alternates[name])) return unavailable("ambiguous placeholder");
            }
            // Never let a placeholder override a label or replace existing
            // text. Check the underlying label before reading even emptiness.
            options = alternates[name];
            for (id candidate in options) {
                NSString *title = label(candidate) ?: @"";
                if (title.length > 160 || [title rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
                    !safeLabel(title.UTF8String) || !editable(candidate,title,target))
                    return unavailable("unavailable placeholder");
                if (![attr(candidate,kAXValueAttribute) isEqual:@""]) return unavailable("placeholder not visible");
            }
        }
        if (!options.count || options.count>2 || !live()) return unavailable("missing or ambiguous field");
        for (id candidate in options)
            if (!editable(candidate,label(candidate) ?: @"",target)) return unavailable("unavailable field");
        id element = options.firstObject;
        NSString *position = nil;
        if (options.count == 2) {
            CGRect a=bounds(element), b=bounds(options.lastObject);
            if (CGRectIsEmpty(a) || CGRectIsEmpty(b) || CGRectIntersectsRect(a,b)) return unavailable("overlapping fields");
            BOOL vertical = CGRectGetMaxY(a)<=CGRectGetMinY(b) || CGRectGetMaxY(b)<=CGRectGetMinY(a);
            BOOL first = vertical ? a.origin.y < b.origin.y : a.origin.x < b.origin.x;
            NSString *one = vertical ? @"1 · Upper" : @"1 · Left";
            NSString *two = vertical ? @"2 · Lower" : @"2 · Right";
            NSInteger pick = [panel ask:[NSString stringWithFormat:@"Which “%@” field?",name]
                text:@"Two fields have this name. Choose one to review. Nothing has been entered."
                preview:nil buttons:@[one,two,@"Cancel"] while:live];
            if ((pick!=1 && pick!=2) || !live() || !target.current ||
                !CGRectEqualToRect(a,bounds(element)) || !CGRectEqualToRect(b,bounds(options.lastObject))) return nil;
            element = ((pick==1)==first) ? element : options.lastObject;
            position = pick==1 ? one : two;
            [panel progress:@"Checking the selection" text:@"Only on this Mac · Esc to interrupt"];
        }
        NSString *title = label(element) ?: @"";
        NSString *hint = byHint ? placeholder(element) : @"";
        if (byHint ? (!hinted(hint,name) || !safeLabel(title.UTF8String)) : !named(title,name))
            return unavailable("changed label");
        if (title.length>160 || [bound containsObject:element] ||
            [title rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound ||
            !editable(element,title,target)) return unavailable("changed control");
        [labels addObject:title];
        [hints addObject:hint];
        NSString *display = byHint ? hint : title;
        if (byHint && title.length) display = [NSString stringWithFormat:@"%@\n%@",title,hint];
        if (position) display = [NSString stringWithFormat:@"%@\n%@",display,position];
        NSString *now = attr(element,kAXValueAttribute);
        if (byHint && ![now isEqual:@""]) return unavailable("placeholder not visible");
        if (![now isKindOfClass:NSString.class] || now.length>160 ||
            [now rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound)
            return unavailable("unreadable value");
        BOOL unchanged = [now isEqual:field[@"to"]];
        if (!unchanged) form->_editMask |= 1u << rows.count;
        NSString *shown = now.length ? now : @"(empty)";
        if (field[@"from"] && ![now isEqual:field[@"from"]])
            shown = [NSString stringWithFormat:@"%@\nYou said “%@”",shown,field[@"from"]];
        [rows addObject:@[display,shown,unchanged ? @"Already so" : field[@"to"]]];
        [bound addObject:element];
        [originals addObject:now];
    }
    // A page title can be followed by the actual record name before
    // the first field. Preserve that context, then the selected sections.
    NSMutableIndexSet *keep = [NSMutableIndexSet indexSetWithIndexesInRange:
        NSMakeRange(0,headings.count <= 3 ? headings.count : prefix)];
    for (id field in bound) {
        NSNumber *index = [section objectForKey:field];
        if (index) [keep addIndex:index.unsignedIntegerValue];
    }
    [form bindHeadings:headings keep:keep record:record];
    form->_bound = [bound copy];
    form->_labels = [labels copy];
    form->_hints = [hints copy];
    form->_originals = [originals copy];
    form->_rows = [rows copy];
    [form skipMatching];
    return live() && [form currentAfter:0] ? form : nil;
}

// Only the display copy is shortened, never the binding.
- (void)bindHeadings:(NSArray *)headings keep:(NSIndexSet *)keep record:(NSString *)record {
    NSMutableArray *bound = [NSMutableArray new], *titles = [NSMutableArray new], *shown = [NSMutableArray new];
    BOOL identified = NO;
    NSUInteger limit = MAX(24,160 / MAX(keep.count,1));
    for (NSUInteger i=0;i<headings.count;i++) {
        BOOL chosen = [keep containsIndex:i];
        if (!chosen && !record) continue;
        id heading = headings[i];
        NSString *title = headingText(heading);
        if (!title.length) continue;
        BOOL requested = record && [title localizedCaseInsensitiveContainsString:record];
        if (!chosen && !requested) continue;
        [bound addObject:heading];
        [titles addObject:title];
        NSString *line = [[title componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet]
            componentsJoinedByString:@" "];
        if (!requested && line.length > limit) {
            NSRange range = [line rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,limit-1)];
            line = [[line substringWithRange:range] stringByAppendingString:@"…"];
        }
        if (sameName(line,record)) identified = YES;
        [shown addObject:line];
    }
    _headings = [bound copy];
    _headingTexts = [titles copy];
    if (shown.count) _recordRow = [shown componentsJoinedByString:@" · "];
    if (record && !identified) {
        NSString *requested = [NSString stringWithFormat:@"You said “%@”",record];
        _recordRow = _recordRow ? [NSString stringWithFormat:@"%@\n%@",_recordRow,requested] : requested;
    }
}

- (void)skipMatching {
    while (_next < _bound.count && !(_editMask & (1u << _next))) _next++;
}

- (BOOL)unchangedHint:(NSUInteger)i {
    NSString *hint = _hints[i];
    return !hint.length || [placeholder(_bound[i]) isEqual:hint];
}

- (BOOL)verify:(NSUInteger)completed checking:(NSUInteger)count {
    if (!_target.current || NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != _target.pid)
        return NO;
    for (NSUInteger i=0;i<_headings.count;i++)
        if (!inside(_headings[i],_target.region) || ![headingText(_headings[i]) isEqual:_headingTexts[i]]) return NO;
    for (NSUInteger i=0;i<count;i++) {
        id element = _bound[i];
        NSString *expected = i < completed ? _fields[i][@"to"] : _originals[i];
        if ((i >= completed && ![self unchangedHint:i]) || !editable(element,_labels[i],_target) ||
            ![attr(element,kAXValueAttribute) isEqual:expected])
            return NO;
    }
    return YES;
}

- (BOOL)currentAfter:(NSUInteger)completed {
    return [self verify:completed checking:_bound.count];
}


- (RVEntry)enter:(NSUInteger)index using:(RVControl *)control point:(void (^)(CGRect))point live:(BOOL (^)(void))live {
    if (!live || index >= _bound.count || index != _next || !live()) {
        fprintf(stderr,"[richvision] field %lu inactive before check\n",index);
        return RVNotEntered;
    }
    double started = NSProcessInfo.processInfo.systemUptime;
    if (![self currentAfter:index]) {
        fprintf(stderr,"[richvision] field %lu lost original controls\n",index);
        return RVNotEntered;
    }
    id field = _bound[index];
    AXUIElementRef element = (__bridge AXUIElementRef)field;
    NSString *old = _originals[index];
    NSString *value = _fields[index][@"to"];
    // WebKit can acknowledge AXValue on an unfocused input without
    // editing it. On a focused input it can emit a save for an empty
    // field before inserting the new value. Replace the exact selection
    // once instead. Focus and selection can themselves run page scripts.
    if (!live() || AXUIElementSetAttributeValue(element,kAXFocusedAttribute,kCFBooleanTrue)) return RVNotEntered;
    double until = NSProcessInfo.processInfo.systemUptime + .3;
    while (![attr(field,kAXFocusedAttribute) isEqual:@YES]) {
        if (!live() || NSProcessInfo.processInfo.systemUptime > until) return RVNotEntered;
        usleep(10000);
    }
    CFRange range = CFRangeMake(0,old.length);
    id selection = CFBridgingRelease(AXValueCreate(kAXValueCFRangeType,&range));
    if (!selection || ![self currentAfter:index] || !live() ||
        AXUIElementSetAttributeValue(element,kAXSelectedTextRangeAttribute,(__bridge CFTypeRef)selection)) return RVNotEntered;
    until = NSProcessInfo.processInfo.systemUptime + .3;
    while (!selected(field,old)) {
        if (!live() || NSProcessInfo.processInfo.systemUptime > until) {
            fprintf(stderr,"[richvision] field %lu selection not confirmed\n",index);
            return RVNotEntered;
        }
        usleep(10000);
    }
    // A validation message can move this same control after a prior edit.
    // Refresh its position for the guide. Require stability during delivery.
    CGRect rect = bounds(field);
    if (!CGRectContainsRect(_target.region,rect) || CGRectIsEmpty(rect)) return RVNotEntered;
    point(rect);
    _next++;
    [self skipMatching];
    if (![control replaceSelection:value process:_target.pid verified:^BOOL {
        return [self currentAfter:index] && live() && CGRectEqualToRect(bounds(field),rect) &&
            [attr(field,kAXFocusedAttribute) isEqual:@YES] &&
            selected(field,old);
    }]) {
        fprintf(stderr,"[richvision] field %lu stopped before insertion, armed=%d after %.3fs\n",
            index,control.readyForEntry,NSProcessInfo.processInfo.systemUptime-started);
        return RVNotEntered;
    }
    // Wait only for the acknowledged change. A third value, focus loss,
    // rebinding or takeover ends the operation without trying the input again.
    until = NSProcessInfo.processInfo.systemUptime + .5;
    while (live() && NSProcessInfo.processInfo.systemUptime < until) {
        NSString *seen = attr(field,kAXValueAttribute);
        if ([seen isEqual:value]) {
            // The page may update a later field as soon as the first saves.
            // Verify the edited value independently, then stop on conflict.
            if (![self verify:index+1 checking:index+1] || !live()) return RVUnconfirmed;
            for (NSUInteger i=index+1;i<_bound.count;i++)
                if (![self unchangedHint:i] || !editable(_bound[i],_labels[i],_target) ||
                    ![attr(_bound[i],kAXValueAttribute) isEqual:_originals[i]]) return RVConflict;
            if (_next < _bound.count && live()) [control verifiedField];
            return RVEntered;
        }
        if (![seen isEqual:old] || ![attr(field,kAXFocusedAttribute) isEqual:@YES]) break;
        usleep(10000);
    }
    fprintf(stderr,"[richvision] field %lu unconfirmed after insertion\n",index);
    return RVUnconfirmed;
}
@end
