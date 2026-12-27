#pragma once
#import <Foundation/Foundation.h>

// Try every occurrence. A digit or a decimal/grouping separator followed
// by another digit belongs to the same number, on either side.
static BOOL completeAmount(NSString *line, NSString *amount) {
    NSString *pattern = [NSString stringWithFormat:@"(?<!\\d)(?<!\\d[.,])%@(?![.,]?\\d)",
                         [NSRegularExpression escapedPatternForString:amount]];
    return amount.length && [line rangeOfString:pattern options:NSRegularExpressionSearch].location != NSNotFound;
}

// Vision prints minus as a hyphen and can flatten superscripts.
// Only compare in this form. Never change the text used in the draft.
static NSString *ocrText(NSString *text) {
    return [text.precomposedStringWithCompatibilityMapping stringByReplacingOccurrencesOfString:@"−" withString:@"-"];
}

// OCR can split or misspell the label. Compare the figures in order.
static NSString *figures(NSString *line) {
    return [[line stringByReplacingOccurrencesOfString:@"(?:[^\\d.,]|(?<!\\d)[.,]|[.,](?!\\d))+"
        withString:@" " options:NSRegularExpressionSearch range:NSMakeRange(0,line.length)]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}
