#import <Foundation/Foundation.h>

// Whom an email goes to: everything in the To, Cc and Bcc fields of the draft
// PRESSED belongs to, nil when that is not certain and when it is no email. A chat has
// no such fields to read, or no subject beside them, and nobody can tell who is in it.
NSArray<NSString *> *rvRecipients(id window, id pressed);
// Whether these are exactly those the person ASKED for, no one more and no one
// less, and TARGET leaves none of them out. Where they gave an address it has to
// be there to read.
BOOL rvExactly(NSArray<NSString *> *recipients, NSString *target, NSArray<NSString *> *asked);

// The fields of the draft PRESSED belongs to that hold something, apart from whom it
// goes to. nil unless every one of them holds just what WROTE has for it, so a draft
// or a text that was there before, an attachment or a picture comes back as nil.
NSArray *rvWritten(id window, id pressed, NSMapTable *wrote);
// The words in a field, nil when something in it is not words.
NSString *rvWords(id field);
BOOL rvSame(NSString *a, NSString *b);
