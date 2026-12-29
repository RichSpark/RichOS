#import "Recipients.h"
#import "Ax.h"

static NSRegularExpression *pattern(NSString *text) {
    return [NSRegularExpression regularExpressionWithPattern:text options:NSRegularExpressionCaseInsensitive error:nil];
}
static BOOL whole(NSString *text, NSString *expression) {
    text=[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSTextCheckingResult *found=[pattern(expression) firstMatchInString:text options:0 range:NSMakeRange(0,text.length)];
    return found && found.range.location==0 && found.range.length==text.length;
}
// What a mail window writes beside or on such a field, whichever of the three.
static BOOL label(NSString *text) {
    return whole(text,@"(to|cc|bcc|cc ?[/,&]? ?bcc|add (to|cc|bcc))( ?(recipients?|field|address(es)?))? ?:?");
}
static BOOL primary(NSString *text) { return whole(text,@"to( ?(recipients?|field|address(es)?))? ?:?"); }

// Every element below ROOT, nil when there is more than can be read for certain.
static NSArray *below(id root) {
    NSMutableArray *all=[NSMutableArray array], *stack=[NSMutableArray arrayWithObject:root];
    double end=NSProcessInfo.processInfo.systemUptime+3;
    while (stack.count) {
        if (all.count>=3000 || NSProcessInfo.processInfo.systemUptime>end) return nil;
        id item=stack.lastObject;
        [stack removeLastObject];
        [all addObject:item];
        for (id child in attr(item,kAXChildrenAttribute)) [stack addObject:child];
    }
    return all;
}
static BOOL isField(id item) {
    return [@[@"AXTextField",@"AXTextArea",@"AXComboBox"] containsObject:attr(item,kAXRoleAttribute) ?: @""] && label(nameOf(item));
}
static NSString *said(id item) {
    for (id text in @[attr(item,kAXValueAttribute) ?: @"",attr(item,kAXTitleAttribute) ?: @"",attr(item,kAXDescriptionAttribute) ?: @""])
        if ([text isKindOfClass:NSString.class] && [text length]) return text;
    return @"";
}
static void split(NSString *text, NSMutableArray *into) {
    NSCharacterSet *space=[NSCharacterSet characterSetWithCharactersInString:@" \t\u00a0\u200b"];
    for (NSString *part in [text componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",;\n\r"]]) {
        NSString *one=[part stringByTrimmingCharactersInSet:space];
        if (one.length && ![into containsObject:one]) [into addObject:one];
    }
}

// What stands in one field, NO when a part of it cannot be read. Mail windows show
// an address as a small block. It is in the field's value as a mark without words,
// below the field or beside it on the same line. Whatever else is on that line
// counts as a recipient too, so nothing there goes unseen.
static BOOL gather(id field, NSArray *all, NSMutableArray *into) {
    NSString *value=attr(field,kAXValueAttribute);
    if (value && ![value isKindOfClass:NSString.class]) return NO;
    NSUInteger marks=[value componentsSeparatedByString:@"\ufffc"].count-(value ? 1 : 0);
    split([value stringByReplacingOccurrencesOfString:@"\ufffc" withString:@","] ?: @"",into);
    NSArray *inside=below(field);
    if (!inside) return NO;
    NSMutableArray *blocks=[NSMutableArray array];
    for (id item in inside) if (item!=field && ![said(item) isEqual:value]) split(said(item),blocks);
    if (marks>blocks.count) return NO;
    for (NSString *block in blocks) if (![into containsObject:block]) [into addObject:block];
    CGRect line=frameOf(field);
    if (CGRectIsEmpty(line)) return NO;
    for (id item in all) {
        CGRect at=frameOf(item);
        NSString *text=said(item);
        if (!text.length || label(text) || [inside containsObject:item] || isField(item) || CGRectIsEmpty(at) ||
            CGRectContainsRect(at,line) || CGRectGetMidY(at)<CGRectGetMinY(line) || CGRectGetMidY(at)>CGRectGetMaxY(line)) continue;
        // A sign such as a plus is no one. A word or an address could be.
        if ([text containsString:@"@"] || [text rangeOfCharacterFromSet:NSCharacterSet.uppercaseLetterCharacterSet].location!=NSNotFound) split(text,into);
    }
    return YES;
}

NSArray<NSString *> *rvRecipients(id window, id pressed) {
    // The draft is the smallest part of the window that holds both the button and
    // a To field.
    id draft=pressed;
    NSArray *all=nil;
    BOOL found=NO;
    for (int i=0;draft && i<40 && !found;i++) {
        if (!(all=below(draft))) return nil;
        for (id item in all) if (isField(item) && primary(nameOf(item))) found=YES;
        if (!found) draft=[draft isEqual:window] ? nil : attr(draft,kAXParentAttribute);
    }
    if (!found) return nil;
    NSMutableArray *to=[NSMutableArray array];
    int drafts=0;
    for (id item in all) {
        if (!isField(item)) continue;
        if (primary(nameOf(item)) && ++drafts>1) return nil;
        if (!gather(item,all,to)) return nil;
    }
    // A Cc or Bcc that is somewhere else in the window might belong to it.
    NSArray *everything=below(window);
    if (!everything) return nil;
    for (id item in everything) {
        if ([all containsObject:item] || !isField(item) || primary(nameOf(item))) continue;
        if (!gather(item,@[],to)) return nil;
    }
    return to.count ? to : nil;
}

NSArray<NSString *> *rvConversation(NSString *title) {
    if (![title isKindOfClass:NSString.class]) return nil;
    // "Dana Reed (DM) - Acme - Slack", "Dana and Kim".
    NSTextCheckingResult *end=[pattern(@" [-\u2013\u2014|\u00b7(]") firstMatchInString:title options:0 range:NSMakeRange(0,title.length)];
    if (end) title=[title substringToIndex:end.range.location];
    title=[pattern(@" (and|&) ") stringByReplacingMatchesInString:title options:0 range:NSMakeRange(0,title.length) withTemplate:@","];
    NSMutableArray *to=[NSMutableArray array];
    split(title,to);
    return to.count ? to : nil;
}

static NSArray<NSString *> *addressesIn(NSString *text) {
    NSMutableArray *all=[NSMutableArray array];
    [pattern(@"[a-z0-9._%+'-]+@[a-z0-9-]+(\\.[a-z0-9-]+)+") enumerateMatchesInString:text options:0 range:NSMakeRange(0,text.length)
        usingBlock:^(NSTextCheckingResult *match, NSMatchingFlags flags, BOOL *stop) {
            (void)flags; (void)stop;
            [all addObject:[text substringWithRange:match.range].lowercaseString];
        }];
    return all;
}
static NSString *folded(NSString *text) {
    return [text stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch locale:nil];
}
static NSArray<NSString *> *letters(NSString *text) {
    NSMutableArray *all=[NSMutableArray array];
    for (NSString *word in [text componentsSeparatedByCharactersInSet:NSCharacterSet.letterCharacterSet.invertedSet]) if (word.length) [all addObject:folded(word)];
    return all;
}

// "Dana" is Dana Reed and "Dana Reed" is Dana. Neither is Dana Smith.
static BOOL answers(NSArray<NSString *> *a, NSArray<NSString *> *b) {
    NSUInteger n=MIN(a.count,b.count);
    return n && [[a subarrayWithRange:NSMakeRange(0,n)] isEqual:[b subarrayWithRange:NSMakeRange(0,n)]];
}

// The name beside an address, or the address's own first part.
static NSArray<NSString *> *called(NSString *text) {
    NSString *shown=[pattern(@"<?[^\\s<>]+@[^\\s<>]+>?") stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0,text.length) withTemplate:@""];
    NSArray *name=letters(shown);
    return name.count ? name : letters([addressesIn(text).firstObject componentsSeparatedByString:@"@"].firstObject ?: @"");
}

BOOL rvExactly(NSArray<NSString *> *recipients, NSString *target, NSArray<NSString *> *asked) {
    if (!recipients.count || ![target isKindOfClass:NSString.class] || ![asked isKindOfClass:NSArray.class]) return NO;
    NSMutableArray *open=[asked mutableCopy];
    for (NSString *one in recipients) {
        NSString *address=addressesIn(one).firstObject, *found=nil;
        if (![folded(target) containsString:folded(address ?: one)]) return NO;
        for (NSString *who in open) {
            // Two addresses have to be the same. Otherwise the name decides.
            NSString *known=addressesIn(who).firstObject;
            if (known && address ? [known isEqual:address] : answers(called(one),called(who))) { found=who; break; }
        }
        if (!found) return NO;
        [open removeObjectAtIndex:[open indexOfObject:found]];
    }
    return !open.count;
}
