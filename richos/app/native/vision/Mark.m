#import <Vision/Vision.h>
#import <CoreImage/CoreImage.h>

// Only bytes the person already sent. Return normalized top-left boxes,
// never a transcript. A redacted or ambiguous phrase cannot be guessed.
int rv_find_phrase(const void *bytes, size_t length, const char *phrase, double *rects) {
    @autoreleasepool {
        if (!bytes || !length || !phrase || !rects) return 0;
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
        int count = 0;
        for (VNRecognizedTextObservation *item in text.results) {
            VNRecognizedText *match = [item topCandidates:1].firstObject;
            if (!match || match.confidence < 0.6) continue;
            NSRange rest = NSMakeRange(0,match.string.length);
            while (rest.length) {
                NSRange found = [match.string rangeOfString:line options:NSCaseInsensitiveSearch range:rest];
                if (found.location == NSNotFound) break;
                if (count == 2) return 0;
                VNRectangleObservation *box = [match boundingBoxForRange:found error:nil];
                if (!box || CGRectIsEmpty(box.boundingBox) ||
                    !CGRectContainsRect(CGRectMake(0,0,1,1),box.boundingBox)) return 0;
                rects[count*4] = CGRectGetMinX(box.boundingBox);
                rects[count*4+1] = 1-CGRectGetMaxY(box.boundingBox);
                rects[count*4+2] = CGRectGetWidth(box.boundingBox);
                rects[count*4+3] = CGRectGetHeight(box.boundingBox);
                count++;
                rest = NSMakeRange(NSMaxRange(found),match.string.length-NSMaxRange(found));
            }
        }
        return count;
    }
}
