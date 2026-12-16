// Called on a RichOS worker thread. Only a deliberate connection can show
// the macOS prompt. Background refresh and approved writes never request access.
#import <EventKit/EventKit.h>
#import <CommonCrypto/CommonDigest.h>

static NSDictionary *stage(NSString *name) { return @{@"stage":name}; }

static NSString *digest(id value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:nil];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
    NSMutableString *s = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof hash; ++i) [s appendFormat:@"%02x", hash[i]];
    return s;
}

static NSDictionary *actor(EKParticipant *p) {
    if (![p.URL.scheme.lowercaseString isEqualToString:@"mailto"]) return @{};
    NSString *email = p.URL.resourceSpecifier.stringByRemovingPercentEncoding.lowercaseString;
    if (![email containsString:@"@"]) return @{};
    return @{@"email": email, @"name":p.name ?: @"", @"orgRelation": p.isCurrentUser ? @"self" : @"other"};
}

static NSNumber *ms(NSDate *date) { return @(llround(date.timeIntervalSince1970 * 1000)); }

static NSDictionary *row(EKEvent *e, EKCalendar *target) {
    NSString *cid = e.calendar.calendarIdentifier;
    NSString *eid = e.calendarItemIdentifier;
    if (!cid.length || !eid.length || !e.startDate || !e.endDate || e.status == EKEventStatusCanceled) return nil;
    NSMutableArray *attendees = [NSMutableArray array];
    for (EKParticipant *p in e.attendees) {
        if (p.isCurrentUser && p.participantStatus == EKParticipantStatusDeclined) return nil;
        NSDictionary *person = actor(p);
        if (person.count) [attendees addObject:person];
    }
    NSNumber *start = ms(e.startDate);
    NSString *idKey = digest(@[cid, eid, ms(e.occurrenceDate ?: e.startDate)]);
    BOOL onTarget = [cid isEqualToString:target.calendarIdentifier];
    BOOL editable = onTarget && target.allowsContentModifications && !e.isAllDay &&
        !e.hasRecurrenceRules && !e.isDetached && !e.hasAttendees && !e.organizer;
    NSMutableDictionary *r = [@{@"id":idKey, @"uid":e.calendarItemExternalIdentifier ?: eid,
        @"calendar":cid, @"onTarget":@(onTarget), @"editable":@(editable),
        @"title":e.title ?: @"", @"location":e.location ?: @"", @"url":e.URL.absoluteString ?: @"",
        @"start":start, @"end":ms(e.endDate), @"isAllDay":@(e.isAllDay),
        @"author":actor(e.organizer), @"attendees":attendees, @"modified":ms(e.lastModifiedDate)} mutableCopy];
    if (attendees.count) r[@"notes"] = e.notes ?: @"";
    r[@"etag"] = digest(r);
    return r;
}

NSNumber *richbrief_calendar_writable(NSString *cid, BOOL allowed) {
    // Boxing the logical expression directly emits a JSON number.
    return [NSNumber numberWithBool:cid.length && allowed];
}

// Query only the OS permission. Opening the source picker must not load events or ask for access.
int richbrief_calendar_access(void) {
    if (@available(macOS 14.0, *)) {
        switch ([EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent]) {
            case EKAuthorizationStatusNotDetermined: return 0;
            case EKAuthorizationStatusWriteOnly: return 1;
            case EKAuthorizationStatusFullAccess: return 2;
            default: return 3;
        }
    }
    return 3;
}

// The completion is the decision for this request. A second class-level
// status lookup can still reflect the state before the permission sheet.
NSString *richbrief_calendar_access_result(EKEventStore *store, BOOL prompt,
                                          EKAuthorizationStatus (^status)(void)) API_AVAILABLE(macos(14.0)) {
    EKAuthorizationStatus initial = status();
    if (initial == EKAuthorizationStatusFullAccess) return nil;
    if (!prompt || initial != EKAuthorizationStatusNotDetermined) return @"denied";
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSString *failure = nil;
    [store requestFullAccessToEventsWithCompletion:^(BOOL granted, NSError *error) {
        if (error) failure = @"failed";
        else if (!granted) failure = @"denied";
        dispatch_semaphore_signal(done);
    }];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 300LL*NSEC_PER_SEC))) return @"timeout";
    if (failure) return failure;
    // The first sync immediately opens a second store. Wait for EventKit
    // to publish the grant before activating the account, or that sync
    // can revoke the new snapshot. Only wait after a positive reply.
    for (int i = 0; i < 60; i++) {
        if (status() == EKAuthorizationStatusFullAccess) return nil;
        [NSThread sleepForTimeInterval:0.05];
    }
    return @"failed";
}

static NSDictionary *calendarRequest(NSDictionary *request) API_AVAILABLE(macos(14.0)) {
    EKEventStore *store = [EKEventStore new];
    NSString *failure = richbrief_calendar_access_result(store, [request[@"connect"] boolValue], ^{
        return [EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent];
    });
    if (failure) return stage(failure);
    NSArray *calendars = [store calendarsForEntityType:EKEntityTypeEvent];
    if (!calendars.count) return stage(@"empty");
    EKCalendar *target = store.defaultCalendarForNewEvents;
    NSString *cid = target.calendarIdentifier ?: @"";
    NSString *label = target ? [NSString stringWithFormat:@"%@ · %@",target.source.title,target.title] : @"Apple Calendar";
    if (request[@"target"] && (![request[@"target"] isEqual:cid] || ![request[@"account"] isEqual:label])) return stage(@"changed");
    // A saved invitation handoff is a point lookup, independent of the sync
    // window. Never guess by subject or time if the local identifier expired.
    if (request[@"calendarItem"]) {
        EKCalendarItem *item = [store calendarItemWithIdentifier:request[@"calendarItem"]];
        if (![item isKindOfClass:EKEvent.class] || ![item.calendar.calendarIdentifier isEqual:cid] ||
            ((EKEvent *)item).status == EKEventStatusCanceled) return stage(@"missing");
        NSMutableArray *addresses = [NSMutableArray array];
        for (EKParticipant *person in item.attendees) {
            NSString *address = actor(person)[@"email"];
            if (address) [addresses addObject:address];
        }
        return @{@"addresses":addresses, @"hasGuests":@(item.hasAttendees)};
    }
    NSNumber *writable = richbrief_calendar_writable(cid, target.allowsContentModifications);
    NSDictionary *edit = request[@"apply"];
    if ((edit || [request[@"manage"] boolValue]) && !writable.boolValue) return stage(@"readonly");
    NSDate *now = [NSDate date];
    NSPredicate *range = [store predicateForEventsWithStartDate:[now dateByAddingTimeInterval:-31*86400]
        endDate:[now dateByAddingTimeInterval:90*86400] calendars:calendars];
    NSArray *events = [store eventsMatchingPredicate:range];
    if (!events) return stage(@"failed");
    if (!edit) {
        NSMutableArray *rows = [NSMutableArray array];
        for (EKEvent *e in events) {
            NSDictionary *item = row(e, target);
            if (item) [rows addObject:item];
        }
        return @{@"stage":@"ready", @"accountId":label, @"target":cid, @"events":rows,
            @"writable":writable, @"fetchedAt":ms(now)};
    }
    // EventKit cannot add guests. Never turn a meeting into a solo event
    // or change one instance of a series on behalf of the whole series.
    if (!request[@"target"] || [edit[@"guests"] count]) return stage(@"unsupported");
    NSString *action = edit[@"action"];
    EKEvent *event = nil;
    BOOL cancel = [action isEqual:@"cancel"];
    if ([action isEqual:@"create"]) {
        if (![edit[@"title"] length] || !edit[@"start"]) return stage(@"invalid");
        event = [EKEvent eventWithEventStore:store];
        event.calendar = target;
    } else if (cancel || [action isEqual:@"edit"]) {
        for (EKEvent *e in events) {
            NSDictionary *item = row(e, target);
            if (![item[@"id"] isEqual:edit[@"id"]]) continue;
            if (event || ![item[@"etag"] isEqual:edit[@"etag"]]) return stage(@"changed");
            if (![item[@"editable"] boolValue]) return stage(@"unsupported");
            event = e;
        }
        if (!event) return stage(@"changed");
    } else return stage(@"invalid");
    if (edit[@"title"]) event.title = edit[@"title"];
    if (edit[@"location"]) event.location = edit[@"location"];
    if (edit[@"start"]) {
        if ([edit[@"start"] doubleValue] >= [edit[@"end"] doubleValue]) return stage(@"invalid");
        event.startDate = [NSDate dateWithTimeIntervalSince1970:[edit[@"start"] doubleValue]/1000];
        event.endDate = [NSDate dateWithTimeIntervalSince1970:[edit[@"end"] doubleValue]/1000];
    }
    NSError *error;
    BOOL saved = cancel ? [store removeEvent:event span:EKSpanThisEvent commit:YES error:&error]
                        : [store saveEvent:event span:EKSpanThisEvent commit:YES error:&error];
    if (saved && [action isEqual:@"create"] && [edit[@"inviteInCalendar"] boolValue]) {
        return @{@"stage":@"ready", @"calendarItem":event.calendarItemIdentifier ?: @""};
    }
    return stage(saved ? @"ready" : @"uncertain");
}

// One private ABI. The caller frees the returned buffer. No event data in
// argv, logs, temporary files or an externally callable helper.
char *richbrief_calendar(const char *input) {
    @autoreleasepool {
        @try {
            NSData *raw = [NSData dataWithBytes:input length:strlen(input)];
            NSDictionary *request = [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil];
            if (@available(macOS 14.0, *)) {
                if (![request isKindOfClass:NSDictionary.class]) return NULL;
                NSData *data = [NSJSONSerialization dataWithJSONObject:calendarRequest(request) options:0 error:nil];
                if (!data) return NULL;
                return strdup([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
            }
            return strdup("{\"stage\":\"unavailable\"}");
        } @catch (NSException *error) { return NULL; }
    }
}
