#import "Hand.h"
#import "Look.h"
#import "Eye.h"
#import "Allow.h"
#import <QuartzCore/QuartzCore.h>

// The popup is 520 by 60. Set aside it is the meeting prompt's bar: 8 broad with
// its edge around it. The window has room beside both for the bar's small parts
// to be hit.
static const CGFloat tall = 60, broad = 520, side = 5, below = 6;
static const CGFloat margin = 8, eyeWidth = 32;

static BOOL still(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }
static NSPoint flipped(CGPoint p) { return NSMakePoint(p.x,NSMaxY(NSScreen.screens.firstObject.frame)-p.y); }
// The display of a point, the nearest one when it is on none.
static NSRect display(NSPoint p, BOOL whole) {
    NSScreen *found=nil;
    double least=0;
    for (NSScreen *screen in NSScreen.screens) {
        NSRect f=screen.frame;
        double away=hypot(MAX(0,MAX(NSMinX(f)-p.x,p.x-NSMaxX(f))),MAX(0,MAX(NSMinY(f)-p.y,p.y-NSMaxY(f))));
        if (!found || away<least) { found=screen; least=away; }
    }
    return whole ? found.frame : found.visibleFrame;
}

// Pressed and moved, it tells how far.
@interface RVGrip : RVTouch
@property(nonatomic,copy) void (^dragged)(NSPoint to, BOOL ended);
@end
@implementation RVGrip
- (void)mouseDown:(NSEvent *)event {
    (void)event;
    NSPoint from=NSEvent.mouseLocation, corner=NSMakePoint(NSMaxX(self.window.frame),NSMaxY(self.window.frame));
    for (;;) {
        NSEvent *next=[self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp
            untilDate:[NSDate dateWithTimeIntervalSinceNow:.5] inMode:NSEventTrackingRunLoopMode dequeue:YES];
        if (!next && NSEvent.pressedMouseButtons & 1) continue;
        NSPoint at=NSEvent.mouseLocation;
        BOOL ended=next.type!=NSEventTypeLeftMouseDragged;
        self.dragged(NSMakePoint(corner.x+at.x-from.x,corner.y+at.y-from.y),ended);
        if (ended) return;
    }
}
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.openHandCursor]; }
@end

@implementation RVHand {
    BOOL _light, _shown;
    NSPanel *_popup, *_eye;
    NSView *_shell, *_body, *_bar;
    NSTextField *_line;
    NSString *_form;
    NSTimer *_pointed;
    CGPoint _at;
}

static NSTextField *line(NSString *text, NSColor *ink, BOOL bold, NSRect box) {
    NSTextField *line=[NSTextField labelWithAttributedString:rvText(text,ink,bold)];
    line.lineBreakMode=NSLineBreakByTruncatingTail;
    line.frame=box;
    return line;
}

- (void)build:(NSString *)company icon:(NSData *)icon {
    __weak RVHand *weak=self;
    BOOL light=_light;
    NSColor *soft=rvMuted(light);
    NSView *all=[[NSView alloc] initWithFrame:NSMakeRect(0,0,broad+2*side,tall+side+below)];
    _shell=[[NSView alloc] initWithFrame:NSMakeRect(side,below,broad,tall)];
    _shell.wantsLayer=YES;
    _shell.layer.masksToBounds=YES;
    _shell.layer.borderColor=rvGold(light).CGColor;
    _shell.autoresizingMask=NSViewWidthSizable;

    _body=[[NSView alloc] initWithFrame:_shell.bounds];
    _body.wantsLayer=YES;
    _body.autoresizingMask=NSViewMinXMargin;
    NSImageView *mark=[NSImageView imageViewWithImage:[[NSImage alloc] initWithData:icon ?: NSData.data] ?: [NSImage new]];
    mark.imageScaling=NSImageScaleProportionallyUpOrDown;
    mark.frame=NSMakeRect(14,(tall-22)/2,22,22);
    [_body addSubview:mark];
    RVTouch *stop=rvButton(@"Stop",light), *shrink=rvButton(@"Shrink",light);
    stop.press=^{ if (weak.stop) weak.stop(); };
    shrink.press=^{ [weak become:@"bar"]; };
    CGFloat x=broad-10;
    for (RVTouch *button in @[stop,shrink]) {
        x-=NSWidth(button.frame);
        button.frame=NSMakeRect(x,(tall-34)/2,NSWidth(button.frame),34);
        x-=8;
        [_body addSubview:button];
    }
    [_body addSubview:line([@"Rich has your pointer · " stringByAppendingString:company ?: @""],rvInk(light),YES,NSMakeRect(46,30,x-46,20))];
    _line=line(@"",rvMuted(light),NO,NSMakeRect(46,9,x-46,20));
    [_body addSubview:_line];
    [_shell addSubview:_body];
    [all addSubview:_shell];

    // From the top: close it, bring the popup back, drag.
    _bar=[[NSView alloc] initWithFrame:NSMakeRect(NSWidth(all.frame)-8-2*side,0,8+2*side,NSHeight(all.frame))];
    _bar.autoresizingMask=NSViewMinXMargin;
    _bar.wantsLayer=YES;
    CGFloat w=NSWidth(_bar.frame), top=NSHeight(_bar.frame)-side;
    RVTouch *close=[RVTouch named:@"Close it completely" draw:^(NSRect box, BOOL over) {
        NSBezierPath *cross=[NSBezierPath bezierPath];
        CGFloat a=NSMidX(box), b=6;
        [cross moveToPoint:NSMakePoint(a-2.4,b-2.4)]; [cross lineToPoint:NSMakePoint(a+2.4,b+2.4)];
        [cross moveToPoint:NSMakePoint(a+2.4,b-2.4)]; [cross lineToPoint:NSMakePoint(a-2.4,b+2.4)];
        cross.lineWidth=1.3;
        cross.lineCapStyle=NSLineCapStyleRound;
        [(over ? rvInk(light) : soft) setStroke];
        [cross stroke];
    }];
    close.toolTip=@"Close completely";
    close.frame=NSMakeRect(1,top-14,w-2,16);
    close.press=^{ [weak become:@"nothing"]; };
    RVTouch *back=[RVTouch named:@"Rich has your pointer, set aside. Bring it back" draw:^(NSRect box, BOOL over) {
        (void)over;
        [[rvGold(light) colorWithAlphaComponent:.22] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMidX(box)-4,0,8,NSHeight(box)) xRadius:2 yRadius:2] fill];
        [rvGold(light) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMidX(box)-2,0,4,NSHeight(box)) xRadius:2 yRadius:2] fill];
    }];
    back.frame=NSMakeRect(1,top-tall+17,w-2,30);
    back.press=^{ [weak become:@"popup"]; };
    [back addTrackingArea:[[NSTrackingArea alloc] initWithRect:back.bounds
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil]];
    RVGrip *grip=[RVGrip named:@"Drag to move" draw:^(NSRect box, BOOL over) {
        [(over ? rvInk(light) : soft) setFill];
        for (int i=0;i<3;i++) NSRectFill(NSMakeRect(NSMidX(box)-2,6+3*i,4,1));
    }];
    grip.toolTip=@"Drag to move";
    grip.frame=NSMakeRect(0,top-tall-below,w,below+15);
    grip.dragged=^(NSPoint to, BOOL ended) { [weak drag:to ended:ended]; };
    for (NSView *part in @[back,grip,close]) [_bar addSubview:part];
    [all addSubview:_bar];

    _popup=rvPanel();
    // Also where nothing is drawn beside the bar, a press is for the bar.
    _popup.ignoresMouseEvents=NO;
    _popup.hasShadow=YES;
    _popup.title=@"Rich has your pointer";
    [_popup setContentSize:all.frame.size];
    _popup.contentView=all;

    _eye=rvPanel();
    _eye.level=NSScreenSaverWindowLevel;
    _eye.ignoresMouseEvents=YES;
    _eye.hasShadow=NO;
    _eye.accessibilityElement=NO;
    // Room below and to the right to arrive half as large again.
    NSImage *picture=rvEyeImage(eyeWidth,margin);
    NSView *room=[[NSView alloc] initWithFrame:NSMakeRect(0,0,picture.size.width*1.5,picture.size.height*1.5)];
    room.wantsLayer=YES;
    CALayer *drawn=[CALayer layer];
    drawn.contents=picture;
    drawn.anchorPoint=CGPointMake(margin/picture.size.width,1-margin/picture.size.height);
    drawn.bounds=(CGRect){CGPointZero,picture.size};
    drawn.position=CGPointMake(margin,NSHeight(room.frame)-margin);
    [room.layer addSublayer:drawn];
    [_eye setContentSize:room.frame.size];
    _eye.contentView=room;
}

+ (instancetype)company:(NSString *)company icon:(NSData *)icon light:(BOOL)light {
    RVHand *hand=[RVHand new];
    hand->_light=light;
    [hand build:company icon:icon];
    return hand;
}

// The top right corner of the popup or bar.
- (NSPoint)corner {
    NSPoint at;
    BOOL dragged=[RVAllow place:&at];
    NSRect room=dragged ? display(NSMakePoint(at.x-1,at.y-1),NO) : NSScreen.mainScreen.visibleFrame;
    if (!dragged) at=NSMakePoint(NSMaxX(room)-14,NSMaxY(room)-MIN(92,MAX(14,NSHeight(room)-tall-14)));
    CGFloat width=[_form isEqual:@"bar"] ? 8 : broad;
    return NSMakePoint(MAX(NSMinX(room)+width+4,MIN(NSMaxX(room)-4,at.x)),MAX(NSMinY(room)+tall+below,MIN(NSMaxY(room)-4,at.y)));
}

- (void)place:(BOOL)moving {
    BOOL bar=[_form isEqual:@"bar"];
    NSPoint corner=[self corner];
    // The bar's edge is drawn around its 8 points, the popup's inside its 520.
    CGFloat out=bar ? 1 : 0, width=(bar ? 8 : broad)+2*out;
    NSRect frame=NSMakeRect(corner.x+out-width-(side-out),corner.y-tall-below,width+2*(side-out),tall+below+side);
    _shell.frame=NSMakeRect(side-out,below-out,NSWidth(_popup.frame)-2*(side-out),tall+2*out);
    CALayer *layer=_shell.layer;
    void (^look)(void)=^{
        layer.cornerRadius=bar ? 5 : 14;
        layer.borderWidth=bar ? 1 : 2;
        layer.borderColor=(bar ? rvOutline(self->_light) : rvGold(self->_light)).CGColor;
        layer.backgroundColor=(bar && !self->_light ? rvRGB(0x141e34,1) : rvPaper(self->_light)).CGColor;
    };
    _bar.hidden=!bar;
    if (!bar) _body.hidden=NO;
    if (!moving || still()) {
        [CATransaction begin];
        CATransaction.disableActions=YES;
        look();
        _body.alphaValue=bar ? 0 : 1;
        _body.hidden=bar;
        _bar.alphaValue=bar ? 1 : 0;
        [CATransaction commit];
        [_popup setFrame:frame display:YES];
        [_popup invalidateShadow];
        return;
    }
    _bar.alphaValue=0;
    NSString *form=_form;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *motion) {
        motion.duration=.55;
        motion.allowsImplicitAnimation=YES;
        motion.timingFunction=[CAMediaTimingFunction functionWithControlPoints:.22f :.61f :.36f :1];
        look();
        self->_body.animator.alphaValue=bar ? 0 : 1;
        self->_bar.animator.alphaValue=bar ? 1 : 0;
        [self->_popup.animator setFrame:frame display:YES];
    } completionHandler:^{
        if (![form isEqual:self->_form]) return;
        self->_body.hidden=bar;
        [self->_popup invalidateShadow];
    }];
}

- (void)become:(NSString *)form {
    [_pointed invalidate];
    _pointed=nil;
    [RVAllow setShow:form];
    [self formChanged];
}
- (void)formChanged {
    NSString *before=_form;
    _form=RVAllow.show;
    if (!_shown || [_form isEqual:before]) return;
    if ([_form isEqual:@"nothing"]) { [_popup orderOut:nil]; return; }
    [self place:_popup.visible];
    [_popup orderFrontRegardless];
}

- (void)drag:(NSPoint)to ended:(BOOL)ended {
    // Its window reaches past the bar by the room for a press.
    [RVAllow holdPlace:NSMakePoint(to.x-side,to.y-side)];
    if (ended) [RVAllow keepPlace];
    [self place:NO];
}

// Pointing at the gold line for a moment brings the popup back.
- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    [_pointed invalidate];
    __weak RVHand *weak=self;
    _pointed=[NSTimer timerWithTimeInterval:.2 repeats:NO block:^(NSTimer *timer) { (void)timer; [weak pointedAt]; }];
    [NSRunLoop.mainRunLoop addTimer:_pointed forMode:NSRunLoopCommonModes];
}
- (void)mouseExited:(NSEvent *)event { (void)event; [_pointed invalidate]; _pointed=nil; }
- (void)pointedAt { if (_shown && [_form isEqual:@"bar"] && !(NSEvent.pressedMouseButtons & 1)) [self become:@"popup"]; }

- (void)show:(BOOL)waiting {
    _line.attributedStringValue=rvText(waiting ? @"Waiting while your hand is here" : @"Esc to interrupt · Esc twice to stop",rvMuted(_light),NO);
    if (_shown) return;
    _shown=YES;
    _form=RVAllow.show;
    if (![_form isEqual:@"nothing"]) {
        [self place:NO];
        [_popup orderFrontRegardless];
    }
    CGEventRef cursor=CGEventCreate(NULL);
    if (cursor) { _at=CGEventGetLocation(cursor); CFRelease(cursor); }
    [self pointer:_at];
    [_eye orderFrontRegardless];
    if (still()) return;
    CABasicAnimation *size=[CABasicAnimation animationWithKeyPath:@"transform.scale"], *light=[CABasicAnimation animationWithKeyPath:@"opacity"];
    size.fromValue=@1.5;
    light.fromValue=@0;
    CAAnimationGroup *arrives=[CAAnimationGroup animation];
    arrives.animations=@[size,light];
    arrives.duration=.5;
    arrives.timingFunction=[CAMediaTimingFunction functionWithControlPoints:.3f :.7f :.3f :1];
    [_eye.contentView.layer.sublayers.firstObject addAnimation:arrives forKey:@"arrives"];
}

- (void)hide {
    _shown=NO;
    [_pointed invalidate];
    _pointed=nil;
    [_eye orderOut:nil];
    [_popup orderOut:nil];
}

// Below and to the right of the pointer, so its tip stays free. On the other
// side where the display ends.
- (void)pointer:(CGPoint)point {
    _at=point;
    if (!_shown) return;
    NSPoint p=flipped(point);
    NSRect room=display(NSMakePoint(p.x,p.y-.5),YES);
    CGFloat x=p.x+(p.x>NSMaxX(room)-52 ? -45 : 13), y=p.y-(p.y<NSMinY(room)+40 ? -34 : 17);
    [_eye setFrameOrigin:NSMakePoint(x-margin,y+margin-NSHeight(_eye.frame))];
}

- (BOOL)over:(CGPoint)point {
    return _shown && _popup.visible && NSMouseInRect(flipped(point),_popup.frame,NO);
}
@end
