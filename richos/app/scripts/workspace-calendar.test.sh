#!/usr/bin/env bash
# run-tests: inputs richos/app/scripts/workspace-calendar.test.sh richos/tools/richos-service/lib richos/tools/richos-service/bin/richos-service.js richos/tools/richos-service/test/workspace.js richos/tools/richos-service/test/calendar-seed-acceptance.mjs richos/tools/richos-service/test/richbrief-calendar.js richos/tools/richos-service/lib/workspace/richbrief.js richos/tools/richos-service/lib/workspace/consent.js richos/tools/richos-service/lib/workspace/calendar-event.js richos/tools/richos-service/lib/workspace/richmeet-review.js richos/tools/richos-service/lib/workspace/registry.js richos/tools/richos-service/lib/workspace/richbrief-microsoft.js richos/tools/richos-service/test/richbrief-outlook.js richos/app/native/calendar/events.m richos/app/src-tauri/Info.plist richos/tools/richos-service/lib/workspace/richbrief-apple.js richos/tools/richos-service/test/richbrief-apple.js richos/tools/richos-service/test/richmeet-update.js richos/engine/scripts/richmeet.mjs
# run-tests: covers richos/tools/richos-service/bin/richos-service.js richos/tools/richos-service/lib/workspace/commands.js richos/tools/richos-service/lib/workspace/adapters/google-calendar.js richos/tools/richos-service/lib/workspace/adapters/microsoft-calendar.js richos/tools/richos-service/test/workspace.js richos/tools/richos-service/test/richbrief-calendar.js richos/tools/richos-service/lib/workspace/richbrief.js richos/tools/richos-service/lib/workspace/consent.js richos/tools/richos-service/lib/workspace/calendar-event.js richos/tools/richos-service/lib/workspace/richmeet-review.js richos/tools/richos-service/lib/workspace/registry.js richos/tools/richos-service/lib/workspace/richbrief-microsoft.js richos/tools/richos-service/test/richbrief-outlook.js richos/app/native/calendar/events.m richos/app/src-tauri/Info.plist richos/tools/richos-service/lib/workspace/richbrief-apple.js richos/tools/richos-service/test/richbrief-apple.js richos/tools/richos-service/test/richmeet-update.js
#
# The workspace service's own pure suite (`tools/richos-service/test/workspace.js`: adapters fed
# fixtures and injected clients, no network, no account), given a seat in the proof selector for
# the two calendar adapters it asserts on. Until 2026-10-14 no script suite claimed them, so a
# change to how a calendar event is normalized (the meeting link the meeting-notes prompt reads,
# handover review rv-20261014T105556Z-71dc7488-f9ab #3) was UNCOVERED at commit.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"
node richos/tools/richos-service/test/workspace.js
node richos/tools/richos-service/test/richbrief-calendar.js
node richos/tools/richos-service/test/richbrief-outlook.js
if [[ "$(uname -s)" == Darwin ]]; then
  xcrun clang -Wall -Werror -fobjc-arc -fsyntax-only richos/app/native/calendar/events.m
  # Check the bridge's actual NSNumber type without touching the event store.
  test_dir="$(mktemp -d "${TMPDIR%/}/rb-calendar-types-XXXXXXXX")"
  trap 'rm -f "$test_dir/types.m" "$test_dir/types" && rmdir "$test_dir"' EXIT
  cat > "$test_dir/types.m" <<'OBJC'
#import <Foundation/Foundation.h>
#import <EventKit/EventKit.h>
extern NSString *richbrief_calendar_access_result(EKEventStore *, BOOL, EKAuthorizationStatus (^)(void)) API_AVAILABLE(macos(14.0));
// Simulate first consent while the original status is still not determined.
// No access to the machine's calendars.
@interface PermissionReply : NSObject
@property NSInteger calls;
@property BOOL grant;
@property BOOL fail;
@end
@implementation PermissionReply
- (void)requestFullAccessToEventsWithCompletion:(EKEventStoreRequestAccessCompletionHandler)completion {
    self.calls++;
    completion(self.grant, self.fail ? [NSError errorWithDomain:@"test" code:1 userInfo:nil] : nil);
}
@end
extern NSNumber *richbrief_calendar_writable(NSString *, BOOL);
int main(void) {
  @autoreleasepool {
    if (@available(macOS 14.0, *)) {
      PermissionReply *reply = [PermissionReply new];
      EKEventStore *store = (id)reply;
      if (richbrief_calendar_access_result(store, NO, ^EKAuthorizationStatus{ return EKAuthorizationStatusFullAccess; })) return 1;
      if (![richbrief_calendar_access_result(store, NO, ^EKAuthorizationStatus{ return EKAuthorizationStatusNotDetermined; }) isEqual:@"denied"]) return 1;
      if (![richbrief_calendar_access_result(store, YES, ^EKAuthorizationStatus{ return EKAuthorizationStatusDenied; }) isEqual:@"denied"]) return 1;
      if (![richbrief_calendar_access_result(store, YES, ^EKAuthorizationStatus{ return EKAuthorizationStatusWriteOnly; }) isEqual:@"denied"]) return 1;
      if (reply.calls) return 1;
      reply.grant = YES;
      __block int reads = 0;
      if (richbrief_calendar_access_result(store, YES, ^EKAuthorizationStatus{
        return ++reads < 3 ? EKAuthorizationStatusNotDetermined : EKAuthorizationStatusFullAccess;
      })) return 1;
      if (reads != 3 || reply.calls != 1) return 1;
      reply.grant = NO;
      if (![richbrief_calendar_access_result(store, YES, ^EKAuthorizationStatus{ return EKAuthorizationStatusNotDetermined; }) isEqual:@"denied"]) return 1;
      reply.fail = YES;
      if (![richbrief_calendar_access_result(store, YES, ^EKAuthorizationStatus{ return EKAuthorizationStatusNotDetermined; }) isEqual:@"failed"]) return 1;
      if (reply.calls != 3) return 1;
    }
    for (NSNumber *allowed in @[@YES, @NO]) {
      NSDictionary *value = @{@"writable":richbrief_calendar_writable(@"calendar", allowed.boolValue)};
      NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
      NSDictionary *decoded = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
      NSNumber *actual = decoded[@"writable"];
      if (!actual || CFGetTypeID((__bridge CFTypeRef)actual) != CFBooleanGetTypeID()
          || actual.boolValue != allowed.boolValue) return 1;
    }
    if (richbrief_calendar_writable(@"", YES).boolValue) return 1;
  }
  return 0;
}
OBJC
  xcrun clang -Wall -Werror -fobjc-arc -framework Foundation -framework EventKit "$test_dir/types.m" richos/app/native/calendar/events.m -o "$test_dir/types"
  "$test_dir/types"
  /usr/libexec/PlistBuddy -c 'Print :NSCalendarsFullAccessUsageDescription' richos/app/src-tauri/Info.plist | grep -q RichBrief
fi
node richos/tools/richos-service/test/richbrief-apple.js
node richos/tools/richos-service/test/richmeet-update.js
