#import <AppKit/AppKit.h>

// Owned by the native chart operation. Never exported to a web view or MCP.
// The host checks the job and the exact browser target before every effect.
@interface RVControl : NSObject
// Stop clears the controls even if another app is still answering.
@property(atomic,copy) void (^onStop)(void);
// A computer job only, on the main thread: whether Rich has the pointer and
// whether he waits for a hand on his popup, where the pointer is and whether
// that is on what he shows himself.
@property(atomic,copy) void (^onHand)(BOOL rich, BOOL waiting);
@property(atomic,copy) void (^onPointer)(CGPoint point);
@property(atomic,copy) BOOL (^overPopup)(CGPoint point);
+ (instancetype)begin;
+ (instancetype)beginWithScreen:(BOOL)screen;
- (BOOL)readyForEntry;
- (void)verifiedField;
- (BOOL)replaceSelection:(NSString *)value process:(pid_t)pid verified:(BOOL (^)(void))verified;
+ (BOOL)explaining;
+ (void)explainIfIdle:(void (^)(void))show;
- (void)watchSelectionDisplay;
- (BOOL)live;
- (BOOL)allowOnce;
- (BOOL)prepareComputer;
- (BOOL)beginComputer;
// Start without a card, as the person allowed.
- (BOOL)goAhead;
// Wait while the person's hand is on the mouse. NO once Rich may not go on.
- (BOOL)ready:(BOOL (^)(void))current;
// What Rich sees now is what he may act on. A hand on the mouse ends that: then
// neither a key nor a press goes out until he has looked again.
- (void)look;
- (BOOL)handed;
// The last pointer action pressed a button. Otherwise nothing was done.
- (BOOL)pressed;
// Says again whose the pointer is.
- (void)told;
- (BOOL)pauseForApproval;
- (void)interrupt;
- (BOOL)paused;
- (BOOL)resumeComputer:(BOOL)contextOnly;
- (BOOL)sendKey:(CGKeyCode)code flags:(CGEventFlags)flags text:(NSString *)text pid:(pid_t)pid current:(BOOL (^)(void))current;
- (BOOL)pointer:(NSString *)action from:(CGPoint)start to:(CGPoint)end scroll:(int)dy current:(BOOL (^)(void))current;
- (BOOL)hover:(CGPoint)point inRegion:(CGRect)region;
- (BOOL)releasePointer;
- (void)stop;
- (void)stopAll;
- (BOOL)emergency;
- (void)finish;
@end

// Hold this exact TextEdit instance across the review. No Activate, typing,
// pasteboard, modal dismissal or file operation. Never retry creation.
@interface RVDraft : NSObject
+ (instancetype)prepareWhile:(BOOL (^)(void))current;
- (OSStatus)permissionAsking:(BOOL)ask;
- (BOOL)reveal;
- (BOOL)write:(NSString *)contents whileCurrent:(BOOL (^)(void))current;
@end
