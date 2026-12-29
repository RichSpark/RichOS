#import <Vision/Vision.h>
#import <CoreImage/CoreImage.h>

// Vision uses straight quotes and can collapse a run of spaces.
// Keep the original UTF-16 offsets for boundingBoxForRange. No fuzzy
// spelling or number matching (e.g. 60 must never mark part of 160).
static NSString *normalized(NSString *phrase) {
    NSString *text = [phrase stringByReplacingOccurrencesOfString:@"’" withString:@"'"];
    text = [text stringByReplacingOccurrencesOfString:@"‘" withString:@"'"];
    text = [text stringByReplacingOccurrencesOfString:@"“" withString:@"\""];
    text = [text stringByReplacingOccurrencesOfString:@"”" withString:@"\""];
    // Old-style figures: Vision reads the zeros in 30 or 5,000 as a small o. After
    // a digit, up to the end of the number, they can only be zeros.
    return [text stringByReplacingOccurrencesOfString:@"(?<=\\d[,.]?[oO]{0,6})[oO](?=[oO]*(?!\\p{L}))" withString:@"0"
        options:NSRegularExpressionSearch range:NSMakeRange(0,text.length)];
}

// Lines of one phrase on the picture. A sentence of 320 characters in a narrow column is well below it.
enum { RVLines = 24 };

static BOOL inWord(NSString *text, NSUInteger at) {
    return at < text.length && [NSCharacterSet.alphanumericCharacterSet characterIsMember:[text characterAtIndex:at]];
}

static NSString *comparable(NSString *text) {
    // Offsets have to stay those of the recognized line. Folded letter by letter, one that
    // gets longer, as the German sharp s does, stays what it is and the others still compare.
    NSMutableString *folded = [normalized(text) mutableCopy];
    for (NSUInteger i = 0; i < folded.length; i++) {
        if (CFStringIsSurrogateHighCharacter([folded characterAtIndex:i]) || CFStringIsSurrogateLowCharacter([folded characterAtIndex:i])) continue;
        NSRange one = NSMakeRange(i,1);
        NSString *letter = [[folded substringWithRange:one] stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:nil];
        if (letter.length == 1) [folded replaceCharactersInRange:one withString:letter];
    }
    return folded;
}

// The boxes of the lines, top-left and in pixels. `at` is where in line `index` the phrase goes
// on, `done` how much of it is found. Each line's own part is added to `found`.
static BOOL follow(NSArray<NSString *> *lines, const CGRect *boxes, NSUInteger index, NSUInteger at,
                   NSString *phrase, NSUInteger done, NSMutableArray<NSArray *> *found) {
    NSString *line = lines[index];
    NSCharacterSet *space = NSCharacterSet.whitespaceCharacterSet;
    NSUInteger from = at;
    while (at < line.length && done < phrase.length) {
        unichar seen = [line characterAtIndex:at], wanted = [phrase characterAtIndex:done];
        if (wanted == ' ' && [space characterIsMember:seen]) {
            while (at < line.length && [space characterIsMember:[line characterAtIndex:at]]) at++;
            done++;
        } else if (seen == wanted) { at++; done++; }
        // The page breaks a word with a hyphen that is no part of it.
        else if (seen == '-' && at+1 == line.length && at && inWord(line,at-1) && inWord(phrase,done)) break;
        else return NO;
    }
    [found addObject:@[@(index),[NSValue valueWithRange:NSMakeRange(from,at-from)]]];
    if (done == phrase.length) {
        if (!inWord(line,at)) return YES;
    } else if (found.count < RVLines) {
        // The rest stands on the next line. Only a blank, a hyphen, a dash or a slash ends one.
        BOOL split = at < line.length;
        if (!split && [phrase characterAtIndex:done] == ' ') done++;
        else if (!split && ![@"-–—/" containsString:[line substringFromIndex:line.length-1]]) done = 0;
        NSMutableArray<NSNumber *> *below = [NSMutableArray array];
        CGRect box = boxes[index];
        for (NSUInteger i = 0; done && i < lines.count; i++) {
            CGFloat down = CGRectGetMidY(boxes[i])-CGRectGetMidY(box), high = MAX(box.size.height,boxes[i].size.height);
            // Up to double spacing. The words decide, the place only says which lines can come next.
            // A box of capitals can be as low as .63 of the letter size, and double spacing is up to 2.44 of it.
            BOOL next = down > high*.4 && down < high*4 && CGRectGetMinX(boxes[i]) < CGRectGetMaxX(box);
            // That far down it is the next line only when no other one stands in between.
            CGRect both = CGRectUnion(box,boxes[i]);
            for (NSUInteger j = 0; next && down >= high*3 && j < lines.count; j++) {
                CGFloat between = CGRectGetMidY(boxes[j])-CGRectGetMidY(box);
                next = between <= high*.4 || between >= down-high*.4 ||
                    CGRectGetMinX(boxes[j]) >= CGRectGetMaxX(both) || CGRectGetMaxX(boxes[j]) <= CGRectGetMinX(both);
            }
            if (next) [below addObject:@(i)];
        }
        [below sortUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
            const CGRect one = boxes[a.unsignedIntegerValue], two = boxes[b.unsignedIntegerValue];
            CGFloat near = hypot(CGRectGetMidY(one)-CGRectGetMidY(box),CGRectGetMinX(one)-CGRectGetMinX(box)),
                far = hypot(CGRectGetMidY(two)-CGRectGetMidY(box),CGRectGetMinX(two)-CGRectGetMinX(box));
            return near < far ? NSOrderedAscending : near > far ? NSOrderedDescending : NSOrderedSame;
        }];
        for (NSNumber *next in below)
            if (follow(lines,boxes,next.unsignedIntegerValue,0,phrase,done,found)) return YES;
    }
    [found removeLastObject];
    return NO;
}

// Every place the phrase stands, each as its lines from the first to the last. A sentence that
// runs over the end of a line is followed to where it ends. Letter by letter, no guessing.
static NSArray<NSArray<NSArray *> *> *places(NSArray<NSString *> *read, const CGRect *boxes, NSString *phrase) {
    NSMutableArray *words = [NSMutableArray array];
    for (NSString *part in [comparable(phrase) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet])
        if (part.length) [words addObject:part];
    NSString *wanted = [words componentsJoinedByString:@" "];
    NSMutableArray *all = [NSMutableArray array], *lines = [NSMutableArray array];
    for (NSString *line in read) [lines addObject:comparable(line)];
    // Vision can miss the period at the end of a sentence. Where nothing stands as it was asked for,
    // the mark that closes it does not decide.
    NSUInteger end = wanted.length;
    while (end && [@".,;\"' " containsString:[wanted substringWithRange:NSMakeRange(end-1,1)]]) end--;
    NSString *open = [wanted substringToIndex:end];
    for (NSString *asked in open.length == wanted.length ? @[wanted] : @[wanted, open]) {
        if (!asked.length || all.count) break;
        for (NSUInteger i = 0; i < lines.count; i++) {
            for (NSUInteger at = 0; at < [lines[i] length]; at++) {
                if (at && inWord(lines[i],at-1)) continue;
                NSMutableArray *found = [NSMutableArray array];
                if (!follow(lines,boxes,i,at,asked,0,found)) continue;
                NSArray *last = found.lastObject;
                NSString *line = lines[[last[0] unsignedIntegerValue]];
                NSUInteger after = NSMaxRange([last[1] rangeValue]);
                // 5 without its period is still no part of 5.50.
                if (asked != wanted && after < line.length && [line characterAtIndex:after] != ' ' && inWord(line,after+1)) continue;
                [all addObject:found];
                at = NSMaxRange([found[0][1] rangeValue])-1;
            }
        }
    }
    return all;
}

// Vision can read one printed line two times, one box in the other. The same words that begin
// at the same print are one place, and the box closer to the letters stays.
static void add(NSMutableArray<NSArray<NSValue *> *> *marks, NSArray<NSValue *> *mark) {
    CGRect box = mark[0].rectValue;
    for (NSUInteger i = 0; i < marks.count; i++) {
        CGRect other = marks[i][0].rectValue;
        CGFloat shared = MIN(CGRectGetMaxX(box),CGRectGetMaxX(other))-MAX(CGRectGetMinX(box),CGRectGetMinX(other));
        if (shared < MIN(box.size.width,other.size.width)*.5 ||
            fabs(CGRectGetMidY(box)-CGRectGetMidY(other)) > MAX(box.size.height,other.size.height)*.4) continue;
        if (box.size.height < other.size.height) marks[i] = mark;
        return;
    }
    [marks addObject:mark];
}

// Only bytes the person already sent. Return how many places match, at most two. `rects` takes
// their lines as normalized top-left boxes, `lines` how many each has. Never a transcript.
// A redacted or ambiguous phrase cannot be guessed.
int rv_find_phrase(const void *bytes, size_t length, const char *phrase, double *rects, int *lines) {
    @autoreleasepool {
        if (!bytes || !length || !phrase || !rects || !lines) return 0;
        NSString *line = [NSString stringWithUTF8String:phrase];
        if (line.length < 2 || line.length > 320) return 0;
        NSData *image = [NSData dataWithBytesNoCopy:(void *)bytes length:length freeWhenDone:NO];
        VNRecognizeTextRequest *text = [VNRecognizeTextRequest new];
        text.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        text.usesLanguageCorrection = NO;
        // Small UI labels are often only a dozen pixels tall. Keep the
        // same crop and normalized coordinates. Do not relax matching.
        CIImage *input = [CIImage imageWithData:image options:@{ kCIImageApplyOrientationProperty:@YES }];
        CGSize size = input.extent.size;
        if (!input || size.width < 1 || size.height < 1 || size.width*size.height > 32000000) return 0;
        if (MAX(size.width,size.height) <= 1600)
            input = [input imageByApplyingTransform:CGAffineTransformMakeScale(2,2)];
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCIImage:input options:@{}];
        if (![handler performRequests:@[text] error:nil]) return 0;
        NSMutableArray<VNRecognizedText *> *matches = [NSMutableArray array];
        NSMutableArray<NSString *> *read = [NSMutableArray array];
        NSMutableData *boxes = [NSMutableData data];
        for (VNRecognizedTextObservation *item in text.results) {
            // The phrase was read by Rich and is read again here. When both agree letter by
            // letter, a middling confidence for the whole line is no reason to drop it.
            VNRecognizedText *match = [item topCandidates:1].firstObject;
            if (!match.string.length || match.confidence < 0.5) continue;
            CGRect at = item.boundingBox;
            CGRect box = CGRectMake(at.origin.x*size.width,(1-CGRectGetMaxY(at))*size.height,at.size.width*size.width,at.size.height*size.height);
            [matches addObject:match];
            [read addObject:match.string];
            [boxes appendBytes:&box length:sizeof box];
        }
        NSArray<NSArray<NSArray *> *> *all = places(read,boxes.bytes,line);
        NSMutableArray<NSArray<NSValue *> *> *marks = [NSMutableArray array];
        for (NSArray<NSArray *> *place in all) {
            NSMutableArray<NSValue *> *mark = [NSMutableArray array];
            for (NSArray *part in place) {
                VNRectangleObservation *box = [matches[[part[0] unsignedIntegerValue]] boundingBoxForRange:[part[1] rangeValue] error:nil];
                if (!box || CGRectIsEmpty(box.boundingBox) ||
                    !CGRectContainsRect(CGRectMake(0,0,1,1),box.boundingBox)) return 0;
                CGRect at = box.boundingBox;
                at.origin.y = 1-CGRectGetMaxY(at);
                [mark addObject:[NSValue valueWithRect:at]];
            }
            add(marks,mark);
            if (marks.count > 2) return 0;
        }
        double *next = rects;
        for (NSUInteger i = 0; i < marks.count; i++) {
            lines[i] = (int)marks[i].count;
            for (NSValue *box in marks[i]) {
                CGRect at = box.rectValue;
                *next++ = CGRectGetMinX(at);
                *next++ = CGRectGetMinY(at);
                *next++ = CGRectGetWidth(at);
                *next++ = CGRectGetHeight(at);
            }
        }
        return (int)marks.count;
    }
}
