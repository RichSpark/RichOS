#import "Form.h"

static id attr(id element, CFStringRef name) {
    CFTypeRef value = NULL;
    if (!element || AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element,name,&value)) return nil;
    return CFBridgingRelease(value);
}

static BOOL inside(id element, CGRect region) {
    id p = attr(element,kAXPositionAttribute), s = attr(element,kAXSizeAttribute);
    CGRect rect;
    return p && s && CFGetTypeID((__bridge CFTypeRef)p)==AXValueGetTypeID() &&
        CFGetTypeID((__bridge CFTypeRef)s)==AXValueGetTypeID() &&
        AXValueGetValue((__bridge AXValueRef)p,kAXValueCGPointType,&rect.origin) &&
        AXValueGetValue((__bridge AXValueRef)s,kAXValueCGSizeType,&rect.size) &&
        !CGRectIsEmpty(rect) && CGRectContainsRect(region,rect);
}

@implementation RVForm {
    RVSelection *_target;
    NSArray *_fields, *_bound;
    NSString *_record;
    NSUInteger _attempts;
}

- (NSArray *)resolve:(NSUInteger)completed {
    if (![self->_target current] ||
        NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != _target.pid) return nil;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:_target.web];
    NSMutableDictionary *matches = [NSMutableDictionary new];
    id heading = nil;
    NSUInteger seen = 0;
    double end = NSProcessInfo.processInfo.systemUptime + .6;
    while (stack.count) {
        id element = stack.lastObject;
        [stack removeLastObject];
        if (++seen > 512 || NSProcessInfo.processInfo.systemUptime > end) return nil;
        NSString *role = attr(element,kAXRoleAttribute);
        if (!role || ([role isEqual:@"AXWebArea"] && element != _target.web) ||
            [role isEqual:@"AXSheet"] || [role isEqual:@"AXDialog"] ||
            [attr(element,kAXSubroleAttribute) isEqual:@"AXSecureTextField"]) return nil;
        if ([role isEqual:@"AXHeading"] && inside(element,_target.region)) {
            NSString *title = attr(element,kAXTitleAttribute);
            if (!title.length) title = attr(element,kAXDescriptionAttribute);
            if (!title.length) {
                NSArray *children = attr(element,kAXChildrenAttribute);
                if (children.count == 1 && [attr(children.firstObject,kAXRoleAttribute) isEqual:@"AXStaticText"])
                    title = attr(children.firstObject,kAXValueAttribute);
            }
            if (heading || ![title isEqual:_record]) return nil;
            heading = element;
        }
        if ([role isEqual:@"AXTextField"]) {
            NSString *label = attr(element,kAXTitleAttribute);
            if (!label.length) label = attr(element,kAXDescriptionAttribute);
            for (NSDictionary *field in _fields) {
                if (![label isEqual:field[@"name"]]) continue;
                Boolean writable = false;
                if (matches[label] || !inside(element,_target.region) ||
                    ![attr(element,kAXEnabledAttribute) isEqual:@YES] ||
                    ![attr(element,kAXWindowAttribute) isEqual:_target.window] ||
                    AXUIElementIsAttributeSettable((__bridge AXUIElementRef)element,kAXValueAttribute,&writable) ||
                    !writable) return nil;
                matches[label] = element;
            }
        }
        NSArray *children = attr(element,kAXChildrenAttribute);
        if (![children isKindOfClass:NSArray.class] || seen+stack.count+children.count > 512) return nil;
        [stack addObjectsFromArray:children];
    }
    if (!heading || matches.count != 2 || !_target.current) return nil;
    NSMutableArray *result = [NSMutableArray new];
    for (NSDictionary *field in _fields) {
        id element = matches[field[@"name"]];
        NSString *expected = field[result.count < completed ? @"to" : @"from"];
        if (![attr(element,kAXValueAttribute) isEqual:expected]) return nil;
        [result addObject:element];
    }
    [result addObject:heading];
    return result;
}

+ (instancetype)bind:(RVSelection *)target proposal:(NSDictionary *)proposal {
    RVForm *form = [RVForm new];
    form->_target = target;
    form->_fields = proposal[@"fields"];
    form->_record = proposal[@"record"];
    if (!target || form->_fields.count != 2 || !form->_record.length) return nil;
    form->_bound = [form resolve:0];
    return form->_bound ? form : nil;
}

- (BOOL)currentAfter:(NSUInteger)completed {
    return [_bound isEqual:[self resolve:completed]];
}

- (BOOL)enter:(NSUInteger)index live:(BOOL (^)(void))live {
    if (!live || index >= 2 || index != _attempts || !live()) {
        fprintf(stderr,"[richvision] field %lu inactive before check\n",index);
        return NO;
    }
    if (![self currentAfter:index]) {
        fprintf(stderr,"[richvision] field %lu lost original controls\n",index);
        return NO;
    }
    id field = _bound[index];
    NSString *value = _fields[index][@"to"];
    if (!live()) {
        fprintf(stderr,"[richvision] field %lu inactive before write\n",index);
        return NO;
    }
    _attempts++;
    AXError err = AXUIElementSetAttributeValue((__bridge AXUIElementRef)field,kAXValueAttribute,
                                              (__bridge CFStringRef)value);
    BOOL verified = err == kAXErrorSuccess && live() && [self currentAfter:index+1];
    if (!verified) fprintf(stderr,"[richvision] field %lu unconfirmed (AX %d)\n",index,err);
    return verified;
}
@end
