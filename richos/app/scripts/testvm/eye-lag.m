// eye-lag - run IN THE GUEST, compiled on the host: how far behind the pointer is RichVision's eye?
//
//   clang -fobjc-arc -framework AppKit eye-lag.m -o eye-lag
//   eye-lag X0,Y0 X1,Y1 [--speed POINTS_PER_SECOND]
//
// Moves the pointer the way a mouse reports it (125 a second at the HID tap, default 900 points a
// second) from one point to the other and reads, about a thousand times a second, where macOS has the
// eye's window (the only RichOS window above the menus, layer 1000). For each new place of the eye it
// takes the time since the pointer was at the matching place. One JSON line: the places seen and the
// median and longest delay in milliseconds. A frame of a 60 Hz display is 16.7 ms.
// Exit 1 when no eye is on the screen, 2 anywhere but a virtual machine or for a bad argument.
#import <AppKit/AppKit.h>
#import <sys/sysctl.h>

static double now(void) { return NSProcessInfo.processInfo.systemUptime; }
static BOOL eye(CGRect *box) {
    for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID)))
        if ([w[(id)kCGWindowLayer] intValue] == 1000 && [[w[(id)kCGWindowOwnerName] lowercaseString] hasPrefix:@"richos"])
            return CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], box);
    return NO;
}

int main(int argc, const char **argv) { @autoreleasepool {
    int vm = 0; size_t size = sizeof vm;
    CGPoint a, b; double speed = 900;
    if (sysctlbyname("kern.hv_vmm_present", &vm, &size, NULL, 0) || !vm) { fputs("eye-lag: only in a virtual machine\n", stderr); return 2; }
    if (argc < 3 || sscanf(argv[1], "%lf,%lf", &a.x, &a.y) != 2 || sscanf(argv[2], "%lf,%lf", &b.x, &b.y) != 2) return 2;
    if (argc == 5 && !strcmp(argv[3], "--speed")) speed = atof(argv[4]);
    double length = hypot(b.x-a.x, b.y-a.y);
    int steps = (int)(length/speed*125);
    if (steps < 10 || speed <= 0) return 2;
    CGRect box;
    NSMutableArray *posted = [NSMutableArray array], *seen = [NSMutableArray array];
    double start = now(), last = NAN;
    for (int i = 0; i <= steps; i++) {
        CGPoint p = CGPointMake(a.x+(b.x-a.x)*i/steps, a.y+(b.y-a.y)*i/steps);
        CGEventRef move = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, p, kCGMouseButtonLeft);
        [posted addObject:@[@(now()), @(p.x)]];
        CGEventPost(kCGHIDEventTap, move);
        CFRelease(move);
        while (now() < start+(i+1)/125.) {
            if (eye(&box) && box.origin.x != last) { last = box.origin.x; [seen addObject:@[@(now()), @(last)]]; }
            usleep(400);
        }
    }
    usleep(200000);
    if (!eye(&box) || seen.count < 5) { fputs("eye-lag: no eye on the screen\n", stderr); return 1; }
    double offset = box.origin.x-b.x;
    NSMutableArray *late = [NSMutableArray array];
    for (NSArray *place in seen) {
        double x = [place[1] doubleValue]-offset, best = 1e9, when = 0;
        for (NSArray *p in posted) if (fabs([p[1] doubleValue]-x) < best) { best = fabs([p[1] doubleValue]-x); when = [p[0] doubleValue]; }
        if (best <= length/steps) [late addObject:@(([place[0] doubleValue]-when)*1000)];
    }
    [late sortUsingSelector:@selector(compare:)];
    if (!late.count) return 1;
    printf("{\"places\": %lu, \"median_ms\": %.1f, \"longest_ms\": %.1f}\n", (unsigned long)late.count,
           [late[late.count/2] doubleValue], [late.lastObject doubleValue]);
    return 0;
}}
