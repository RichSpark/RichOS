#import <AppKit/AppKit.h>

// RichVision's eye in its original coordinates: 290 by 162 with the left corner
// at 304,127, y down.
NSBezierPath *rvEyeLids(void);
// The lids without the opening between them, and the ball, moved by SHIFT.
void rvEyeGold(CGFloat shift);
// Still, WIDTH points wide, with its light edge above and its dark edge below.
// The picture has MARGIN points around the eye for them.
NSImage *rvEyeImage(CGFloat width, CGFloat margin);
