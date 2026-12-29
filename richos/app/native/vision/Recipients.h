#import <Foundation/Foundation.h>

// Whom a message goes to: everything in the To, Cc and Bcc fields of the draft
// PRESSED belongs to, nil when that is not certain. Never a name found somewhere
// else in the window or in the text.
NSArray<NSString *> *rvRecipients(id window, id pressed);
// The open conversation of a chat app, from its window's title.
NSArray<NSString *> *rvConversation(NSString *title);
// Whether these are exactly those the person ASKED for, no one more and no one
// less, and TARGET leaves none of them out.
BOOL rvExactly(NSArray<NSString *> *recipients, NSString *target, NSArray<NSString *> *asked);
