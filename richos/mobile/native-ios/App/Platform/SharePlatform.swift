import Foundation
import RichOSCore

/// The app's side of "Share to Rich": it tells the Share extension what it needs to know (paired
/// or not, which Mac, which conversation, the appearance), and it takes shares the extension saved
/// into the app's own outbox.
///
/// Both halves are called from the store's wiring in `App/App` (stream I1; the exact lines are in
/// the I3 handoff). Nothing here writes the app's state file.
enum SharePlatform {
    /// What the extension reads, derived from the app's state. Pure, so the headless tests can
    /// check it against fixtures.
    static func context(for state: AppState, macAcceptsAttachments: Bool, limits: AttachmentLimits? = nil,
                        verified: SharePairing? = nil) -> ShareContext {
        let paired = state.pairing == .paired && state.consentGiven
        let pairing = SharePairing(state)
        let directory = paired ? state.shareDirectory : nil
        // A final refusal blocks just that message. Pending sends still go first.
        let pending = state.outbox.contains { $0.state != .blocked }
        let local = directory?.local.first { $0.id == directory?.lastID }?.id
        return ShareContext(paired: paired,
                            macName: paired ? state.mac?.name : nil,
                            threadID: paired ? directory?.lastID ?? state.mac?.threadID : nil,
                            localChat: local != nil ? true : nil,
                            macAcceptsAttachments: paired && macAcceptsAttachments,
                            appearance: state.appearance.rawValue,
                            attachmentLimits: paired ? limits : nil,
                            pairing: pairing, directory: directory,
                            canSign: pairing != nil && pairing == verified && macAcceptsAttachments && !pending ? true : nil,
                            online: directory != nil && state.linkOpen ? true : nil)
    }

    /// Called only when the value mirrored by the app changes.
    static func mirror(_ context: ShareContext, inbox: ShareInbox? = .shared) {
        guard let inbox else { return }
        var next = context
        next.updatedAt = Date()
        try? next.write(container: inbox.container)
    }

    /// Shares waiting for the app, oldest first, after removing any the extension died writing.
    /// The core takes each into its outbox with the envelope's own identifiers and commit bytes
    /// (so a share the Mac already accepted comes back `duplicate`, never twice), then the app
    /// calls `taken(_:)`.
    static func waiting(nowMs: Int64, inbox: ShareInbox? = .shared) -> [ShareEnvelope] {
        guard let inbox else { return [] }
        inbox.sweepIncomplete(nowMs: nowMs)
        return inbox.loadAll()
    }

    /// The core has the share in its outbox (with copies of the files it needs): remove it here.
    static func taken(_ envelope: ShareEnvelope, inbox: ShareInbox? = .shared) {
        try? inbox?.remove(id: envelope.id)
    }
}
