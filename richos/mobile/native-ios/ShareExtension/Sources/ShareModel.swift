import Foundation
import ImageIO
import Observation
import RichOSCore
import UIKit

/// The Share sheet's state (round-12 group 16/17 `share-*`), on the main actor because SwiftUI reads
/// it. Every decision that is not drawing lives in the shared, tested code: the inbox, the Mac's
/// limits and the 3-second rule (`App/Platform/Shared/`).
@MainActor
@Observable
final class ShareModel {
    enum Phase: Equatable {
        /// Reading what was shared (milliseconds; nothing is announced).
        case loading
        /// `share-compose`, `share-compose-many`, `share-compose-file`, `share-too-large`.
        case compose
        /// The Send pill is a spinner.
        case sending
        /// `share-sent` or `share-saved`; the sheet leaves after the hold.
        case done(ShareOutcome)
        /// `share-unpaired`.
        case unpaired
        /// Nothing the Mac can take was shared, or it could not be kept: the reason, plainly.
        case failed(String)
    }

    struct Preview: Identifiable {
        var id = UUID()
        var name: String
        var mediaType: String
        var bytes: Int
        /// A small decoded image for photos (never the full photo).
        var thumbnail: UIImage?
        var isPhoto: Bool { AttachmentRules.isPhoto(mediaType) }
    }

    private(set) var phase: Phase = .loading
    private(set) var previews: [Preview] = []
    /// The first file over the Mac's limit, for `share-too-large`.
    private(set) var tooLarge: (name: String, bytes: Int)?
    var caption = ""
    let context: ShareContext

    @ObservationIgnored private var staged: [StagedShareFile] = []
    @ObservationIgnored private let inbox: ShareInbox?
    @ObservationIgnored private let transport: (any MacRequests)?
    @ObservationIgnored private let stagingDirectory: URL
    @ObservationIgnored private let finish: @MainActor () -> Void

    var photoCount: Int { previews.filter(\.isPhoto).count }
    var canSend: Bool { phase == .compose && tooLarge == nil && !staged.isEmpty }

    enum Pane { case compose, chats, companies }
    private(set) var pane: Pane = .compose
    private(set) var destination: ShareDirectory.Destination?
    private var draftID: String?
    var hasChats: Bool { context.directory?.list(company: nil, search: nil).isEmpty == false }
    var canChange: Bool { hasChats || (context.directory?.companies.count ?? 0) > 1 }

    func change() {
        guard phase == .compose, canChange else { return }
        if !hasChats {
            draftID = destination?.id
            pane = .companies
        } else {
            pane = .chats
        }
    }

    func back() { pane = pane == .companies && hasChats ? .chats : .compose }

    func choose(_ chat: Chat) {
        destination = context.directory?.address(chat)
        pane = .compose
    }

    func newChat(in company: String?) {
        draftID = nil
        if let target = context.directory?.newChat(in: company), target.canSend {
            destination = target
            pane = .compose
        } else {
            pane = .companies
        }
    }

    func pick(_ company: String) {
        destination = context.directory?.newChat(in: company, draft: draftID)
        pane = .compose
    }

    init(inbox: ShareInbox?, transport: (any MacRequests)? = nil, finish: @escaping @MainActor () -> Void) {
        self.inbox = inbox
        self.finish = finish
        let snapshot = inbox?.snapshot() ?? .unpaired
        context = snapshot
        destination = snapshot.directory?.destination
        if let transport { self.transport = transport }
        else if snapshot.canSign == true, let pair = snapshot.pairing, let group = PlatformIdentity.shareSigningGroup {
            self.transport = ShareConnection(pair: pair, keys: KeychainIdentityStore(accessGroup: group))
        } else { self.transport = nil }
        stagingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-\(UUID().uuidString.lowercased())", isDirectory: true)
    }

    func load(_ providers: [NSItemProvider]) async {
        guard inbox != nil else {
            phase = .failed("RichConnect could not open its shared storage on this iPhone. Open RichConnect once, then share again.")
            return
        }
        guard context.paired, destination != nil || context.threadID != nil else {
            phase = .unpaired
            return
        }
        // The providers belong to this request; the loader is their only user from here on.
        nonisolated(unsafe) let providers = providers
        let loaded = await SharePayloadLoader(directory: stagingDirectory, limits: context.limits).load(providers)
        staged = loaded.files
        previews = loaded.files.map { file in
            Preview(name: file.suggestedName ?? file.url.lastPathComponent, mediaType: file.mediaType,
                    bytes: (try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0,
                    thumbnail: AttachmentRules.isPhoto(file.mediaType) ? Self.thumbnail(file.url) : nil)
        }
        if let first = loaded.tooLarge.first {
            tooLarge = first
            previews.append(Preview(name: first.name, mediaType: "application/octet-stream", bytes: first.bytes))
        }
        if staged.isEmpty && tooLarge == nil {
            phase = .failed("RichConnect can send photos, PDFs, Word, Excel and PowerPoint files, and text files. Nothing shared here is one of those.")
            return
        }
        phase = .compose
    }

    func cancel() {
        cleanUp()
        finish()
    }

    /// Send: keep it on the phone first, then try the Mac for up to 3 s.
    func send() {
        guard canSend, pane == .compose, let inbox else { return }
        if destination?.canSend == false {
            draftID = destination?.id
            pane = .companies
            return
        }
        let current = inbox.snapshot()
        let valid = destination.map { current.directory?.stillAddresses($0) == true }
            ?? (current.directory == nil && current.threadID == context.threadID)
        guard current.paired, current.pairing == context.pairing, valid else {
            phase = .failed("Your chats changed. Share again to choose where this goes.")
            return
        }
        let local = destination?.local ?? (context.localChat == true)
        let threadID = destination.map { $0.id ?? UUID().uuidString.lowercased() } ?? context.threadID
        guard let threadID, !threadID.isEmpty else { return }
        let company = destination?.startsChat == true ? destination?.companyID : nil
        phase = .sending
        let files = staged
        let caption = caption
        Task {
            let now = Int64((Date().timeIntervalSince1970 * 1000).rounded())
            let envelope: ShareEnvelope
            do {
                envelope = try inbox.write(caption: caption, files: files, threadID: threadID, nowMs: now,
                                           localChat: local ? true : nil, companyID: company,
                                           pairing: current.pairing, limits: context.limits)
            } catch {
                phase = .failed("RichConnect could not keep this on your iPhone, so nothing was sent. Try sharing it again.")
                return
            }
            let allowed = current.canSign == true
            let outcome = await ShareAttempt.run(envelope, inbox: inbox, transport: allowed ? transport : nil, online: true)
            phase = .done(outcome)
            cleanUp()
            try? await Task.sleep(for: outcome == .sent ? .milliseconds(1700) : .milliseconds(3600))
            finish()
        }
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: stagingDirectory)
    }

    private static func thumbnail(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 720]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

private extension ShareInbox {
    func snapshot() -> ShareContext {
        var context = ShareContext.read(container: container)
        guard context.paired else { return .unpaired }
        for item in loadAll() where item.pairing == nil || item.pairing == context.pairing {
            if item.delivery == .saved { context.canSign = false }
            context.directory?.includeShare(id: item.threadID, company: item.companyID, created: item.createdThreadID,
                                            waiting: item.delivery == .saved, at: item.createdAtMs)
        }
        return context
    }
}
