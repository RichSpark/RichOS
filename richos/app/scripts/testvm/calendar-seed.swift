// Prepared by prepare-calendar.py for the signed test VM. Never inspect
// events, change an account or replace the user's default selection.
import Foundation
#if !CALENDAR_FIXTURE
import EventKit
import Darwin
#endif

enum Target { case missing, localWritable, other }

func prepare(inVM: Bool, fullAccess: () -> Bool, target: () -> Target,
             hasLocalCalendar: () -> Bool, createLocal: () throws -> Void) throws -> String {
    guard inVM else { return "refused-host" }
    guard fullAccess() else { return "no-full-access" }
    switch target() {
    case .localWritable: return "ready"
    case .other: return "default-not-local-or-writable"
    case .missing: break
    }
    // Creating another calendar will not fix a missing default on a
    // subsequent run. Never accumulate calendars while waiting for a sync.
    guard !hasLocalCalendar() else { return "select-existing-local-default" }
    try createLocal()
    return target() == .localWritable ? "created" : "select-new-local-default"
}

#if CALENDAR_FIXTURE
// No EventKit in this build. Exercise the same selection and write policy.
for (vm, access, initial, existing, after, expected, saves) in [
    (false, true, Target.missing, false, Target.localWritable, "refused-host", 0),
    (true, false, .missing, false, .localWritable, "no-full-access", 0),
    (true, true, .localWritable, true, .localWritable, "ready", 0),
    (true, true, .other, false, .other, "default-not-local-or-writable", 0),
    (true, true, .missing, true, .missing, "select-existing-local-default", 0),
    (true, true, .missing, false, .localWritable, "created", 1),
    (true, true, .missing, false, .missing, "select-new-local-default", 1),
] {
    var written = 0
    let result = try prepare(inVM: vm, fullAccess: { precondition(vm); return access },
                             target: { precondition(access); return written == 0 ? initial : after },
                             hasLocalCalendar: { existing }, createLocal: { written += 1 })
    precondition(result == expected && written == saves)
    print(result)
}
#else
func guest() -> Bool {
    var flag: Int32 = 0
    var size = MemoryLayout.size(ofValue: flag)
    return sysctlbyname("kern.hv_vmm_present", &flag, &size, nil, 0) == 0 && flag == 1
}

guard guest(), CommandLine.arguments.count == 2 else { exit(2) }
let report = URL(fileURLWithPath: CommandLine.arguments[1])
let store = EKEventStore()
func target() -> Target {
    guard let calendar = store.defaultCalendarForNewEvents else { return .missing }
    return calendar.source?.sourceType == .local && calendar.allowsContentModifications
        && !calendar.calendarIdentifier.isEmpty ? .localWritable : .other
}

let result: String
do {
    result = try prepare(inVM: true, fullAccess: {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }, target: target, hasLocalCalendar: {
        store.calendars(for: .event).contains { $0.source?.sourceType == .local && $0.allowsContentModifications }
    }, createLocal: {
        guard let source = store.sources.first(where: { $0.sourceType == .local }) else {
            throw NSError(domain: "MissingLocalSource", code: 1)
        }
        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = "RichOS QA"
        calendar.source = source
        try store.saveCalendar(calendar, commit: true)
        // EventKit's default is read-only. Re-read what RichOS will get.
        for _ in 0..<20 {
            store.reset()
            if target() == .localWritable { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
    })
} catch {
    let error = error as NSError
    result = "creation-failed \(error.domain) \(error.code)"
}
try result.write(to: report, atomically: true, encoding: .utf8)
#endif
