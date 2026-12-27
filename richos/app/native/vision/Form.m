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

@implementation RVForm {
    RVSelection *_target;
    NSArray *_fields, *_bound;
    NSString *_record;
    NSUInteger _attempts;
}

- (NSArray *)resolve:(NSUInteger)completed checking:(NSUInteger)count {
    if (![self->_target current] ||
        NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != _target.pid) return unavailable("window or tab");
    NSMutableArray *stack = [NSMutableArray arrayWithObject:_target.web];
    NSMutableDictionary *matches = [NSMutableDictionary new];
    id heading = nil;
    NSMutableArray *other = [NSMutableArray array];
    NSUInteger seen = 0;
    // Before approval a background browser can be waking up. The
    // independent two-second input deadline still applies after Allow.
    double end = NSProcessInfo.processInfo.systemUptime + (_bound ? .6 : 2);
    while (stack.count) {
        id element = stack.lastObject;
        [stack removeLastObject];
        if (++seen > 512 || NSProcessInfo.processInfo.systemUptime > end) return unavailable("read limit");
        NSString *role = attr(element,kAXRoleAttribute);
        if (!role || ([role isEqual:@"AXWebArea"] && element != _target.web) ||
            [role isEqual:@"AXSheet"] || [role isEqual:@"AXDialog"] ||
            [attr(element,kAXSubroleAttribute) isEqual:@"AXSecureTextField"]) return unavailable("sheet, frame or secure control");
        if ([role isEqual:@"AXHeading"] && inside(element,_target.region)) {
            NSString *title = attr(element,kAXTitleAttribute);
            if (!title.length) title = attr(element,kAXDescriptionAttribute);
            if (!title.length) {
                NSArray *children = attr(element,kAXChildrenAttribute);
                if (children.count == 1 && [attr(children.firstObject,kAXRoleAttribute) isEqual:@"AXStaticText"])
                    title = attr(children.firstObject,kAXValueAttribute);
            }
            if (heading || ![title isEqual:_record]) return unavailable("record heading");
            heading = element;
        }
        if ([role isEqual:@"AXTextField"]) {
            NSString *label = attr(element,kAXTitleAttribute);
            if (!label.length) label = attr(element,kAXDescriptionAttribute);
            if (!_bound && inside(element,_target.region) && label.length && label.length <= 64 &&
                ![label isEqual:_fields[0][@"name"]] && ![label isEqual:_fields[1][@"name"]] && other.count < 3) {
                NSString *value = attr(element,kAXValueAttribute);
                if ([value isKindOfClass:NSString.class] && value.length && value.length <= 80)
                    [other addObject:@[label,value,@"Left as it is"]];
            }
            for (NSDictionary *field in _fields) {
                if (![label isEqual:field[@"name"]]) continue;
                Boolean writable = false;
                if (matches[label] || !inside(element,_target.region) ||
                    ![attr(element,kAXEnabledAttribute) isEqual:@YES] ||
                    ![attr(element,kAXWindowAttribute) isEqual:_target.window] ||
                    AXUIElementIsAttributeSettable((__bridge AXUIElementRef)element,kAXValueAttribute,&writable) ||
                    !writable) return unavailable("ambiguous or unavailable field");
                matches[label] = element;
            }
        }
        NSArray *children = attr(element,kAXChildrenAttribute);
        if (![children isKindOfClass:NSArray.class] || seen+stack.count+children.count > 512) return unavailable("incomplete tree");
        [stack addObjectsFromArray:children];
    }
    if (!heading || matches.count != 2 || !_target.current) return unavailable("missing controls or changed page");
    NSMutableArray *result = [NSMutableArray new];
    for (NSDictionary *field in _fields) {
        id element = matches[field[@"name"]];
        NSString *expected = field[result.count < completed ? @"to" : @"from"];
        if (result.count < count && ![attr(element,kAXValueAttribute) isEqual:expected]) return unavailable("unexpected field value");
        [result addObject:element];
    }
    if (!_bound) _untouched = [other copy];
    [result addObject:heading];
    return result;
}

+ (instancetype)bind:(RVSelection *)target proposal:(NSDictionary *)proposal {
    RVForm *form = [RVForm new];
    form->_target = target;
    form->_fields = proposal[@"fields"];
    form->_record = proposal[@"record"];
    if (!target || form->_fields.count != 2 || !form->_record.length) return nil;
    form->_bound = [form resolve:0 checking:2];
    return form->_bound ? form : nil;
}

- (BOOL)currentAfter:(NSUInteger)completed {
    return [_bound isEqual:[self resolve:completed checking:2]];
}

- (RVEntry)enter:(NSUInteger)index using:(RVControl *)control point:(void (^)(CGRect))point live:(BOOL (^)(void))live {
    if (!live || index >= 2 || index != _attempts || !live()) {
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
    NSString *old = _fields[index][@"from"];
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
    while (![attr(field,kAXSelectedTextAttribute) isEqual:old]) {
        if (!live() || NSProcessInfo.processInfo.systemUptime > until) {
            fprintf(stderr,"[richvision] field %lu selection not confirmed\n",index);
            return RVNotEntered;
        }
        usleep(10000);
    }
    CGRect rect = bounds(field);
    if (!CGRectContainsRect(_target.region,rect) || CGRectIsEmpty(rect)) return RVNotEntered;
    point(rect);
    _attempts++;
    if (![control replaceSelection:value process:_target.pid verified:^BOOL {
        return [self currentAfter:index] && live() && CGRectEqualToRect(bounds(field),rect) &&
            [attr(field,kAXFocusedAttribute) isEqual:@YES] &&
            [attr(field,kAXSelectedTextAttribute) isEqual:old];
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
            if (![_bound isEqual:[self resolve:index+1 checking:index+1]] || !live()) return RVUnconfirmed;
            if (index == 0 && ![attr(_bound[1],kAXValueAttribute) isEqual:_fields[1][@"from"]])
                return RVConflict;
            return RVEntered;
        }
        if (![seen isEqual:old] || ![attr(field,kAXFocusedAttribute) isEqual:@YES]) break;
        usleep(10000);
    }
    fprintf(stderr,"[richvision] field %lu unconfirmed after insertion\n",index);
    return RVUnconfirmed;
}
@end
