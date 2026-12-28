#import <AppKit/AppKit.h>

// Owned by the native chart operation. Never exported to a web view or MCP.
// The host checks the job and the exact browser target before every effect.
@interface RVControl : NSObject
// Stop clears the controls even if another app is still answering.
@property(atomic,copy) void (^onStop)(void);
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
