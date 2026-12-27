#import "../Amount.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        for (NSArray *pair in @[
            @[@"Net sales: $48,242 (+12%)", @"$48,242"], @[@"48,242 (43.6%)", @"48,242"],
            @[@"2026 48,242", @"48,242"], @[@"Q4 48,242", @"48,242"],
            @[@"Sales: ($1,234)", @"($1,234)"], @[@"Q4 USD 123", @"USD 123"],
            @[@"38 hours", @"38 hours"], @[@"$1.2 million", @"$1.2 million"]
        ]) assert(completeAmount(pair[0],pair[1]));
        for (NSString *line in @[@"1234", @"$123", @"− 123", @"(123)", @"123%", @"Q4 USD 123",
                                @"Sales: 12 123", @"1,123", @"12.123", @"123 million", @"123.5"]) {
            assert(!completeAmount(line,@"123"));
        }
        assert(!completeAmount(@"($1,234)",@"$1,234"));
        assert(!completeAmount(@"$1.2 million",@"$1.2"));
    }
}
