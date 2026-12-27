#import "Card.h"

// AppKit equivalent of the RichVision card, field table and floating
// control. Same sizes and colors as the conversation in both themes.
static NSColor *rgb(unsigned hex, CGFloat alpha) {
    return [NSColor colorWithSRGBRed:(hex>>16)/255. green:((hex>>8)&255)/255. blue:(hex&255)/255. alpha:alpha];
}

static NSStackView *stack(BOOL horizontal, CGFloat gap) {
    NSStackView *view = [NSStackView stackViewWithViews:@[]];
    view.orientation = horizontal ? NSUserInterfaceLayoutOrientationHorizontal : NSUserInterfaceLayoutOrientationVertical;
    view.alignment = horizontal ? NSLayoutAttributeTop : NSLayoutAttributeLeading;
    view.spacing = gap;
    return view;
}

static NSTextField *label(NSString *text, CGFloat width, NSColor *ink, CGFloat size, BOOL bold) {
    NSTextField *field = [NSTextField wrappingLabelWithString:text];
    field.font = [NSFont systemFontOfSize:size weight:bold ? NSFontWeightSemibold : NSFontWeightRegular];
    field.textColor = ink;
    field.lineBreakMode = NSLineBreakByWordWrapping;
    field.maximumNumberOfLines = 0;
    if (width) {
        [field.widthAnchor constraintEqualToConstant:width].active = YES;
        field.preferredMaxLayoutWidth = width;
    }
    return field;
}

static void style(NSView *view, CGFloat radius, NSColor *fill, NSColor *border, CGFloat stroke) {
    view.wantsLayer = YES;
    view.layer.cornerRadius = radius;
    view.layer.backgroundColor = fill.CGColor;
    view.layer.borderWidth = stroke;
    view.layer.borderColor = border.CGColor;
}

@implementation RVCard

- (NSStackView *)body:(NSString *)title text:(NSString *)text preview:(NSData *)image
              buttons:(NSArray<NSString *> *)buttons target:(id)owner action:(SEL)action width:(CGFloat)width {
    NSColor *paper = rgb(_light ? 0xfdfcf8 : 0x182440,1);
    NSColor *ink = rgb(_light ? 0x0c1322 : 0xdfe4ee,1);
    NSColor *muted = [ink colorWithAlphaComponent:_light ? .68 : .64];
    NSColor *line = _light ? rgb(0x3c465f,.24) : rgb(0x4c6087,.26);
    NSColor *outline = rgb(_light ? 0x767c8d : 0x6b7ea8,1);
    NSColor *gold = rgb(_light ? 0x9c7c34 : 0xc2a35c,1);
    BOOL working = buttons.count == 1 && [buttons.firstObject isEqual:@"Stop"];
    NSStackView *card = stack(working, working ? 12 : 11);
    card.edgeInsets = working ? NSEdgeInsetsMake(7,12,7,8) : NSEdgeInsetsMake(14,16,12,16);
    style(card,working ? 14 : 10,paper,working ? gold : line,working ? 2 : 1);
    NSImageView *mark = [NSImageView imageViewWithImage:[[NSImage alloc] initWithData:_icon]];
    mark.imageScaling = NSImageScaleProportionallyUpOrDown;
    CGFloat size = working ? 22 : 20;
    [mark.widthAnchor constraintEqualToConstant:size].active = YES;
    [mark.heightAnchor constraintEqualToConstant:size].active = YES;
    NSStackView *head = stack(!working,working ? 3 : 8);
    if (working) {
        card.alignment = NSLayoutAttributeCenterY;
        [card addArrangedSubview:mark];
        [head addArrangedSubview:label([NSString stringWithFormat:@"%@ · %@",title,_company],300,ink,16,YES)];
        [head addArrangedSubview:label(text,300,muted,16,NO)];
    } else {
        head.alignment = NSLayoutAttributeCenterY;
        [head addArrangedSubview:mark];
        [head addArrangedSubview:label(@"RichVision",0,ink,16,YES)];
        if (_kicker.length) [head addArrangedSubview:label([@"· " stringByAppendingString:_kicker],0,muted,16,NO)];
    }
    [card addArrangedSubview:head];
    if (!working) [card addArrangedSubview:label(title,width,ink,18,YES)];
    if (image || _rows.count) {
        BOOL beside = image && _rows.count && width >= 534;
        NSStackView *body = stack(beside,beside ? 16 : 10);
        if (image) {
            NSImage *picture = [[NSImage alloc] initWithData:image];
            NSImageView *thumb = [NSImageView imageViewWithImage:picture];
            thumb.imageScaling = NSImageScaleProportionallyUpOrDown;
            CGFloat w = beside ? 190 : width;
            [thumb.widthAnchor constraintEqualToConstant:w].active = YES;
            [thumb.heightAnchor constraintEqualToConstant:MIN(186,MAX(96,w*picture.size.height/MAX(1,picture.size.width)))].active = YES;
            style(thumb,6,NSColor.clearColor,outline,1);
            thumb.layer.masksToBounds = YES;
            [body addArrangedSubview:thumb];
        }
        NSStackView *rows = stack(NO,5);
        for (NSArray *pair in _rows) {
            NSStackView *row = stack(YES,12);
            [row addArrangedSubview:label(pair[0],100,muted,16,NO)];
            NSTextField *value = label(pair[1],width-112-(beside ? 206 : 0),ink,16,NO);
            if ([pair[0] isEqual:@"Request"]) {
                value.maximumNumberOfLines = 3;
                value.cell.truncatesLastVisibleLine = YES;
                value.toolTip = pair[1];
            }
            [row addArrangedSubview:value];
            [rows addArrangedSubview:row];
        }
        if (_rows.count) [body addArrangedSubview:rows];
        [card addArrangedSubview:body];
    }
    if (_fields.count) {
        NSStackView *table = stack(NO,5);
        for (NSArray *cells in [@[@[@"Field",@"Now",@"Will be"]] arrayByAddingObjectsFromArray:_fields]) {
            BOOL first = !table.arrangedSubviews.count;
            NSStackView *row = stack(YES,14);
            for (NSUInteger i=0;i<3;i++)
                [row addArrangedSubview:label(cells[i],i ? (width-156)/2 : 128,first ? muted : ink,16,!first && !i)];
            [table addArrangedSubview:row];
            NSView *rule = [NSView new];
            style(rule,0,line,line,0);
            [rule.widthAnchor constraintEqualToConstant:width].active = YES;
            [rule.heightAnchor constraintEqualToConstant:1].active = YES;
            [table addArrangedSubview:rule];
        }
        [card addArrangedSubview:table];
    }
    if (!working && text.length) [card addArrangedSubview:label(text,width,ink,16,NO)];
    NSStackView *actions = stack(YES,14);
    NSInteger index = 0;
    for (NSString *name in buttons) {
        NSButton *button = [NSButton buttonWithTitle:name target:owner action:action];
        button.tag = ++index;
        button.bordered = NO;
        BOOL primary = !working && index == 1;
        NSFont *font = [NSFont systemFontOfSize:16 weight:primary ? NSFontWeightSemibold : NSFontWeightRegular];
        button.attributedTitle = [[NSAttributedString alloc] initWithString:name attributes:
            @{NSFontAttributeName:font,NSForegroundColorAttributeName:primary ? rgb(0x0c1322,1) : ink}];
        CGFloat w = ceil(button.attributedTitle.size.width)+26;
        [button.widthAnchor constraintEqualToConstant:w].active = YES;
        [button.heightAnchor constraintEqualToConstant:34].active = YES;
        style(button,6,primary ? gold : NSColor.clearColor,primary ? gold : outline,1);
        [actions addArrangedSubview:button];
    }
    [card addArrangedSubview:actions];
    if (_foot.length) [card addArrangedSubview:label(_foot,width,muted,16,NO)];
    _kicker = nil; _rows = nil; _fields = nil; _foot = nil;
    return card;
}
@end
