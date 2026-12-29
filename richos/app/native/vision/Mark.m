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

static NSRegularExpression *literalPhrase(NSString *line) {
    NSArray *parts = [normalized(line) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSMutableArray *words = [NSMutableArray array];
    for (NSString *part in parts) if (part.length)
        [words addObject:[NSRegularExpression escapedPatternForString:part]];
    if (!words.count) return nil;
    NSString *word = @"[\\p{L}\\p{N}]";
    NSString *pattern = [NSString stringWithFormat:@"(?<!%@)%@(?!%@)",word,
        [words componentsJoinedByString:@"\\s+"],word];
    return [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:nil];
}

// Only bytes the person already sent. Return normalized top-left boxes,
// never a transcript. A redacted or ambiguous phrase cannot be guessed.
int rv_find_phrase(const void *bytes, size_t length, const char *phrase, double *rects) {
    @autoreleasepool {
        if (!bytes || !length || !phrase || !rects) return 0;
        NSString *line = [NSString stringWithUTF8String:phrase];
        if (line.length < 2 || line.length > 320) return 0;
        NSRegularExpression *phraseMatch = literalPhrase(line);
        if (!phraseMatch) return 0;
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
        int count = 0;
        for (VNRecognizedTextObservation *item in text.results) {
            // The phrase was read by Rich and is read again here. When both agree letter by
            // letter, a middling confidence for the whole line is no reason to drop it.
            VNRecognizedText *match = [item topCandidates:1].firstObject;
            if (!match || match.confidence < 0.5) continue;
            NSString *observed = normalized(match.string);
            NSArray *hits = [phraseMatch matchesInString:observed options:0 range:NSMakeRange(0,observed.length)];
            for (NSTextCheckingResult *hit in hits) {
                NSRange found = hit.range;
                if (count == 2) return 0;
                VNRectangleObservation *box = [match boundingBoxForRange:found error:nil];
                if (!box || CGRectIsEmpty(box.boundingBox) ||
                    !CGRectContainsRect(CGRectMake(0,0,1,1),box.boundingBox)) return 0;
                rects[count*4] = CGRectGetMinX(box.boundingBox);
                rects[count*4+1] = 1-CGRectGetMaxY(box.boundingBox);
                rects[count*4+2] = CGRectGetWidth(box.boundingBox);
                rects[count*4+3] = CGRectGetHeight(box.boundingBox);
                count++;
            }
        }
        return count;
    }
}
