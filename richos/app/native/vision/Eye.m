#import "Eye.h"

NSBezierPath *rvEyeLids(void) {
    NSBezierPath *eye = [NSBezierPath bezierPath];
    [eye moveToPoint:NSMakePoint(449,208)];
    [eye curveToPoint:NSMakePoint(314.9,138.5) controlPoint1:NSMakePoint(403.8,208) controlPoint2:NSMakePoint(358.7,184.6)];
    [eye lineToPoint:NSMakePoint(304,127)];
    [eye lineToPoint:NSMakePoint(314.9,115.5)];
    [eye curveToPoint:NSMakePoint(449,46) controlPoint1:NSMakePoint(358.7,69.4) controlPoint2:NSMakePoint(403.8,46)];
    [eye curveToPoint:NSMakePoint(583.1,115.5) controlPoint1:NSMakePoint(494.2,46) controlPoint2:NSMakePoint(539.3,69.4)];
    [eye lineToPoint:NSMakePoint(594,127)];
    [eye lineToPoint:NSMakePoint(583.1,138.5)];
    [eye curveToPoint:NSMakePoint(449,208) controlPoint1:NSMakePoint(539.3,184.6) controlPoint2:NSMakePoint(494.2,208)];
    [eye closePath];
    return eye;
}

static NSBezierPath *opening(void) {
    NSBezierPath *eye = [NSBezierPath bezierPath];
    [eye moveToPoint:NSMakePoint(350.8,127)];
    [eye curveToPoint:NSMakePoint(449,174.5) controlPoint1:NSMakePoint(384.1,158.5) controlPoint2:NSMakePoint(417.1,174.5)];
    [eye curveToPoint:NSMakePoint(547.2,127) controlPoint1:NSMakePoint(481,174.5) controlPoint2:NSMakePoint(514,158.5)];
    [eye curveToPoint:NSMakePoint(449,79.5) controlPoint1:NSMakePoint(514,95.5) controlPoint2:NSMakePoint(481,79.5)];
    [eye curveToPoint:NSMakePoint(350.8,127) controlPoint1:NSMakePoint(417,79.5) controlPoint2:NSMakePoint(384,95.5)];
    [eye closePath];
    return eye;
}

void rvEyeGold(CGFloat shift) {
    NSBezierPath *eye = rvEyeLids();
    [eye appendBezierPath:opening()];
    eye.windingRule = NSWindingRuleEvenOdd;
    [eye appendBezierPathWithOvalInRect:NSMakeRect(449-39.1+shift,127-39.1,78.2,78.2)];
    NSGradient *gold = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithRed:.565 green:.412 blue:.059 alpha:1]
        endingColor:[NSColor colorWithRed:.627 green:.471 blue:.086 alpha:1]];
    [gold drawInBezierPath:eye angle:-36];
}

NSImage *rvEyeImage(CGFloat width, CGFloat margin) {
    // Four pixels to a point, whatever display it is shown on.
    CGFloat dense = 4, k = width/290*dense, w = (width+2*margin)*dense, h = (width*162/290+2*margin)*dense;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)ceil(w) pixelsHigh:(NSInteger)ceil(h)
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    CGContextTranslateCTM(ctx,margin*dense,rep.pixelsHigh-margin*dense);
    CGContextScaleCTM(ctx,k,-k);
    CGContextTranslateCTM(ctx,-304,-46);
    CGContextBeginTransparencyLayer(ctx,NULL);
    for (int dark=0;dark<2;dark++) {
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(NSMakeRect(0,dark ? 127 : -400,900,dark ? 400 : 527));
        // Only the soft edge is wanted: the shape itself is drawn out of sight.
        NSShadow *edge = [NSShadow new];
        edge.shadowColor = [(dark ? NSColor.blackColor : NSColor.whiteColor) colorWithAlphaComponent:dark ? .8 : .95];
        edge.shadowBlurRadius = 10*k;
        edge.shadowOffset = NSMakeSize(2000*k,(dark ? -6 : 6)*k);
        [edge set];
        NSAffineTransform *away = [NSAffineTransform transform];
        [away translateXBy:-2000 yBy:0];
        NSBezierPath *lids = rvEyeLids();
        [lids transformUsingAffineTransform:away];
        [NSColor.blackColor set];
        lids.lineWidth = 5;
        CGContextBeginTransparencyLayer(ctx,NULL);
        [lids fill];
        [lids stroke];
        CGContextEndTransparencyLayer(ctx);
        [NSGraphicsContext restoreGraphicsState];
    }
    CGContextSetBlendMode(ctx,kCGBlendModeClear);
    NSBezierPath *clear = opening();
    clear.lineWidth = 14;
    [clear fill];
    [clear stroke];
    CGContextSetBlendMode(ctx,kCGBlendModeNormal);
    CGContextEndTransparencyLayer(ctx);
    rvEyeGold(0);
    [NSGraphicsContext restoreGraphicsState];
    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(rep.pixelsWide/dense,rep.pixelsHigh/dense)];
    [image addRepresentation:rep];
    return image;
}
