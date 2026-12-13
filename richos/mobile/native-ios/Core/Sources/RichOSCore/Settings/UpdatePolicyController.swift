import Foundation

/// Asks the hosted update policy and tells the app which notice to show: `createController` of
/// `richos/mobile/core/updates.js`, without the optional hint stream.
///
/// When it asks: on launch and on each return to the front (`start`), then every 60 seconds while the
/// app stays on screen (the README's foreground fallback, `updates.js` `setTimeout(…, 60000)`). Off
/// screen (`stop`) nothing is scheduled: no timer, no request, nothing in the background.
///
/// What it keeps: the last valid policy and the person's dismissal, saved across restarts, so an
/// offline launch still shows a required update. A newer revision replaces it; an equal or lower one
/// is ignored. A policy issued more than 5 minutes ahead or already expired is refused, and a kept
/// one that expires releases any block.
@MainActor
public final class UpdatePolicyController {
    public struct Ports: Sendable {
        /// The policy's bytes; throws for anything but a 200.
        public var fetch: @Sendable () async throws -> Data
        /// The saved record, read once at `restore`.
        public var load: @Sendable () async -> Data?
        /// Writes the saved record (a few hundred bytes, only on a new revision or a dismissal).
        public var save: @Sendable (Data) throws -> Void
        /// ms since 1970.
        public var now: @Sendable () -> Int64
        /// Waits `ms`; throws when canceled.
        public var sleep: @Sendable (Int64) async throws -> Void
        /// Where the policy comes from; a saved record from elsewhere has no authority here.
        public var authority: String

        public init(fetch: @escaping @Sendable () async throws -> Data,
                    load: @escaping @Sendable () async -> Data?,
                    save: @escaping @Sendable (Data) throws -> Void,
                    now: @escaping @Sendable () -> Int64,
                    sleep: @escaping @Sendable (Int64) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0)) * 1_000_000) },
                    authority: String = UpdateRules.policyURL.absoluteString) {
            self.fetch = fetch; self.load = load; self.save = save; self.now = now; self.sleep = sleep; self.authority = authority
        }
    }

    struct Saved: Codable {
        var authority: String
        var policy: UpdatePolicy?
        var dismissal: UpdateDismissal?
        /// The App Store storefront last read on this phone, so a kept block applies at launch before
        /// StoreKit answers again (absent in records written before it).
        var storefront: String?
    }

    private func record(policy: UpdatePolicy?, dismissal: UpdateDismissal?) throws -> Data {
        try JSONEncoder().encode(Saved(authority: ports.authority, policy: policy, dismissal: dismissal, storefront: client.storefront))
    }

    /// The foreground fallback (`updates.js`).
    public static let fallbackMs: Int64 = 60_000

    private let ports: Ports
    public private(set) var client: UpdateClient
    public private(set) var policy: UpdatePolicy?
    public private(set) var dismissal: UpdateDismissal?
    /// The last check failed (offline, 503, a refused policy). The kept policy still applies.
    public private(set) var lastCheckFailed = false
    /// A recording or a send is in progress (`isBusy`): no banner or dialog pops over it (a required
    /// update still does).
    public var busy: () -> Bool = { false }
    /// Told the notice and whether voice and text are paused, only when one of them changed.
    public var onChange: (UpdateNotice?, _ voicePaused: Bool, _ textPaused: Bool) -> Void = { _, _, _ in }

    private var active = false
    private var running: Task<Void, Never>?
    private var retry = false
    private var timer: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    /// What `onChange` last said. The app starts with no notice and voice not paused (both are
    /// TRANSIENT in `AppState`), so that is where this starts.
    private var reported: Reported? = Reported(notice: nil, voicePaused: false, textPaused: false)

    private struct Reported: Equatable {
        var notice: UpdateNotice?
        var voicePaused: Bool
        var textPaused: Bool
    }

    /// Busy as the reference client counts it (`core/client.js`: recording, or an outbox item sending).
    public static func isBusy(_ s: AppState) -> Bool {
        s.voice != nil || s.outbox.contains { $0.state == .sending }
    }

    public init(ports: Ports, client: UpdateClient) {
        self.ports = ports
        self.client = client
    }

    /// Reads the saved record. A record that is unreadable, from another authority or no longer valid
    /// has no authority and is ignored.
    public func restore() async {
        restore(from: await ports.load())
    }

    /// The same, from a record already read: the app reads it beside its saved state and applies it
    /// before the store reaches the screens or the Mac, so a kept required update holds the outbox
    /// from the first moment (a reconnect never delivers ahead of it).
    public func restore(from data: Data?) {
        guard let data, let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.authority == ports.authority else { return }
        if let kept = saved.policy, (try? UpdateRules.validate(kept)) != nil { policy = kept }
        dismissal = saved.dismissal
        if client.storefront == nil { client.storefront = saved.storefront }
        scheduleExpiry()
        emit()
    }

    /// What the rules decide now.
    public var decision: UpdateDecision {
        (try? UpdateRules.evaluate(policy, client: client, now: ports.now(), dismissal: dismissal, busy: busy())) ?? .normal
    }

    /// The app came to the front (launch, or back from the background): ask now, then every minute.
    public func start() {
        // What the kept policy decides NOW, before any request: one that expired while the phone was
        // away releases its block at once, whatever the network does.
        emit()
        if active {
            Task { await refresh(signal: true) }
            return
        }
        active = true
        scheduleExpiry()
        Task { await refresh(signal: true) }
    }

    /// The app left the screen: nothing more is scheduled until `start`, and a request in flight is
    /// canceled rather than answered in the background.
    public func stop() {
        active = false
        running?.cancel()
        timer?.cancel(); timer = nil
        expiry?.cancel(); expiry = nil
    }

    /// One check. A check asked for while one is in flight runs once more after it, so a return to the
    /// front is never answered by a request that began before it.
    public func refresh(signal: Bool = false) async {
        guard active else { return }
        if let running {
            retry = retry || signal
            await running.value
            return
        }
        let task = Task { @MainActor [ports] in
            do {
                let data = try await ports.fetch()
                try self.accept(data)
                self.lastCheckFailed = false
            } catch {
                self.lastCheckFailed = true
            }
            self.emit()
        }
        running = task
        await task.value
        running = nil
        timer?.cancel(); timer = nil
        guard active else { return }
        if retry {
            retry = false
            Task { await refresh(signal: true) }
        } else {
            timer = Task { @MainActor [ports] in
                do { try await ports.sleep(Self.fallbackMs) } catch { return }
                await self.refresh()
            }
        }
    }

    /// Takes a served policy. `false` for one this app already has or one older than it; throws for a
    /// policy that is invalid, for another app, or outside its validity period.
    @discardableResult
    public func accept(_ data: Data) throws -> Bool {
        let next = try JSONDecoder().decode(UpdatePolicy.self, from: data)
        try UpdateRules.validate(next)
        if next.revision <= (policy?.revision ?? 0) { return false }
        let now = ports.now()
        guard let issued = UpdateRules.moment(next.issuedAt), let expires = UpdateRules.moment(next.expiresAt),
              issued <= now + UpdateRules.futureSkewMs, expires > now else {
            throw UpdatePolicyError("Update policy is outside its validity period")
        }
        try ports.save(record(policy: next, dismissal: dismissal))
        policy = next
        lastCheckFailed = false
        scheduleExpiry()
        emit()
        return true
    }

    /// The person put the notice off ("Later"). Kept for the policy's `remindAfterSeconds`; a notice
    /// the policy does not let go comes back at the next check.
    public func dismiss() {
        guard decision.dismissible, let policy else {
            // Not the person's to put off: the notice goes straight back (the reference client
            // refuses the dismissal and keeps it up).
            reported = nil
            emit()
            return
        }
        let next = UpdateDismissal(revision: policy.notice ?? policy.revision, until: ports.now() + Int64(policy.remindAfterSeconds) * 1000)
        try? ports.save(record(policy: policy, dismissal: next))
        dismissal = next
        emit()
    }

    /// The installed app changed what it knows about itself (the storefront arrives after launch).
    public func setClient(_ value: UpdateClient) {
        let storefrontChanged = value.storefront != nil && value.storefront != client.storefront
        client = value
        // Kept with the policy, for the next launch (only when there is a policy to apply).
        if storefrontChanged, policy != nil { try? ports.save(record(policy: policy, dismissal: dismissal)) }
        emit()
    }

    /// Something `busy` reads changed.
    public func reevaluate() { emit() }

    /// The core's state was reset (Forget, a new pairing): tell it the policy again, even unchanged.
    public func resync() {
        reported = nil
        emit()
    }

    private func emit() {
        let d = decision
        var next = Reported(notice: d.notice, voicePaused: !d.recording, textPaused: !d.text)
        // Busy defers a notice that is not up yet; one already up stays through the send or recording
        // instead of blinking off and on with every message.
        if next.notice == nil, busy(), let shown = reported?.notice,
           shown == (try? UpdateRules.evaluate(policy, client: client, now: ports.now(), dismissal: dismissal))?.notice {
            next.notice = shown
        }
        guard next != reported else { return }
        reported = next
        onChange(next.notice, next.voicePaused, next.textPaused)
    }

    private func scheduleExpiry() {
        expiry?.cancel(); expiry = nil
        guard active, let policy, let expires = UpdateRules.moment(policy.expiresAt) else { return }
        let wait = expires - ports.now()
        guard wait > 0 else {
            emit()
            return
        }
        expiry = Task { @MainActor [ports] in
            do { try await ports.sleep(wait + 1) } catch { return }
            self.emit()
        }
    }
}
