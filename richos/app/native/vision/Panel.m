#import "Panel.h"
#import <stdatomic.h>

@interface RVDrag : NSView
@property(nonatomic) NSPoint start;
@property(nonatomic) NSRect box;
@property(nonatomic,copy) void (^picked)(NSRect);
@end
@implementation RVDrag
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor]; }
- (void)mouseDown:(NSEvent *)event { self.start = event.locationInWindow; }
- (void)mouseDragged:(NSEvent *)event {
    NSPoint p = event.locationInWindow;
    self.box = NSIntegralRect(NSMakeRect(MIN(p.x,_start.x),MIN(p.y,_start.y),fabs(p.x-_start.x),fabs(p.y-_start.y)));
    self.needsDisplay = YES;
}
- (void)mouseUp:(NSEvent *)event {
    [self mouseDragged:event];
    self.picked([self.window convertRectToScreen:self.box]);
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    [[NSColor colorWithWhite:0 alpha:.28] set];
    NSRectFill(self.bounds);
    if (NSIsEmptyRect(_box)) return;
    NSRectFillUsingOperation(_box,NSCompositingOperationClear);
    [NSColor.whiteColor setFill];
    NSFrameRectWithWidth(_box,3);
    [[NSColor colorWithRed:.57 green:.41 blue:.06 alpha:1] setFill];
    NSFrameRectWithWidth(_box,2);
}
@end

static NSPanel *panel(void) {
    NSPanel *p = [[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,1,1)
        styleMask:NSWindowStyleMaskNonactivatingPanel | NSWindowStyleMaskBorderless
        backing:NSBackingStoreBuffered defer:NO];
    p.level = NSFloatingWindowLevel;
    p.becomesKeyOnlyIfNeeded = YES;
    p.hidesOnDeactivate = NO;
    p.releasedWhenClosed = NO;
    p.opaque = NO;
    p.backgroundColor = NSColor.clearColor;
    p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    return p;
}

static NSTextField *label(NSString *text, CGFloat width, BOOL title) {
    NSTextField *field = [NSTextField wrappingLabelWithString:text];
    field.font = [NSFont systemFontOfSize:title ? 18 : 16 weight:title ? NSFontWeightSemibold : NSFontWeightRegular];
    [field.widthAnchor constraintEqualToConstant:width].active = YES;
    field.preferredMaxLayoutWidth = width;
    return field;
}

@implementation RVPanel {
    NSPanel *_card;
    NSMutableArray<NSPanel *> *_overlays;
    atomic_long _choice;
    NSRect _screenArea;
}
- (void)choose:(NSButton *)button {
    if ([button.title isEqual:@"Stop"] || [button.title isEqual:@"Cancel"]) [self.control stopAll];
    if ([button.title isEqual:@"Allow once"] && ![self.control allowOnce]) [self.control stopAll];
    button.enabled = NO;
    [_card orderOut:nil];
    atomic_store(&_choice,button.tag);
}

- (void)clear {
    [_card orderOut:nil];
    _card = nil;
    for (NSPanel *window in _overlays) [window orderOut:nil];
    _overlays = nil;
}

- (void)show:(NSString *)title text:(NSString *)text preview:(NSData *)image buttons:(NSArray<NSString *> *)buttons {
    [self clear];
    atomic_store(&_choice,0);
    NSStackView *stack = [NSStackView stackViewWithViews:@[]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 10;
    stack.edgeInsets = NSEdgeInsetsMake(16,18,16,18);
    CGFloat width = buttons.count > 1 ? 380 : 300;
    [stack addArrangedSubview:label(title,width,YES)];
    [stack addArrangedSubview:label(_company,width,NO)];
    if (image) {
        NSImageView *preview = [NSImageView imageViewWithImage:[[NSImage alloc] initWithData:image]];
        preview.imageScaling = NSImageScaleProportionallyUpOrDown;
        [preview.widthAnchor constraintEqualToConstant:width].active = YES;
        [preview.heightAnchor constraintEqualToConstant:148].active = YES;
        [stack addArrangedSubview:preview];
    }
    [stack addArrangedSubview:label(text,width,NO)];
    NSStackView *row = [NSStackView stackViewWithViews:@[]];
    NSInteger index = 0;
    for (NSString *name in buttons) {
        NSButton *b = [NSButton buttonWithTitle:name target:self action:@selector(choose:)];
        b.tag = ++index;
        b.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
        b.controlSize = NSControlSizeLarge;
        [row addArrangedSubview:b];
    }
    [stack addArrangedSubview:row];
    NSSize size = stack.fittingSize;
    NSRect screen = NSScreen.mainScreen.visibleFrame;
    for (NSScreen *candidate in NSScreen.screens) if (NSIntersectsRect(_screenArea,candidate.frame)) screen = candidate.visibleFrame;
    NSRect box = NSMakeRect(NSMaxX(screen)-size.width-14,NSMaxY(screen)-size.height-14,size.width,size.height);
    if (NSIntersectsRect(box,_screenArea)) box.origin.x = NSMinX(screen)+14;
    if (NSIntersectsRect(box,_screenArea)) box.origin.y = NSMinY(screen)+14;
    if (NSIntersectsRect(box,_screenArea)) box.origin.x = NSMaxX(screen)-size.width-14;
    if (!NSContainsRect(screen,box) || (NSIntersectsRect(box,_screenArea) && buttons.count == 1)) {
        [self.control stopAll]; atomic_store(&_choice,-1); return;
    }
    _card = panel();
    _card.hasShadow = YES;
    stack.wantsLayer = YES;
    stack.layer.cornerRadius = 16;
    stack.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
    stack.layer.borderWidth = 2;
    stack.layer.borderColor = [NSColor colorWithRed:.65 green:.49 blue:.15 alpha:1].CGColor;
    _card.contentView = stack;
    [_card setFrame:box display:YES];
    [_card orderFrontRegardless];
}

- (NSInteger)wait:(BOOL (^)(void))current {
    double end = NSProcessInfo.processInfo.systemUptime + 180;
    while (!atomic_load(&_choice) && NSProcessInfo.processInfo.systemUptime < end && current()) usleep(30000);
    NSInteger result = atomic_load(&_choice);
    return current() ? result : -1;
}

- (NSInteger)ask:(NSString *)title text:(NSString *)text preview:(NSData *)image buttons:(NSArray<NSString *> *)buttons
          while:(BOOL (^)(void))current {
    dispatch_sync(dispatch_get_main_queue(), ^{ [self show:title text:text preview:image buttons:buttons]; });
    return [self wait:current];
}

- (void)progress:(NSString *)title text:(NSString *)text {
    dispatch_sync(dispatch_get_main_queue(), ^{ [self show:title text:text preview:nil buttons:@[@"Stop"]]; });
}

- (BOOL)selectArea:(BOOL (^)(void))current {
    dispatch_sync(dispatch_get_main_queue(), ^{
        [self clear];
        atomic_store(&self->_choice,0);
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        self->_pid = front.processIdentifier;
        if (![@[@"com.apple.Safari",@"com.google.Chrome"] containsObject:front.bundleIdentifier ?: @""]) {
            atomic_store(&self->_choice,-1);
            return;
        }
        self->_overlays = [NSMutableArray array];
        for (NSScreen *screen in NSScreen.screens) {
            NSPanel *window = panel();
            [window setFrame:screen.frame display:NO];
            RVDrag *drag = [[RVDrag alloc] initWithFrame:window.contentView.bounds];
            window.contentView = drag;
            __weak RVPanel *weak = self;
            drag.picked = ^(NSRect area) {
                RVPanel *op = weak;
                if (!op) return;
                [op clear];
                op->_screenArea = area;
                area.origin.y = NSMaxY(NSScreen.screens.firstObject.frame)-NSMaxY(area);
                op->_region = area;
                atomic_store(&op->_choice,1);
            };
            [self->_overlays addObject:window];
            [window orderFrontRegardless];
        }
    });
    return [self wait:current] == 1 && _region.size.width > 8 && _region.size.height > 8;
}

- (void)close { dispatch_sync(dispatch_get_main_queue(), ^{ [self clear]; }); }
@end
