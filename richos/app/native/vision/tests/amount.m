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
        for (NSString *line in @[@"1234", @"$123", @"− 123", @"(123)", @"123%", @"Q4 USD 123",
                                @"Sales: 12 123", @"1,123", @"12.123", @"123 million", @"123.5"]) {
            assert(!completeAmount(line,@"123"));
        }
        assert(!completeAmount(@"Net sales: 48,242 (USD millions)",@"48,242"));
        assert(!completeAmount(@"Net sales: 48,242 (thousands)",@"48,242"));
        assert(!completeAmount(@"Duration: 2:35",@"35"));
        assert(completeAmount(@"Duration: 1m 23s",@"1m 23s"));
        assert(!completeAmount(@"Duration: 1m 23s",@"23s"));
        assert(!completeAmount(@"2h 30m",@"30m"));
        assert(!completeAmount(@"Score: 4 of 5",@"5"));
        assert(!completeAmount(@"Loss: – 123",@"123"));
        assert(!completeAmount(@"($1,234)",@"$1,234"));
        assert(!completeAmount(@"$1.2 million",@"$1.2"));
    }
}
