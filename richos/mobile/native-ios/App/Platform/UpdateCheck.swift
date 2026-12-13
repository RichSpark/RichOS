import Foundation
import StoreKit  // `Storefront`; its own `AppStore` type is why the store below is named `RichOSCore.AppStore`
import RichOSCore

/// The update check's platform half: the request, this app's own version and storefront, and the
/// file the last valid policy is kept in. The rules and the schedule are the core's
/// (`UpdatePolicyController`); this only wires them to iOS.
///
/// The request is `GET https://updates.richos.ceo/v1/policy/ios-native` and nothing else: no header
/// of ours, no body, cookie or query, on an ephemeral session with no cache (the service README,
/// "Hosted service"). It goes straight to Cloudflare, never through the paired Mac. Release builds
/// only: the Debug build's notices are fixtures (`upd-banner`, `upd-dialog`, `upd-blocking`) and never
/// read the production policy.
@MainActor
enum UpdateCheck {
    /// The saved policy and dismissal, beside the saved state and out of backups like it.
    static var recordFile: URL { LocalOnlyStorage.appRoot.appendingPathComponent("update-policy.json") }

    /// The policy is a few hundred bytes; anything far larger is not a policy.
    static let largestPolicy = 64 * 1024

    static func make(store: RichOSCore.AppStore) -> UpdatePolicyController {
        let session = makeSession()
        let file = recordFile, limit = largestPolicy
        let ports = UpdatePolicyController.Ports(
            fetch: {
                var request = URLRequest(url: UpdateRules.policyURL)
                request.httpMethod = "GET"
                let (data, response) = try await session.data(for: request)
                // 503 is "no policy yet"; anything but 200 keeps the policy already held.
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= limit else {
                    throw URLError(.badServerResponse)
                }
                return data
            },
            load: { try? Data(contentsOf: file) },
            save: { data in
                _ = try? LocalOnlyStorage.prepare(file.deletingLastPathComponent())
                try data.write(to: file, options: .atomic)
            },
            now: { SystemClock().nowMs() })
        let controller = UpdatePolicyController(ports: ports, client: client(storefront: nil))
        controller.busy = { [weak store] in store.map { UpdatePolicyController.isBusy($0.state) } ?? false }
        controller.onChange = { [weak store] notice, voicePaused, textPaused in
            store?.receive(.updatePolicy(notice, voicePaused: voicePaused, textPaused: textPaused))
        }
        // The storefront comes from StoreKit, asynchronously; until it does no release is offered.
        Task { @MainActor [weak controller] in
            let code = await Storefront.current?.countryCode
            guard let controller, let code else { return }
            controller.setClient(client(storefront: code))
        }
        return controller
    }

    /// This build, as the App Store knows it.
    static func client(storefront: String?) -> UpdateClient {
        let info = Bundle.main.infoDictionary ?? [:]
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return UpdateClient(version: info["CFBundleShortVersionString"] as? String ?? "0",
                            build: info["CFBundleVersion"] as? String ?? "0",
                            osVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                            appId: AppLinks.appStoreID,
                            storefront: storefront)
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        // A phone that is offline fails at once and the next check (a minute on, or the next return
        // to the front) tries again; nothing waits for connectivity in the background.
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }
}
