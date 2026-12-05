import AppKit
import RichDesktopCore

extension WindowIdentity {
    var attachment: WorkspaceWindow.Attachment {
        .init(process: process, launched: launched, number: number)
    }
}

extension WorkspaceWindow.Attachment {
    var identity: WindowIdentity { .init(process: process, launched: launched, number: number) }
}

extension RestingDesktop.Display {
    @MainActor init?(_ screen: NSScreen) {
        guard let display = DisplayCoordinates(screen: screen) else { return nil }
        self.init(coordinates: display)
    }

    init?(coordinates display: DisplayCoordinates) {
        guard let value = CGDisplayCreateUUIDFromDisplayID(display.id)?.takeRetainedValue(),
              let uuid = UUID(uuidString: CFUUIDCreateString(nil, value) as String) else { return nil }
        self.init(id: uuid, frame: display.nativeFrame, scale: display.scale)
    }
}

/// A missing visible row can mean another Space, a minimized window, a sheet
/// or a temporarily unresponsive app. Only positive lifetime evidence retires
/// a document. A failed or ambiguous AX lookup suspends the whole group.
struct RestingWindows {
    var visible: [UUID: NativeWindow] = [:]
    var gone = Set<UUID>()

    static func observe(_ record: RestingDesktop, known: [UUID: NativeWindow]) -> Self {
        var result = Self()
        let owners = record.groups.values.flatMap(\.owners)
        let processes = Set(owners.map { $0.value.process })
        let apps = processes.compactMap { NSRunningApplication(processIdentifier: $0) }
        let stack = WindowAccessibility.order().filter { processes.contains($0.process) }
        // This check runs off the input path. Give a redrawing document
        // the same bounded allowance as placement verification. A single
        // short child timeout would suspend both neighbors and take the
        // keyboard away from an otherwise valid divider.
        let matches = WindowAccessibility.visibleMatches(in: stack, applications: apps.filter { !$0.isHidden },
                                                         timeout: 0.6, includeSources: false, boundOwnerReads: true)
        let all = owners.allSatisfy { matches[$0.value.number] != nil } ? nil :
            CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
        let numbers = all.map { Set($0.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }) }
        for (id, owner) in owners {
            guard let app = apps.first(where: { $0.processIdentifier == owner.process }) else {
                if kill(owner.process, 0) != 0 && errno == ESRCH { result.gone.insert(id) }
                continue
            }
            guard let launched = app.windowLaunchDate else { continue }
            if launched != owner.launched || app.isTerminated {
                result.gone.insert(id)
                continue
            }
            if let live = matches[owner.number], live.identity == owner.identity {
                if let old = known[id], !CFEqual(old.element, live.element) {
                    result.gone.insert(id)
                } else {
                    result.visible[id] = live
                }
            } else if let numbers, !numbers.isEmpty, !numbers.contains(owner.number), !app.isHidden {
                if let old = known[id], WindowAccessibility.visibility(of: old) != .closed { continue }
                result.gone.insert(id)
            }
        }
        return result
    }
}
