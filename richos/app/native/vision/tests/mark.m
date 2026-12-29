#undef NDEBUG
#import <assert.h>
#import "../Mark.m"

static BOOL found(NSString *line, NSString *phrase) {
    NSString *seen = normalized(line);
    assert(seen.length == line.length);
    return [literalPhrase(phrase) numberOfMatchesInString:seen options:0 range:NSMakeRange(0,seen.length)] == 1;
}

int main(void) {
    @autoreleasepool {
        // Vision reads old-style figures this way.
        assert(found(@"An invoice not paid within 3o days bears interest", @"within 30 days"));
        assert(found(@"in a run of 5,ooo copies", @"5,000 copies"));
        assert(found(@"1oo copies", @"100 copies"));
        assert(!found(@"within 160 days", @"60 days"));
        assert(!found(@"within 36 days", @"30 days"));
        assert(!found(@"a 5oz jar", @"50z jar"));
        assert(found(@"14 days’ written notice", @"14 days' written notice"));
    }
}
