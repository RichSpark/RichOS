#pragma once
#import <Foundation/Foundation.h>

// A change or share can follow the value. Words in parentheses can
// change its magnitude, so "(thousands)" must be in the reading itself.
static BOOL separateFigure(NSString *tail) {
    return !tail.length || [tail rangeOfString:
        @"^(?:\\(\\s*[+−-]?\\s*\\d[\\d., ]*%?\\s*\\)|[+−-]\\s*\\d[\\d., ]*%)$"
        options:NSRegularExpressionSearch].location != NSNotFound;
}

static BOOL startsAmount(NSString *lead) {
    if (!lead.length) return YES;
    NSCharacterSet *space = NSCharacterSet.whitespaceCharacterSet;
    NSString *label = [lead stringByTrimmingCharactersInSet:space];
    if (!label.length) return YES;
    if ([label hasSuffix:@":"]) {
        // Preserve a duration such as 2:35. Labels like "2025: 25"
        // have a space, or a nonnumeric name such as "Orders:25".
        return lead.length > label.length ||
            [label rangeOfString:@"\\d:$" options:NSRegularExpressionSearch].location == NSNotFound;
    }
    if (![space characterIsMember:[lead characterAtIndex:lead.length-1]]) return NO;
    // A quantity already started after the label. Don't take just
    // the last component of "Duration: 1m 23s" or "4 of 5".
    if ([label rangeOfString:@"(?:^|:)\\s*\\d{1,3}[^\\d:][^:]*$"
                     options:NSRegularExpressionSearch].location != NSNotFound) return NO;
    NSString *word = [label componentsSeparatedByCharactersInSet:space].lastObject;
    if ([NSLocale.ISOCurrencyCodes containsObject:word]) return NO;
    // Don't cut a sign, currency, comparison or space-grouped number.
    // A quarter (Q4) or a year (2026) can precede the value.
    return [label rangeOfString:@"(?:[\\p{Sc}.(−–+~<>≤≥#-]|(?<![\\p{L}\\d])\\d{1,3})$"
                        options:NSRegularExpressionSearch].location == NSNotFound;
}

// The same digits may appear first in the series name or period.
static BOOL completeAmount(NSString *text, NSString *amount) {
    if (!amount.length) return NO;
    NSUInteger start = 0;
    while (start < text.length) {
        NSRange hit = [text rangeOfString:amount options:NSLiteralSearch
                                   range:NSMakeRange(start,text.length-start)];
        if (hit.location == NSNotFound) break;
        NSString *tail = [[text substringFromIndex:NSMaxRange(hit)]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (separateFigure(tail) && startsAmount([text substringToIndex:hit.location])) return YES;
        start = hit.location + 1;
    }
    return NO;
}
