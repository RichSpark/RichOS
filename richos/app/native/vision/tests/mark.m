#undef NDEBUG
#import <assert.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import "../Mark.m"

static NSArray *seen(NSArray *lines, NSString *phrase) {
    CGRect boxes[8];
    for (NSUInteger i = 0; i < lines.count; i++) boxes[i] = CGRectMake(0,20*i,400,16);
    return places(lines,boxes,phrase);
}

static BOOL found(NSString *line, NSString *phrase) {
    return seen(@[line],phrase).count == 1;
}

// A page as a Mac with a Retina display has it, read by the recognizer of this Mac.
static int marked(NSArray *lines, NSString *phrase, double *rects, int *counts) {
    CGColorSpaceRef colors = CGColorSpaceCreateDeviceRGB();
    CGContextRef page = CGBitmapContextCreate(NULL,2880,1000,8,0,colors,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(page,1,1,1,1);
    CGContextFillRect(page,CGRectMake(0,0,2880,1000));
    CTFontRef font = CTFontCreateWithName(CFSTR("Georgia"),32,NULL);
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSAttributedString *words = [[NSAttributedString alloc] initWithString:lines[i] attributes:@{(id)kCTFontAttributeName:(__bridge id)font}];
        CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef)words);
        CGContextSetRGBFillColor(page,0,0,0,1);
        CGContextSetTextPosition(page,520,900-56.*i);
        CTLineDraw(line,page);
        CFRelease(line);
    }
    CGImageRef image = CGBitmapContextCreateImage(page);
    NSMutableData *png = [NSMutableData data];
    CGImageDestinationRef out = CGImageDestinationCreateWithData((CFMutableDataRef)png,CFSTR("public.png"),1,NULL);
    CGImageDestinationAddImage(out,image,NULL);
    assert(CGImageDestinationFinalize(out));
    CFRelease(out); CGImageRelease(image); CFRelease(font); CGContextRelease(page); CGColorSpaceRelease(colors);
    return rv_find_phrase(png.bytes,png.length,phrase.UTF8String,rects,counts);
}

int main(void) {
    @autoreleasepool {
        // Vision reads old-style figures this way.
        assert(found(@"An invoice not paid within 3o days bears interest", @"within 30 days"));
        assert(found(@"in a run of 5,ooo copies", @"5,000 copies"));
        assert(found(@"1oo copies", @"100 copies"));
        assert(!found(@"within 160 days", @"60 days"));
        assert(!found(@"within 36 days", @"30 days"));
        assert(!found(@"a 5oz jar", @"50z jar"));
        assert(found(@"14 days’ written notice", @"14 days' written notice"));
        assert(!found(@"Payment terms", @"Paymentterms"));
        assert(found(@"Payment  terms, see below", @"payment terms"));
        // A letter that gets longer in lower case, on the line or in the phrase.
        assert(found(@"Straße GmbH: Payment Terms", @"Payment Terms"));
        assert(found(@"Straße GmbH: PAYMENT TERMS", @"straße gmbh: payment terms"));
        assert(found(@"İstanbul office: Total Due", @"total due"));

        // A sentence runs over the end of its lines. Each line keeps its own part.
        NSArray *page = @[@"3. Payment terms", @"is due within 30 days. An invoice paid late bears interest at 1.5% per",
            @"month on the unpaid amount, counted from the day after it was due until the pay-", @"ment. Acme may ask for a receipt.", @"Payment terms"];
        NSArray *hits = seen(page,@"An invoice paid late bears interest at 1.5% per month on the unpaid amount, counted from the day after it was due until the payment.");
        assert(hits.count == 1 && [hits[0] count] == 3);
        for (NSUInteger i = 0; i < 3; i++) assert([hits[0][i][0] unsignedIntegerValue] == i+1);
        assert([[page[1] substringWithRange:[hits[0][0][1] rangeValue]] isEqual:@"An invoice paid late bears interest at 1.5% per"]);
        assert([[page[3] substringWithRange:[hits[0][2][1] rangeValue]] isEqual:@"ment."]);
        // One word less or another one in between is another sentence.
        assert(!seen(page,@"interest at 1.5% per on the unpaid amount").count);
        assert(!seen(page,@"interest at 1.5% per month on the amount").count);
        assert(!seen(@[@"16", @"0 days"],@"160 days").count);
        assert(seen(page,@"Payment terms").count == 2);
        // The line below, not one far down the page.
        assert(!seen(@[@"interest at 1.5% per", @"a", @"b", @"c", @"month"],@"1.5% per month").count);

        double rects[2*RVLines*4];
        int counts[2] = {0};
        page = @[@"Each invoice is due within 30 days of its date. An invoice not paid within 30 days bears interest at 1.5% per",
            @"month on the unpaid amount."];
        assert(marked(page,@"An invoice not paid within 30 days bears interest at 1.5% per month on the unpaid amount.",rects,counts) == 1);
        assert(counts[0] == 2);
        assert(rects[0]*2880 > 1100 && (rects[0]+rects[2])*2880 > 2000 && rects[1]*1000 < 100);
        assert(fabs(rects[4]*2880-520) < 20 && rects[6]*2880 < 500 && rects[5]*1000 > 100);
    }
}
