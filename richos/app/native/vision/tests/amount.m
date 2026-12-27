#import "../Amount.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        for (NSString *label in @[@"2025", @"2026", @"Q4", @"Store 12", @"Net sales"]) {
            for (int i = 1; i <= 50; i++) {
                NSString *line = [NSString stringWithFormat:@"%@: %d",label,i];
                assert(completeAmount(line,@(i).stringValue));
            }
        }
        for (NSArray *pair in @[
            @[@"Net sales: $48,242 (+12%)", @"$48,242"], @[@"48,242 (43.6%)", @"48,242"],
            @[@"2026 48,242", @"48,242"], @[@"Q4 48,242", @"48,242"],
            @[@"Sales: ($1,234)", @"($1,234)"], @[@"Q4 USD 123", @"USD 123"],
            @[@"Net sales: 48,242 (USD millions)", @"48,242 (USD millions)"],
            @[@"Net sales: 48,242 (thousands)", @"48,242 (thousands)"],
            @[@"Duration: 2:35", @"2:35"], @[@"Area: 1,234 m²", @"1,234 m²"],
            @[@"38 hours", @"38 hours"], @[@"$1.2 million", @"$1.2 million"]
        ]) assert(completeAmount(pair[0],pair[1]));
        for (NSString *tail in @[@"(+12% vs Q3)", @"(12% of total)", @"(+$3,100)", @"(+12%)"]) {
            assert(completeAmount([@"Sales: $48,242 " stringByAppendingString:tail],@"$48,242"));
        }
        for (NSString *line in @[@"1234", @"5123", @"1,123", @"12.123", @"123,400", @"123.5"]) {
            assert(!completeAmount(line,@"123"));
        }
        assert(!completeAmount(@"$48,242 (+12% vs Q3)",@"$48,24"));
        assert(!completeAmount(@"Sales: 123",@""));
        assert(completeAmount(ocrText(@"Profit: -$812.65"),ocrText(@"−$812.65")));
        assert(!completeAmount(ocrText(@"Profit: $812.65"),ocrText(@"−$812.65")));
        assert(completeAmount(ocrText(@"Area: 1,234 m2"),ocrText(@"1,234 m²")));
        assert(completeAmount(figures(@"Expenses: 460 2015"),figures(@"Expenses: 460")));
        assert(!completeAmount(figures(@"Expenses: 1460 2015"),figures(@"Expenses: 460")));
        assert([figures(@"Dataset 1: 37") isEqual:figures(@"• Dotaset 1:37")]);
        assert([figures(@"Net sales: $1.2 million") isEqual:figures(@"$1.2 million")]);
        assert(![figures(@"Sales: 12 (+3%)") isEqual:figures(@"Sales: 12 (+5%)")]);
        assert(![figures(@"Duration: 2:35") isEqual:figures(@"Duration: 235")]);
        assert(![figures(@"Profit: 0.25") isEqual:figures(@"Profit: 0,25")]);
    }
}
