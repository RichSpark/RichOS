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
// Which of the three it is, nil when one field stands for more than one.
static NSString *which(NSString *text) {
    for (NSString *one in @[@"to",@"cc",@"bcc"])
        if (whole(text,[NSString stringWithFormat:@"(add )?%@( ?(recipients?|field|address(es)?))? ?:?",one])) return one;
    return nil;
}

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
static NSString *const subject=@"(add a )?subject ?:?";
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

// The draft PRESSED is in: the smallest part of the window that holds both it and a To
// field. nil when that is not certain.
static NSArray *draftOf(id window, id pressed) {
    id draft=pressed;
    for (int i=0;draft && i<40;i++) {
        NSArray *all=below(draft);
        if (!all) return nil;
        for (id item in all)
            if (isField(item) && primary(nameOf(item))) return all;
        draft=[draft isEqual:window] ? nil : attr(draft,kAXParentAttribute);
    }
    return nil;
}

NSDictionary<NSString *, NSArray<NSString *> *> *rvRecipients(id window, id pressed) {
    NSArray *all=draftOf(window,pressed);
    if (!all) return nil;
    BOOL email=NO;
    for (id item in all)
        if ([attr(item,kAXRoleAttribute) isEqual:@"AXTextField"] && whole(nameOf(item),subject)) email=YES;
    if (!email) return nil;
    NSDictionary *to=@{@"to":[NSMutableArray array],@"cc":[NSMutableArray array],@"bcc":[NSMutableArray array]};
    NSMutableArray *unclear=[NSMutableArray array];
    int drafts=0;
    for (id item in all) {
        if (!isField(item)) continue;
        if (primary(nameOf(item)) && ++drafts>1) return nil;
        if (!gather(item,all,to[which(nameOf(item)) ?: @""] ?: unclear)) return nil;
    }
    // A Cc or Bcc somewhere else in the window belongs to another message when it stands
    // with a To field apart from this one. Otherwise nobody can tell whose it is.
    NSArray *everything=below(window);
    if (!everything) return nil;
    for (id item in everything) {
        if ([all containsObject:item] || !isField(item) || primary(nameOf(item))) continue;
        NSArray *other=draftOf(window,item);
        if (other && ![other containsObject:pressed]) continue;
        if (!gather(item,@[],unclear)) return nil;
    }
    // Nor can anyone tell what an address in a field without such a name is.
    NSString *known=[[[to.allValues valueForKeyPath:@"@unionOfArrays.self"] componentsJoinedByString:@" "] lowercaseString];
    for (id item in all) {
        NSString *role=attr(item,kAXRoleAttribute);
        if (![@[@"AXTextField",@"AXComboBox"] containsObject:role ?: @""] || isField(item) || whole(nameOf(item),subject)) continue;
        for (NSString *address in addressesIn(said(item))) if (![known containsString:address]) return nil;
    }
    return unclear.count ? nil : to;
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

BOOL rvExactly(NSDictionary<NSString *, NSArray<NSString *> *> *recipients, NSString *target, NSDictionary *asked) {
    if (!recipients || ![target isKindOfClass:NSString.class] || ![asked isKindOfClass:NSDictionary.class]) return NO;
    NSMutableSet *taken=[NSMutableSet set];
    for (NSString *field in recipients) {
        if (recipients[field].count!=[asked[field] count]) return NO;
        for (NSString *one in recipients[field]) {
            if (![folded(target) containsString:folded(addressesIn(one).firstObject ?: one)]) return NO;
            // Each is one they named for this field and each they named is one of these.
            // Where a name fits two, nobody can say which.
            NSString *found=nil;
            for (NSString *meant in recipients) for (NSUInteger i=0;i<[asked[meant] count];i++) {
                if (!means(one,asked[meant][i])) continue;
                if (found || ![meant isEqual:field]) return NO;
                found=[NSString stringWithFormat:@"%@ %lu",meant,(unsigned long)i];
            }
            if (!found || [taken containsObject:found]) return NO;
            [taken addObject:found];
        }
    }
    return taken.count>0;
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

NSArray *rvWritten(id window, id pressed, NSMapTable *wrote) {
    NSArray *all=draftOf(window,pressed);
    if (!all) return nil;
    NSMutableSet *to=[NSMutableSet set];
    for (id item in all) if (isField(item)) [to addObjectsFromArray:below(item) ?: @[]];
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
            // Anything that could be a file on the message: a name with an ending,
            // whatever ending it is, or a size.
            text=[pattern(@"<?[^\\s<>]+@[^\\s<>]+>?") stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0,text.length) withTemplate:@""];
            if (![role isEqual:@"AXWindow"] && [pattern(@"[^\\s.]\\.[a-z0-9_-]{1,12}(?![\\w.])|\\d ?(bytes?|[kmg]i?b|k)\\b")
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
