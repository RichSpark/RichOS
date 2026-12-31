// DEVELOPMENT ONLY. Compiled only in Debug: this file is wrapped in `#if DEBUG` AND excluded from
// Release by `EXCLUDED_SOURCE_FILE_NAMES` in `project.yml`. `bin/rios sim check-release` proves the
// Release binary carries none of its markers.
//
// The Part 0 design that already passed on the preserved app (build plan §3.1 "Device bridge"): a
// command mailbox of UUID-named files in the app's own sandbox, polled by the app. No network
// listener, no URL scheme, nothing another app can reach. `bin/rios sim <command>` writes
// `<uuid>.request.json` into `Documents/rios-commands/` (found with `simctl get_app_container` on
// the simulator the CLI created) and reads `<uuid>.response.json`.
#if DEBUG
import Foundation
import UIKit
import RichOSCore
import RichOSFixtures

extension AppStore: CommandHost {
    public func currentState() async throws -> AppState { state }

    public func dispatch(_ action: Action) async throws -> AppState {
        await apply(action).value
        try check()
        return state
    }

    public func replace(with newState: AppState) async throws -> AppState {
        // A fixture is a still frame: close any live connection, then stop effects and ticks.
        await apply(.backgrounded(at: 0)).value
        effectsSuspended = true
        // A paired fixture is a phone that paired, so it holds that Mac's device key. Without it a
        // relaunch that resumes effects shows "Pair again", which is right for a phone whose key is
        // gone (security review I-2) and wrong for a fixture.
        if newState.pairing == .paired, let origin = newState.mac?.origin {
            _ = try? await PlatformEffects.identityStore().signer(for: origin)
        }
        await replaceOverwritingUnreadable(newState).value
        try check()
        return state
    }

    public func restart() async throws -> AppState {
        try await reloadFromStorage()
        return state
    }

    private func check() throws {
        if let persistenceProblem { throw CoreError(persistenceProblem) }
    }
}

enum DevBridge {
    /// A local image with a roof, a road and parking spaces. The viewer opens the same file.
    @MainActor private static func warehouse() throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 228)).image { canvas in
            func fill(_ color: UIColor, _ rect: CGRect) {
                color.setFill()
                canvas.fill(rect)
            }
            fill(UIColor(red: 0.35, green: 0.42, blue: 0.28, alpha: 1), CGRect(x: 0, y: 0, width: 400, height: 228))
            fill(.darkGray, CGRect(x: 32, y: 15, width: 332, height: 180))
            fill(.gray, CGRect(x: 0, y: 175, width: 400, height: 24))
            for i in 0..<24 {
                fill(.white, CGRect(x: 54 + i * 12, y: 139, width: 1, height: 20))
            }
            fill(.lightGray, CGRect(x: 60, y: 36, width: 218, height: 92))
            fill(.white, CGRect(x: 60, y: 36, width: 218, height: 46))
            for i in 0..<6 {
                fill(.gray, CGRect(x: 82 + i * 32, y: 49, width: 10, height: 10))
            }
        }
        let data = image.pngData()!
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("warehouse.png"))
        return data
    }

    static let directoryName = "rios-commands"
    /// `-rios-fixture <name>` on the launch command line starts the app in that fixture — how UI
    /// tests and `bin/rios sim launch <fixture>` reach a screen with no navigation.
    static let fixtureArgument = "rios-fixture"
    /// `-rios-appearance dark|light`, applied after the fixture, so every fixture can be
    /// photographed in both themes.
    static let appearanceArgument = "rios-appearance"
    static let notificationsArgument = "rios-notifications"
    /// `-rios-cards camera-denied`: cards raised on top of the fixture's, by the same action a person's
    /// choice raises them (the iPhone re-walk's R1: several cards share the bottom of the screen).
    static let cardsArgument = "rios-cards"
    /// Gesture tests advance the real clock and core against controlled effects.
    /// Screenshot fixtures retain their default still-frame behavior.
    static var interactiveFixture: Bool {
        UserDefaults.standard.string(forKey: fixtureArgument) != nil &&
        UserDefaults.standard.bool(forKey: "rios-interactive-fixture")
    }

    /// `-rios-microphone denied|granted|unknown`: the controlled microphone answer an interactive
    /// fixture starts with, standing in for the OS's (granted when absent). How the UI tests reach the
    /// microphone-off card (D03) through a real press.
    static var interactiveMicrophone: Permission {
        UserDefaults.standard.string(forKey: "rios-microphone").flatMap(Permission.init(rawValue:)) ?? .granted
    }

    @MainActor
    static func start(store: AppStore) async {
        if let name = UserDefaults.standard.string(forKey: fixtureArgument) {
            do {
                _ = try await store.replace(with: try Fixture.named(name).state)
                if ["chats-picture", "chats-second"].contains(name), let data = try? warehouse() {
                    _ = try await store.dispatch(.chat(.preview(id: name == "chats-picture" ? "warehouse" : "okay_email", thread: "lease", data: data)))
                }
                if interactiveFixture {
                    store.effectsSuspended = false
                    _ = try await store.dispatch(.microphonePermission(interactiveMicrophone))
                }
            } catch {
                print("rios: launch fixture refused: \(error)")
            }
        }
        if let raw = UserDefaults.standard.string(forKey: appearanceArgument) {
            if let appearance = Appearance(rawValue: raw) {
                _ = try? await store.dispatch(.setAppearance(appearance))
            } else {
                print("rios: launch appearance refused: '\(raw)'; known: dark, light")
            }
        }
        // `-rios-notifications not-asked|on|off|denied|...`: the notification state the first conversation
        // starts in, applied after the fixture. A fixture is one picture per screen; the empty
        // conversation with the notification offer under it (the iPhone walk's D1) is the same screen.
        if let raw = UserDefaults.standard.string(forKey: notificationsArgument) {
            if let status = Notifications.Status(rawValue: raw) {
                _ = try? await store.dispatch(.notificationsResult(status))
            } else {
                print("rios: launch notifications refused: '\(raw)'")
            }
        }
        // `-rios-cards camera-denied`, after everything above (the microphone-off card is raised by a real
        // press with `-rios-microphone denied`, D03).
        if let raw = UserDefaults.standard.string(forKey: cardsArgument) {
            for card in raw.split(separator: ",").map(String.init) {
                switch card {
                case "camera-denied":
                    _ = try? await store.dispatch(.attachPermissionDenied(.camera))
                default:
                    print("rios: launch card refused: '\(card)'; known: camera-denied")
                }
            }
        }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let mailbox = documents.appendingPathComponent(directoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: mailbox, withIntermediateDirectories: true)
        Task.detached(priority: .utility) { await poll(mailbox, store: store) }
    }

    /// Every 50 ms: answer each request once, atomically, then remove it.
    private static func poll(_ mailbox: URL, store: AppStore) async {
        let fm = FileManager.default
        while !Task.isCancelled {
            let names = (try? fm.contentsOfDirectory(atPath: mailbox.path)) ?? []
            for name in names.sorted() where name.hasSuffix(".request.json") {
                let request = mailbox.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: request) else { continue }
                try? fm.removeItem(at: request)
                let reply = await CommandRunner.respond(to: data, on: store)
                let token = String(name.dropLast(".request.json".count))
                let response = mailbox.appendingPathComponent("\(token).response.json")
                let staging = mailbox.appendingPathComponent("\(token).response.json.new")
                do {
                    try reply.write(to: staging, options: .atomic)
                    try fm.moveItem(at: staging, to: response)
                } catch {
                    print("rios: could not write \(response.lastPathComponent): \(error)")
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
#endif
