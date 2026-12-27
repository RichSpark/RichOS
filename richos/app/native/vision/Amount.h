#pragma once
#import <Foundation/Foundation.h>

// Match a whole printed value, including its sign, units and scale. A
// year or quarter before it and a separate share after it are common.
static BOOL completeAmount(NSString *text, NSString *amount) {
    if (!amount.length) return NO;
    NSRange hit = [text rangeOfString:amount options:NSLiteralSearch];
    if (hit.location == NSNotFound) return NO;
    NSCharacterSet *space = NSCharacterSet.whitespaceCharacterSet;
    NSString *after = [[text substringFromIndex:NSMaxRange(hit)] stringByTrimmingCharactersInSet:space];
    if (after.length && ![after hasPrefix:@"("] && ![after hasPrefix:@"|"]) return NO;
    if (!hit.location) return YES;
    unichar last = [text characterAtIndex:hit.location-1];
    if (![space characterIsMember:last] && last != ':') return NO;
    NSString *lead = [[text substringToIndex:hit.location] stringByTrimmingCharactersInSet:space];
    if (!lead.length) return YES;
    NSString *end = [lead substringFromIndex:lead.length-1];
    if ([@".,(-−+$€£¥₹₩₽" containsString:end]) return NO;
    NSString *word = [lead componentsSeparatedByCharactersInSet:space].lastObject;
    if ([NSLocale.ISOCurrencyCodes containsObject:word]) return NO;
    // "12 345" may be one amount. "2026 48,242" and "Q4 48,242"
    // cannot be conventional space-grouped thousands.
    NSCharacterSet *digits = NSCharacterSet.decimalDigitCharacterSet;
    if (amount.length >= 3 && [amount rangeOfCharacterFromSet:digits.invertedSet
            options:0 range:NSMakeRange(0,3)].location == NSNotFound) {
        NSUInteger start = lead.length;
        while (start && [digits characterIsMember:[lead characterAtIndex:start-1]]) start--;
        if (start < lead.length && lead.length-start <= 3 &&
            (!start || ![NSCharacterSet.letterCharacterSet characterIsMember:[lead characterAtIndex:start-1]])) return NO;
    }
    return YES;
}
