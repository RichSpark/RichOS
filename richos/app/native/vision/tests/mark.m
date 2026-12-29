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

        // Clauses in capitals with wide line spacing, in the boxes this Mac's recognizer gave them:
        // Georgia 16 px at 2.3 times the letter size, Arial 16 px at 2.4, Times New Roman 24 px at 2.7.
        // Last, the lowest box measured for that Times, 17 px, on both lines.
        page = @[@"FIT FOR A PARTICULAR PURPOSE, AND THE BUYER WAIVES", @"EVERY CLAIM FOR LOST PROFITS UNDER THIS AGREEMENT."];
        const CGRect wide[][2] = {
            {{{512.6,262.5},{471,12.5}},{{516.8,300},{475.1,12.5}}},
            {{{514.9,163},{477.2,13}},{{514.9,205},{427,13}}},
            {{{516.8,83},{787.7,17}},{{516.8,145.8},{391.8,21.2}}},
            {{{516.8,83},{787.7,17}},{{516.8,147.8},{391.8,17}}},
        };
        for (NSUInteger i = 0; i < sizeof wide/sizeof *wide; i++) {
            hits = places(page,wide[i],[page componentsJoinedByString:@" "]);
            assert(hits.count == 1 && [hits[0] count] == 2);
            // The next paragraph stands there just the same. Its words are not the clause's.
            assert(!places(@[page[0],@"THE SELLER ACCEPTS NO OTHER DUTY."],wide[i],[page componentsJoinedByString:@" "]).count);
        }
        // As far down in narrow spacing there are lines in between, and it is not the next one.
        assert(!seen(@[@"interest at 1.5% per", @"year.", @"a", @"month"],@"1.5% per month").count);

        // Read from one printed clause each. Arial 32 px and Times New Roman 32 px lost the period.
        page = @[@"AN INVOICE NOT PAID WITHIN 30 DAYS BEARS INTEREST AT 1.5% PER", @"MONTH ON THE UNPAID AMOUNT"];
        NSString *clause = [page componentsJoinedByString:@" "];
        const CGRect dropped[][2] = {
            {{{521,75},{1092,29.2}},{{504,119},{540,36}}},
            {{{521,70.8},{1050.3,33.3}},{{504,142.9},{528,36.1}}},
        };
        for (NSUInteger i = 0; i < 2; i++) for (NSString *end in @[@"", @".", @",", @";", @".”", @"’"]) {
            hits = places(page,dropped[i],[clause stringByAppendingString:end]);
            assert(hits.count == 1 && [hits[0] count] == 2);
        }
        // Only the very end, never a word, and never a part of a number.
        assert(!found(@"INTEREST AT 15% PER MONTH", @"INTEREST AT 1.5% PER MONTH."));
        assert(!found(@"ON THE UNPAID AMOUNTS", @"ON THE UNPAID AMOUNT."));
        assert(!found(@"a fee of 5,000 dollars", @"a fee of 5."));
        assert(!found(@"a fee of 5.50 dollars", @"a fee of 5,"));
        assert(!found(@"Anything", @".”"));
        // Where it is printed as asked for, that is the place.
        assert(seen(@[@"Payment terms", @"These are the payment terms."],@"payment terms.").count == 1);

        // Times New Roman 24 px, printed once and its first line read two times, one box in the other:
        // the whole clause and then only BEARS INTEREST, as the recognizer placed them.
        const CGRect twice[][2][2] = {
            {{{{504,71},{804,36.1}},{{516.8,125},{391.8,21}}},{{{516.8,83},{791.9,17}},{{516.8,125},{391.8,21}}}},
            {{{{516,71},{792,36.1}},{{516.8,133},{395.9,21.2}}},{{{516.8,83},{791.9,17}},{{516.8,133},{395.9,21.2}}}},
            {{{{972,71},{198,36}}},{{{971.8,83},{199.8,17}}}},
        };
        for (NSUInteger i = 0; i < 3; i++) for (NSUInteger first = 0; first < 2; first++) {
            NSMutableArray *marks = [NSMutableArray array];
            for (NSUInteger k = 0; k < 2; k++) {
                const CGRect *one = twice[i][k ? !first : first];
                NSMutableArray *mark = [NSMutableArray arrayWithObject:[NSValue valueWithRect:one[0]]];
                if (i < 2) [mark addObject:[NSValue valueWithRect:one[1]]];
                add(marks,mark);
            }
            // The box closer to the letters is the one that is underlined.
            assert(marks.count == 1 && [marks[0][0] rectValue].size.height == 17);
        }
        // The same words further on in the line or on the line below are another place.
        for (NSValue *other in @[[NSValue valueWithRect:CGRectMake(1180,83,199.8,17)],[NSValue valueWithRect:CGRectMake(971.8,111.8,199.8,17)]]) {
            NSMutableArray *marks = [NSMutableArray array];
            add(marks,@[[NSValue valueWithRect:twice[2][0][0]]]);
            add(marks,@[other]);
            assert(marks.count == 2);
        }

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
