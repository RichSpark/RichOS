import Foundation

/// The hosted update policy, as this app reads it: `GET https://updates.richos.ceo/v1/policy/ios-native`
/// (`richos/mobile/service/README.md`, "Hosted service" and "Targets"). The field names are the
/// service's; a policy that does not decode is refused, like one that fails `UpdateRules.validate`.
public struct UpdatePolicy: Codable, Equatable, Sendable {
    /// The verified App Store release a notice points at.
    public struct Release: Codable, Equatable, Sendable {
        public var version: String
        public var build: String
        public var minimumOS: String
        public var appId: String
        public var storefronts: [String]
        public var verifiedAt: String
    }

    public struct Minimum: Codable, Equatable, Sendable {
        public var version: String
        public var build: String
    }

    public var schema: Int
    public var revision: Int
    /// Only on the service's hourly renewal: the revision of the operator's publication it continues
    /// (`richos/mobile/service/README.md`). "Later" is kept for the notice, `notice ?? revision`, so it
    /// outlives renewals and resets with the operator's next publication.
    public var notice: Int?
    public var issuedAt: String
    public var expiresAt: String
    /// `none`, `banner`, `dialog` or `blocking`.
    public var severity: String
    public var title: String
    public var message: String
    public var allowDismiss: Bool
    public var remindAfterSeconds: Int
    public var latest: Release?
    public var minimum: Minimum?
    public var blockedBuilds: [String]?
    /// Only `text` and `recording` are allowed (`validate`).
    public var features: [String: Bool]?
    /// The app the record is for; this app accepts only `ios-native`.
    public var target: String?
}

/// The installed app, as the rules compare it.
public struct UpdateClient: Equatable, Sendable {
    public var version: String
    public var build: String
    public var osVersion: String
    /// This app's numeric App Store ID.
    public var appId: String?
    /// The App Store storefront the phone's account is in (ISO alpha-3, `USA`); `nil` when unknown,
    /// and then no release is offered (it may not be available there).
    public var storefront: String?

    public init(version: String, build: String, osVersion: String, appId: String?, storefront: String?) {
        self.version = version; self.build = build; self.osVersion = osVersion
        self.appId = appId; self.storefront = storefront
    }
}

/// A notice dismissed until a moment (ms since 1970). `revision` names the notice: its `notice` on a
/// renewal, else its own revision.
public struct UpdateDismissal: Codable, Equatable, Sendable {
    public var revision: Int
    public var until: Int64
}

/// What the rules decide for this app now.
public struct UpdateDecision: Equatable, Sendable {
    public enum Mode: String, Sendable { case none, banner, dialog, blocking }
    public var mode: Mode = .none
    public var blocked = false
    public var text = true
    public var recording = true
    public var expired = false
    public var dismissible = false
    public var revision: Int?
    /// The replacement's version, when a notice is shown.
    public var version: String?
    public var message: String?

    public static let normal = UpdateDecision()

    /// The core's notice for this decision: banner, dialog or the required-update takeover.
    public var notice: UpdateNotice? {
        let prominence: UpdateNotice.Prominence
        switch mode {
        case .none: return nil
        case .banner: prominence = .banner
        case .dialog: prominence = .dialog
        case .blocking: prominence = .required
        }
        return UpdateNotice(prominence: prominence, version: version ?? "", message: message ?? "")
    }
}

public struct UpdatePolicyError: Error, Equatable, CustomStringConvertible {
    public let description: String
    init(_ description: String) { self.description = description }
}

/// The client rules of `richos/mobile/core/updates.js` (`compare`, `releaseCompare`, `validate`,
/// `evaluate`), line for line, plus the native rule the service README adds: a policy whose `target`
/// is not this app's is refused. Pure: no network, no clock, no storage.
public enum UpdateRules {
    /// This app's target and the route that serves it.
    public static let target = "ios-native"
    public static let policyURL = URL(string: "https://updates.richos.ceo/v1/policy/ios-native")!

    /// How far ahead of this phone's clock a policy may be issued (5 minutes).
    static let futureSkewMs: Int64 = 300_000
    static let dayMs: Int64 = 86_400_000
    /// JavaScript's `Number.MAX_SAFE_INTEGER`.
    static let maxSafe: Int64 = 9_007_199_254_740_991

    // MARK: versions

    /// `^\d+(\.\d+){0,3}$`, ASCII digits only.
    static func hasVersionShape(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
    }

    static func version(_ value: String) throws -> [Int64] {
        guard hasVersionShape(value), value.utf16.count <= 40 else { throw UpdatePolicyError("Invalid numeric version") }
        return try value.split(separator: ".").map { part in
            guard let n = Int64(part), n <= maxSafe else { throw UpdatePolicyError("Invalid numeric version") }
            return n
        }
    }

    public static func compare(_ a: String, _ b: String) throws -> Int {
        let x = try version(a), y = try version(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r ? 1 : -1 }
        }
        return 0
    }

    public static func releaseCompare(_ aVersion: String, _ aBuild: String, _ bVersion: String, _ bBuild: String) throws -> Int {
        let v = try compare(aVersion, bVersion)
        return v != 0 ? v : try compare(aBuild, bBuild)
    }

    // MARK: time

    /// An ISO 8601 moment in ms since 1970, with or without fractional seconds; `nil` if unreadable.
    public static func moment(_ value: String) -> Int64? {
        let styles = [Date.ISO8601FormatStyle(includingFractionalSeconds: true), Date.ISO8601FormatStyle()]
        for style in styles {
            if let date = try? style.parse(value) { return Int64((date.timeIntervalSince1970 * 1000).rounded()) }
        }
        return nil
    }

    // MARK: validate

    public static func validate(_ p: UpdatePolicy, target: String = UpdateRules.target) throws {
        guard p.schema == 1, p.revision >= 1, Int64(p.revision) <= maxSafe else { throw UpdatePolicyError("Invalid update policy revision") }
        guard let issued = moment(p.issuedAt), let expires = moment(p.expiresAt), expires > issued, expires - issued <= dayMs else {
            throw UpdatePolicyError("Policy lifetime must be at most 24 hours")
        }
        guard ["none", "banner", "dialog", "blocking"].contains(p.severity) else { throw UpdatePolicyError("Invalid update prominence") }
        guard p.title.utf16.count <= 100, p.message.utf16.count <= 1200 else { throw UpdatePolicyError("Invalid update copy") }
        guard (60...604_800).contains(p.remindAfterSeconds) else { throw UpdatePolicyError("Invalid update reminder") }
        if let release = p.latest {
            _ = try version(release.version); _ = try version(release.build); _ = try version(release.minimumOS)
            let idOK = (6...15).contains(release.appId.utf8.count) && release.appId.utf8.allSatisfy { (48...57).contains($0) }
            let storefrontsOK = !release.storefronts.isEmpty && release.storefronts.allSatisfy { s in
                s.utf8.count == 3 && s.utf8.allSatisfy { (65...90).contains($0) }
            }
            guard idOK, storefrontsOK else { throw UpdatePolicyError("Invalid verified App Store release") }
            guard let verified = moment(release.verifiedAt), verified <= issued, issued - verified <= dayMs else {
                throw UpdatePolicyError("Release availability needs recent verification")
            }
        }
        if p.severity != "none" && p.latest == nil { throw UpdatePolicyError("An update notice needs a verified replacement") }
        if let minimum = p.minimum {
            _ = try version(minimum.version); _ = try version(minimum.build)
            guard let latest = p.latest, try releaseCompare(minimum.version, minimum.build, latest.version, latest.build) <= 0 else {
                throw UpdatePolicyError("The verified replacement must satisfy the minimum version")
            }
        }
        if let blocked = p.blockedBuilds {
            let shaped = blocked.allSatisfy { entry in
                let halves = entry.split(separator: "+", omittingEmptySubsequences: false)
                return halves.count == 2 && hasVersionShape(String(halves[0])) && hasVersionShape(String(halves[1]))
            }
            guard blocked.count <= 100, shaped else { throw UpdatePolicyError("Invalid blocked builds") }
            if let latest = p.latest, blocked.contains("\(latest.version)+\(latest.build)") {
                throw UpdatePolicyError("The replacement build cannot also be blocked")
            }
        }
        if let features = p.features, features.keys.contains(where: { $0 != "text" && $0 != "recording" }) {
            throw UpdatePolicyError("Invalid feature switches")
        }
        // The service README, "Targets": a native client refuses a record that is not its own.
        guard p.target == target else { throw UpdatePolicyError("The update policy is for another app") }
    }

    // MARK: evaluate

    public static func evaluate(_ policy: UpdatePolicy?, client: UpdateClient, now: Int64,
                                dismissal: UpdateDismissal? = nil, busy: Bool = false) throws -> UpdateDecision {
        guard let p = policy else { return .normal }
        try validate(p)
        guard let issued = moment(p.issuedAt), let expires = moment(p.expiresAt) else { return .normal }
        if issued > now + futureSkewMs || expires <= now {
            var expired = UpdateDecision.normal
            expired.expired = true
            return expired
        }
        var result = UpdateDecision.normal
        result.text = p.features?["text"] ?? true
        result.recording = p.features?["recording"] ?? true
        result.revision = p.revision
        guard let latest = p.latest, client.appId == latest.appId,
              let storefront = client.storefront, latest.storefronts.contains(storefront),
              try compare(client.osVersion, latest.minimumOS) >= 0,
              try releaseCompare(client.version, client.build, latest.version, latest.build) < 0,
              p.severity != "none" else { return result }
        var affected = false
        if let minimum = p.minimum, try releaseCompare(client.version, client.build, minimum.version, minimum.build) < 0 { affected = true }
        if p.blockedBuilds?.contains("\(client.version)+\(client.build)") == true { affected = true }
        result.blocked = p.severity == "blocking" && affected
        result.mode = result.blocked ? .blocking : p.severity == "blocking" ? .dialog : UpdateDecision.Mode(rawValue: p.severity) ?? .none
        result.version = latest.version
        result.message = p.message
        result.dismissible = !result.blocked && p.allowDismiss
        let dismissed = result.dismissible && dismissal?.revision == (p.notice ?? p.revision) && (dismissal?.until ?? 0) > now
        if !result.blocked && (busy || dismissed) { result.mode = .none }
        return result
    }
}
