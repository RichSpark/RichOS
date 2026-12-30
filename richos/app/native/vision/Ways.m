#import "Ways.h"
#import "Look.h"
#import "Allow.h"

@implementation RVWays {
    BOOL _light, _open;
    RVTouch *_time, *_change, *_minutes, *_hours;
    NSView *_strip;
    NSTextField *_number;
    NSTimer *_clock;
}

static void size(NSView *view, CGFloat width, CGFloat height) {
    [view.widthAnchor constraintEqualToConstant:width].active=YES;
    [view.heightAnchor constraintEqualToConstant:height].active=YES;
}
static void edge(NSView *view, NSColor *color) {
    view.wantsLayer=YES;
    view.layer.cornerRadius=6;
    view.layer.borderWidth=1;
    view.layer.borderColor=color.CGColor;
    view.layer.masksToBounds=YES;
}
static void middle(NSAttributedString *text, NSRect box) {
    [text drawAtPoint:NSMakePoint(NSMidX(box)-text.size.width/2,NSMidY(box)-text.size.height/2)];
}

// Bold on the left what it does, on the right what it covers.
- (RVTouch *)way:(NSInteger)tag gold:(BOOL)gold target:(id)target action:(SEL)action {
    BOOL light=_light;
    __block __weak RVTouch *me;
    RVTouch *way=[RVTouch named:@"" draw:^(NSRect box, BOOL over) {
        NSBezierPath *shape=[NSBezierPath bezierPathWithRoundedRect:box xRadius:6 yRadius:6];
        if (gold) { [rvGold(light) setFill]; [shape fill]; }
        else if (over) { [[rvInk(light) colorWithAlphaComponent:.08] setFill]; [shape fill]; }
        NSAttributedString *does=rvText(me.title,gold ? rvRGB(0x0c1322,1) : rvInk(light),YES);
        NSAttributedString *covers=rvText(me.accessibilityHelp,gold ? rvRGB(0x0c1322,1) : rvMuted(light),NO);
        [does drawAtPoint:NSMakePoint(14,NSMidY(box)-does.size.height/2)];
        [covers drawAtPoint:NSMakePoint(NSMaxX(box)-14-covers.size.width,NSMidY(box)-covers.size.height/2)];
    }];
    me=way;
    way.tag=tag;
    way.target=target;
    way.action=action;
    return way;
}
static void says(RVTouch *way, NSString *does, NSString *covers) {
    way.title=way.accessibilityLabel=does;
    way.accessibilityHelp=covers;
    way.needsDisplay=YES;
}

- (RVTouch *)unit:(NSString *)name hours:(BOOL)hours {
    BOOL light=_light;
    NSSize word=rvText(name,rvInk(light),YES).size;
    RVTouch *unit=[RVTouch named:name draw:^(NSRect box, BOOL over) {
        BOOL chosen=RVAllow.hours==hours;
        if (chosen || over) { [[rvInk(light) colorWithAlphaComponent:chosen ? 1 : .08] setFill]; NSRectFill(box); }
        middle(rvText(name,chosen ? rvPaper(light) : rvInk(light),chosen),box);
    }];
    size(unit,ceil(word.width)+26,34);
    __weak RVWays *weak=self;
    unit.press=^{ [RVAllow setLength:0 hours:hours]; [weak show:YES]; };
    return unit;
}

- (RVTouch *)step:(NSInteger)way {
    BOOL light=_light;
    RVTouch *step=[RVTouch named:way<0 ? @"Less" : @"More" draw:^(NSRect box, BOOL over) {
        if (over) { [[rvInk(light) colorWithAlphaComponent:.08] setFill]; NSRectFill(box); }
        [rvInk(light) setStroke];
        NSBezierPath *sign=[NSBezierPath bezierPath];
        sign.lineWidth=1.5;
        [sign moveToPoint:NSMakePoint(NSMidX(box)-5,NSMidY(box))];
        [sign lineToPoint:NSMakePoint(NSMidX(box)+5,NSMidY(box))];
        if (way>0) {
            [sign moveToPoint:NSMakePoint(NSMidX(box),NSMidY(box)-5)];
            [sign lineToPoint:NSMakePoint(NSMidX(box),NSMidY(box)+5)];
        }
        [sign stroke];
    }];
    size(step,36,34);
    __weak RVWays *weak=self;
    step.press=^{
        // Minutes go in fives, also from a number typed between two of them.
        NSInteger by=RVAllow.hours ? 1 : 5, n=RVAllow.length;
        [RVAllow setLength:MAX(1,way<0 ? (n-1)/by*by : (n/by+1)*by) hours:RVAllow.hours];
        [weak show:YES];
    };
    return step;
}

- (NSStackView *)row:(NSArray<NSView *> *)views {
    NSStackView *row=[NSStackView stackViewWithViews:views];
    row.spacing=0;
    edge(row,rvOutline(_light));
    return row;
}
- (NSView *)rule:(CGFloat)height {
    NSView *rule=[NSView new];
    rule.wantsLayer=YES;
    rule.layer.backgroundColor=rvOutline(_light).CGColor;
    size(rule,1,height);
    return rule;
}

+ (instancetype)width:(CGFloat)width light:(BOOL)light target:(id)target action:(SEL)action {
    RVWays *ways=[RVWays new];
    ways->_light=light;
    ways.orientation=NSUserInterfaceLayoutOrientationVertical;
    ways.alignment=NSLayoutAttributeLeading;
    ways.spacing=8;
    RVTouch *once=[ways way:1 gold:YES target:target action:action];
    says(once,@"Allow once",@"This job only");
    size(once,width,40);
    ways->_time=[ways way:2 gold:NO target:target action:action];
    size(ways->_time,width-43,40);
    __weak RVWays *weak=ways;
    ways->_change=[RVTouch named:@"Change the time" draw:^(NSRect box, BOOL over) {
        if (over) { [[rvInk(light) colorWithAlphaComponent:.08] setFill]; NSRectFill(box); }
        CGFloat point=weak.opened ? -2 : 2;
        NSBezierPath *arrow=[NSBezierPath bezierPath];
        arrow.lineWidth=1.8;
        arrow.lineCapStyle=NSLineCapStyleRound;
        arrow.lineJoinStyle=NSLineJoinStyleRound;
        [arrow moveToPoint:NSMakePoint(NSMidX(box)-4,NSMidY(box)-point)];
        [arrow lineToPoint:NSMakePoint(NSMidX(box),NSMidY(box)+point)];
        [arrow lineToPoint:NSMakePoint(NSMidX(box)+4,NSMidY(box)-point)];
        [rvInk(light) setStroke];
        [arrow stroke];
    }];
    size(ways->_change,42,40);
    ways->_change.press=^{ [weak open]; };
    NSTextField *number=[NSTextField textFieldWithString:@""];
    number.delegate=ways;
    number.bordered=NO;
    number.drawsBackground=NO;
    number.focusRingType=NSFocusRingTypeNone;
    number.alignment=NSTextAlignmentCenter;
    number.font=[NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
    number.textColor=rvInk(light);
    number.accessibilityLabel=@"How long";
    [number.widthAnchor constraintEqualToConstant:46].active=YES;
    ways->_number=number;
    ways->_minutes=[ways unit:@"minutes" hours:NO];
    ways->_hours=[ways unit:@"hours" hours:YES];
    NSStackView *strip=[NSStackView stackViewWithViews:@[
        [ways row:@[[ways step:-1],[ways rule:34],number,[ways rule:34],[ways step:1]]],
        [ways row:@[ways->_minutes,ways->_hours]]]];
    strip.spacing=10;
    strip.edgeInsets=NSEdgeInsetsMake(2,14,2,0);
    strip.hidden=YES;
    ways->_strip=strip;
    RVTouch *always=[ways way:3 gold:NO target:target action:action];
    says(always,@"Always allow",@"Every job, until you end it in Settings");
    size(always,width,40);
    edge(always,rvOutline(light));
    for (NSView *view in @[once,[ways row:@[ways->_time,[ways rule:40],ways->_change]],strip,always]) [ways addArrangedSubview:view];
    [ways show:YES];
    // The card can stand for long. The time it says is the one a press gives.
    ways->_clock=[NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer *timer) {
        if (weak) [weak show:NO]; else [timer invalidate];
    }];
    return ways;
}

- (BOOL)opened { return _open; }
- (void)open {
    _open=!_open;
    _strip.hidden=!_open;
    _change.needsDisplay=YES;
    _change.accessibilityExpanded=_open;
    if (_resized) _resized();
}

- (void)show:(BOOL)number {
    NSString *gives=[@"Allow all for the next " stringByAppendingString:RVAllow.lengthWords];
    BOOL other=_time.title.length && ![_time.title isEqual:gives];
    says(_time,gives,[@"Every job until " stringByAppendingString:RVAllow.lengthEnds]);
    if (other && _retimed) _retimed();
    if (number) _number.stringValue=@(RVAllow.length).stringValue;
    _minutes.accessibilitySelected=!RVAllow.hours;
    _hours.accessibilitySelected=RVAllow.hours;
    _minutes.needsDisplay=_hours.needsDisplay=YES;
}
- (void)controlTextDidChange:(NSNotification *)note {
    (void)note;
    NSInteger typed=_number.integerValue;
    if (typed>0) [RVAllow setLength:typed hours:RVAllow.hours];
    [self show:NO];
}
- (void)controlTextDidEndEditing:(NSNotification *)note { (void)note; [self show:YES]; }
@end
