// What the person allowed, across a restart. No window and no settings file.
#import "../Allow.h"
#import <assert.h>

static NSString *saved;
static bool full;
static bool save(const char *text) { if (!full) saved=@(text); return !full; }
static void again(void) { [RVAllow load:saved save:save]; }
static void written(NSString *text) { saved=text; again(); }

int main(void) { @autoreleasepool {
    double now=NSDate.date.timeIntervalSince1970;
    written(nil);
    assert(!RVAllow.given && [RVAllow.state[@"allowed"] isEqual:@"no"] && [RVAllow.show isEqual:@"popup"]);
    [RVAllow pressed:1];
    assert(!RVAllow.given && !saved);

    // Two hours the first time, then the last one chosen.
    assert([RVAllow.lengthWords isEqual:@"2 hours"]);
    [RVAllow pressed:2];
    again();
    double left=[RVAllow.state[@"seconds"] doubleValue];
    assert(RVAllow.given && left>7100 && left<=7201 && [RVAllow.state[@"until"] hasSuffix:@"M"]);
    assert([RVAllow.state[@"until"] isEqual:RVAllow.lengthEnds] || left<7200);
    [RVAllow setLength:0 hours:NO];
    assert([RVAllow.lengthWords isEqual:@"30 minutes"]);
    [RVAllow setLength:45 hours:NO];
    [RVAllow setLength:0 hours:YES];
    [RVAllow setLength:1 hours:YES];
    assert([RVAllow.lengthWords isEqual:@"1 hour"]);
    [RVAllow setLength:0 hours:NO];
    again();
    assert([RVAllow.lengthWords isEqual:@"45 minutes"]);
    [RVAllow setLength:500 hours:NO];
    assert(RVAllow.length==99);
    [RVAllow setLength:30 hours:YES];
    assert(RVAllow.length==24);

    [RVAllow pressed:3];
    again();
    assert(RVAllow.given && [RVAllow.state[@"allowed"] isEqual:@"always"]);
    full=true;
    assert(![RVAllow askEachJob] && RVAllow.given && [RVAllow.state[@"allowed"] isEqual:@"always"]);
    full=false;
    assert([RVAllow askEachJob] && !RVAllow.given);
    again();
    assert(!RVAllow.given);

    // A time that ran out, one no card gives and what is not ours.
    written([NSString stringWithFormat:@"{\"until\":%f}",now-1]);
    assert(!RVAllow.given);
    written([NSString stringWithFormat:@"{\"until\":%f}",now+3*86400]);
    assert(!RVAllow.given);
    for (NSString *odd in @[@"",@"[]",@"{\"always\":\"yes\"}",@"{\"always\":null,\"until\":\"9\"}",@"{\"show\":7,\"place\":[1]}"]) {
        written(odd);
        NSPoint at;
        assert(!RVAllow.given && [RVAllow.show isEqual:@"popup"] && ![RVAllow place:&at]);
    }

    // The popup as it was left.
    written(nil);
    assert([RVAllow setShow:@"bar"] && ![RVAllow setShow:@"always"]);
    [RVAllow holdPlace:NSMakePoint(700.4,500)];
    [RVAllow keepPlace];
    again();
    NSPoint at;
    assert([RVAllow.show isEqual:@"bar"] && [RVAllow place:&at] && at.x==700 && at.y==500);
    puts("allow: once, for a time, always, ended, across a restart");
}}
