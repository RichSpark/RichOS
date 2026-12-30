#import "Allow.h"

static NSMutableDictionary *kept;
static bool (*keep)(const char *);

static NSString *clockWords(double when) {
    NSDateFormatter *words=[NSDateFormatter new];
    words.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    words.dateFormat=@"h:mm a";
    return [words stringFromDate:[NSDate dateWithTimeIntervalSince1970:when]];
}
static double now(void) { return NSDate.date.timeIntervalSince1970; }

@implementation RVAllow

+ (void)load:(NSString *)saved save:(bool (*)(const char *))save {
    id read=saved ? [NSJSONSerialization JSONObjectWithData:[saved dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
    @synchronized (self) {
        kept=[read isKindOfClass:NSDictionary.class] ? [read mutableCopy] : [NSMutableDictionary dictionary];
        keep=save;
    }
}

// Only what is written down counts. A change that cannot be saved is none.
+ (BOOL)change:(NSDictionary *)values {
    @synchronized (self) {
        NSMutableDictionary *next=[kept ?: @{} mutableCopy];
        [next addEntriesFromDictionary:values];
        if ([next isEqual:kept]) return YES;
        NSData *bytes=[NSJSONSerialization dataWithJSONObject:next options:0 error:nil];
        NSString *text=bytes ? [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] : nil;
        if (!text || !keep || !keep(text.UTF8String)) return NO;
        kept=next;
        return YES;
    }
}
+ (BOOL)set:(id)value for:(NSString *)key { return [self change:@{key:value}]; }
+ (id)get:(NSString *)key kind:(Class)kind {
    @synchronized (self) { return [kept[key] isKindOfClass:kind] ? kept[key] : nil; }
}

// The end of the time given, 0 when none runs. The card gives at most a day, so
// a later end is none of ours: the clock was set back or the file was changed.
+ (double)end {
    double end=[[self get:@"until" kind:NSNumber.class] doubleValue], left=end-now();
    return left>0 && left<=24*3600+60 ? end : 0;
}
+ (BOOL)always { return [[self get:@"always" kind:NSNumber.class] boolValue]; }
+ (BOOL)given { return self.always || self.end>0; }

+ (void)pressed:(NSInteger)row {
    if (row==2) [self change:@{@"always":@NO,@"until":@(now()+self.length*(self.hours ? 3600 : 60))}];
    if (row==3) [self change:@{@"always":@YES}];
}
+ (BOOL)askEachJob {
    return [self change:@{@"always":@NO,@"until":@0}];
}
+ (NSDictionary *)state {
    double end=self.always ? 0 : self.end;
    return @{@"allowed":self.always ? @"always" : end ? @"time" : @"no",@"until":end ? clockWords(end) : @"",
        @"seconds":@(end ? ceil(end-now()) : 0),@"show":self.show};
}

+ (NSString *)show {
    NSString *what=[self get:@"show" kind:NSString.class];
    return [@[@"bar",@"nothing"] containsObject:what ?: @""] ? what : @"popup";
}
+ (BOOL)setShow:(NSString *)what {
    if (![@[@"popup",@"bar",@"nothing"] containsObject:what ?: @""]) return NO;
    [self set:what for:@"show"];
    return YES;
}
static NSPoint held;
static BOOL holding;
+ (BOOL)place:(NSPoint *)corner {
    if (holding) { *corner=held; return YES; }
    NSArray *at=[self get:@"place" kind:NSArray.class];
    if (at.count!=2 || ![at[0] isKindOfClass:NSNumber.class] || ![at[1] isKindOfClass:NSNumber.class]) return NO;
    *corner=NSMakePoint([at[0] doubleValue],[at[1] doubleValue]);
    return YES;
}
+ (void)holdPlace:(NSPoint)corner { held=corner; holding=YES; }
+ (void)keepPlace {
    if (!holding) return;
    holding=NO;
    [self set:@[@(round(held.x)),@(round(held.y))] for:@"place"];
}

+ (BOOL)hours { return ![[self get:@"unit" kind:NSString.class] isEqual:@"minutes"]; }
+ (NSInteger)lengthIn:(BOOL)hours {
    NSInteger n=[[self get:hours ? @"hours" : @"minutes" kind:NSNumber.class] integerValue];
    return MIN(hours ? 24 : 99,n>0 ? n : (hours ? 2 : 30));
}
+ (NSInteger)length { return [self lengthIn:self.hours]; }
// 0 keeps the number last chosen in that unit.
+ (void)setLength:(NSInteger)length hours:(BOOL)hours {
    [self set:hours ? @"hours" : @"minutes" for:@"unit"];
    [self set:@(length ? MAX(1,MIN(hours ? 24 : 99,length)) : [self lengthIn:hours]) for:hours ? @"hours" : @"minutes"];
}
+ (NSString *)lengthWords {
    NSString *unit=self.hours ? @"hour" : @"minute";
    return [NSString stringWithFormat:@"%ld %@%@",(long)self.length,unit,self.length==1 ? @"" : @"s"];
}
+ (NSString *)lengthEnds { return clockWords(now()+self.length*(self.hours ? 3600 : 60)); }
@end
