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
static NSArray<NSString *> *addressesIn(NSString *text);
// Whom a block names. The address can be beside the name it shows.
static NSString *person(id item) {
    NSString *shown=said(item);
    if (!shown.length || addressesIn(shown).count) return shown;
    for (id more in @[attr(item,kAXTitleAttribute) ?: @"",attr(item,kAXDescriptionAttribute) ?: @"",attr(item,kAXHelpAttribute) ?: @""]) {
        NSArray *address=[more isKindOfClass:NSString.class] ? addressesIn(more) : nil;
        if (address.count==1) return [NSString stringWithFormat:@"%@ <%@>",shown,address[0]];
    }
    return shown;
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
    for (id item in inside) if (item!=field && ![said(item) isEqual:value]) split(person(item),blocks);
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

// The draft is the smallest part of the window that holds both the button and a To
// field, in a chat app a field to write in. nil when that is not certain.
static NSArray *draftOf(id window, id pressed, BOOL chat) {
    id draft=pressed;
    for (int i=0;draft && i<40;i++) {
        NSArray *all=below(draft);
        if (!all) return nil;
        for (id item in all)
            if (chat ? [@[@"AXTextArea",@"AXTextField",@"AXComboBox"] containsObject:attr(item,kAXRoleAttribute) ?: @""] :
                isField(item) && primary(nameOf(item))) return all;
        draft=[draft isEqual:window] ? nil : attr(draft,kAXParentAttribute);
    }
    return nil;
}

NSArray<NSString *> *rvRecipients(id window, id pressed) {
    NSArray *all=draftOf(window,pressed,NO);
    if (!all) return nil;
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

// The name a recipient shows. An address says who it is only as an address.
static NSArray<NSString *> *called(NSString *text) {
    return letters([pattern(@"<?[^\\s<>]+@[^\\s<>]+>?") stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0,text.length) withTemplate:@""]);
}

// Whether ONE on the message is WHO the person named. An address they gave has to stand
// there. When they gave only a name, all of it has to.
static BOOL means(NSString *one, NSString *who) {
    NSString *known=addressesIn(who).firstObject;
    if (known) return [known isEqual:addressesIn(one).firstObject];
    NSArray *name=called(one), *words=letters(who);
    return words.count && words.count<=name.count && [[name subarrayWithRange:NSMakeRange(0,words.count)] isEqual:words];
}

BOOL rvExactly(NSArray<NSString *> *recipients, NSString *target, NSArray<NSString *> *asked) {
    if (!recipients.count || ![target isKindOfClass:NSString.class] || ![asked isKindOfClass:NSArray.class] || recipients.count!=asked.count) return NO;
    NSMutableSet *taken=[NSMutableSet set];
    for (NSString *one in recipients) {
        if (![folded(target) containsString:folded(addressesIn(one).firstObject ?: one)]) return NO;
        // Each is one they named and each they named is one of these. Where a name fits
        // two, nobody can say which.
        NSUInteger found=NSNotFound;
        for (NSUInteger i=0;i<asked.count;i++) {
            if (!means(one,asked[i])) continue;
            if (found!=NSNotFound || [taken containsObject:@(i)]) return NO;
            found=i;
        }
        if (found==NSNotFound) return NO;
        [taken addObject:@(found)];
    }
    return YES;
}

BOOL rvSame(NSString *a, NSString *b) {
    // Mail programs turn quotes and dashes into their own and begin a line with a capital.
    NSString *(^plain)(NSString *)=^(NSString *text) {
        NSDictionary *one=@{@"\u2018":@"'",@"\u2019":@"'",@"\u201c":@"\"",@"\u201d":@"\"",@"\u2013":@"-",@"\u2014":@"-",@"--":@"-",@"\u2026":@"...",@"\u200b":@""};
        for (NSString *key in one) text=[text stringByReplacingOccurrencesOfString:key withString:one[key]];
        return [[text.lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsJoinedByString:@""];
    };
    return [plain(a) isEqual:plain(b)];
}

NSString *rvWords(id field) {
    id value=attr(field,kAXValueAttribute);
    if ((value && ![value isKindOfClass:NSString.class]) || [value containsString:@"\ufffc"]) return nil;
    NSArray *inside=below(field);
    if (!inside) return nil;
    NSMutableArray *words=[NSMutableArray array];
    for (id item in inside) {
        NSString *role=attr(item,kAXRoleAttribute);
        if ([role isEqual:@"AXImage"]) return nil;
        if (item!=field && [role isEqual:@"AXStaticText"]) [words insertObject:said(item) atIndex:0];
    }
    return [value length] ? value : [words componentsJoinedByString:@"\n"];
}

NSArray *rvWritten(id window, id pressed, BOOL chat, NSMapTable *wrote) {
    NSArray *all=draftOf(window,pressed,chat);
    if (!all) return nil;
    NSMutableSet *to=[NSMutableSet set];
    if (!chat) for (id item in all) if (isField(item)) [to addObjectsFromArray:below(item) ?: @[]];
    NSMutableArray *fields=[NSMutableArray array];
    NSMutableSet *seen=[to mutableCopy];
    for (id item in all) {
        if ([seen containsObject:item]) continue;
        NSString *role=attr(item,kAXRoleAttribute), *text=said(item);
        BOOL field=[@[@"AXTextField",@"AXTextArea",@"AXComboBox"] containsObject:role ?: @""];
        // The text of a mail program is a page of its own.
        if (!field && [role isEqual:@"AXWebArea"]) {
            NSArray *inside=below(item);
            if (!inside) return nil;
            field=![to intersectsSet:[NSSet setWithArray:inside]] && ![inside containsObject:pressed];
        }
        if (!field) {
            // A file that hangs on the message stands there by its name.
            if (![role isEqual:@"AXWindow"] && [pattern(@"[^ ]\\.(pdf|docx?|xlsx?|pptx?|pages|numbers|key|csv|txt|rtf|zip|png|jpe?g|gif|heic|tiff?|webp|mov|mp4|mp3|m4a|wav|ics|vcf|eml)\\b")
                    firstMatchInString:text options:0 range:NSMakeRange(0,text.length)]) return nil;
            continue;
        }
        [seen addObjectsFromArray:below(item) ?: @[]];
        NSString *words=rvWords(item), *mine=[wrote objectForKey:item];
        if (!words) return nil;
        if (rvSame(words,@"")) continue;
        if (![mine isKindOfClass:NSString.class] || !rvSame(words,mine)) return nil;
        [fields addObject:item];
    }
    return fields.count ? fields : nil;
}
