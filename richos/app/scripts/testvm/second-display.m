// second-display — one or two more displays in the guest, for as long as this process runs.
//
// Run IN THE GUEST, compiled on the host:
//
//   clang -fobjc-arc -framework AppKit -framework CoreGraphics second-display.m -o second-display
//
//   second-display [--count 1|2] [--size WxH] [--left]
//   second-display --help
//
// Adds --count displays (default 1) of --size points (default 1280x800) beside the main display,
// to its right (or with --left, to its left), top edges level, through WindowServer's own virtual
// display: macOS treats it as a real attached display (its own menu bar, Dock rules, NSScreen,
// window frames on it). It prints one JSON line per display, the main one first:
//   {"display": ID, "main": true|false, "frame": [x, y, w, h]}
// in top-left screen coordinates, as ax.sh and System Events report windows, then keeps running.
// Ending the process (kill -TERM PID) removes the displays: that IS a display being disconnected,
// so a walk measures "the second display goes away" by stopping this process.
//
// Exit 2 with a sentence for a bad argument or anywhere but a virtual machine (kern.hv_vmm_present):
// it reconfigures the display arrangement, which is never done on a person's Mac. Exit 1 with a
// sentence when macOS refuses the display. Added for walking RichDesktop's parked windows and
// icons on two displays, which no committed tool could set up.
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <sys/sysctl.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property(nonatomic) unsigned int vendorID;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int serialNum;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(strong, nonatomic) NSString *name;
@property(strong, nonatomic) dispatch_queue_t queue;
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(strong, nonatomic) NSArray *modes;
@end

@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property(readonly, nonatomic) CGDirectDisplayID displayID;
@end

static CGVirtualDisplay *added[2];

static void usage(FILE *to) {
    fputs("usage: second-display [--count 1|2] [--size WxH] [--left]\n"
          "  Adds displays beside the main one in a virtual machine until killed; prints each display's\n"
          "  frame as a JSON line, the main display first. kill -TERM removes them (a disconnect).\n", to);
}

static int refuse(int code, const char *sentence) {
    fprintf(stderr, "second-display: %s\n", sentence);
    return code;
}

static void print(CGDirectDisplayID display) {
    CGRect b = CGDisplayBounds(display);
    printf("{\"display\": %u, \"main\": %s, \"frame\": [%.0f, %.0f, %.0f, %.0f]}\n", display,
           display == CGMainDisplayID() ? "true" : "false", b.origin.x, b.origin.y, b.size.width, b.size.height);
}

static CGVirtualDisplay *attach(unsigned int slot, unsigned int width, unsigned int height, double x) {
    Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    if (!descriptorClass || !displayClass || !modeClass || !settingsClass) return nil;
    CGVirtualDisplayDescriptor *descriptor = [descriptorClass new];
    descriptor.vendorID = 505;
    descriptor.productID = 4242;
    descriptor.serialNum = 4240 + slot;
    descriptor.name = [NSString stringWithFormat:@"Walk display %u", slot + 2];
    descriptor.maxPixelsWide = width;
    descriptor.maxPixelsHigh = height;
    descriptor.sizeInMillimeters = CGSizeMake(width * 25.4 / 110.0, height * 25.4 / 110.0);
    descriptor.queue = dispatch_get_main_queue();
    CGVirtualDisplay *display = [[displayClass alloc] initWithDescriptor:descriptor];
    id mode = [[modeClass alloc] initWithWidth:width height:height refreshRate:60];
    if (!display || !mode) return nil;
    CGVirtualDisplaySettings *settings = [settingsClass new];
    settings.modes = @[mode];
    if (![display applySettings:settings]) return nil;
    CGDisplayConfigRef config;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return nil;
    CGError result = CGConfigureDisplayOrigin(config, display.displayID, (int32_t)x, 0);
    if (result == kCGErrorSuccess) result = CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    else CGCancelDisplayConfiguration(config);
    return result == kCGErrorSuccess ? display : nil;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        int count = 1;
        unsigned int width = 1280, height = 800;
        BOOL left = NO;
        for (int i = 1; i < argc; i++) {
            if (!strcmp(argv[i], "--help") || !strcmp(argv[i], "-h")) { usage(stdout); return 0; }
            if (!strcmp(argv[i], "--left")) { left = YES; continue; }
            if (!strcmp(argv[i], "--count") && i + 1 < argc) {
                count = atoi(argv[++i]);
                if (count != 1 && count != 2) return refuse(2, "--count is 1 or 2");
                continue;
            }
            if (!strcmp(argv[i], "--size") && i + 1 < argc) {
                if (sscanf(argv[++i], "%ux%u", &width, &height) != 2 || width < 640 || height < 480 ||
                    width > 3840 || height > 2400) return refuse(2, "--size is WxH, from 640x480 to 3840x2400");
                continue;
            }
            usage(stderr);
            return refuse(2, "unknown or incomplete argument");
        }
        int guest = 0;
        size_t size = sizeof guest;
        if (sysctlbyname("kern.hv_vmm_present", &guest, &size, NULL, 0) != 0 || !guest)
            return refuse(2, "refusing outside a virtual machine: it changes the display arrangement");
        CGRect main = CGDisplayBounds(CGMainDisplayID());
        print(CGMainDisplayID());
        for (int i = 0; i < count; i++) {
            double x = left ? CGRectGetMinX(main) - (double)width * (i + 1) : CGRectGetMaxX(main) + (double)width * i;
            added[i] = attach((unsigned int)i, width, height, x);
            if (!added[i]) return refuse(1, "macOS did not attach the virtual display");
            print(added[i].displayID);
        }
        fflush(stdout);
        dispatch_main();
    }
}
