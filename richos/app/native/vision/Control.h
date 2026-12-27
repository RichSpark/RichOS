#import <AppKit/AppKit.h>

// Owned by the native chart operation. Never exported to a web view or MCP.
// The host checks the job and the exact browser target before every effect.
@interface RVControl : NSObject
+ (instancetype)begin;
+ (instancetype)beginWithScreen:(BOOL)screen;
- (BOOL)readyForEntry;
- (BOOL)replaceSelection:(NSString *)value process:(pid_t)pid verified:(BOOL (^)(void))verified;
+ (BOOL)explaining;
+ (void)explainIfIdle:(void (^)(void))show;
- (BOOL)live;
- (BOOL)allowOnce;
- (BOOL)hover:(CGPoint)point inRegion:(CGRect)region;
- (BOOL)releasePointer;
- (void)stop;
- (void)stopAll;
- (BOOL)emergency;
- (void)finish;
@end

// Hold this exact TextEdit instance across the review. No Activate, typing,
// pasteboard, modal dismissal or file operation. Never retry a menu press.
@interface RVDraft : NSObject
+ (instancetype)prepare;
- (BOOL)reveal;
- (BOOL)write:(NSString *)contents whileCurrent:(BOOL (^)(void))current;
@end
