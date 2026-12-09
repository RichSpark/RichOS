import AppKit
import Combine
import Darwin
import OSLog
import RichFilesCore

struct BrowserTrashItem: Identifiable, Codable, Sendable {
    let id: UUID
    fileprivate let receipt: TrashReceipt

    fileprivate init(receipt: TrashReceipt) {
        id = UUID()
        self.receipt = receipt
    }

    var originalURL: URL { receipt.original.url }
    var trashedAt: Date { receipt.trashedAt }
    var trashURL: URL? { receipt.trashLocation }
    var reference: FileReference? { receipt.trashed }
    var canRestore: Bool { reference != nil }
}

@MainActor
final class BrowserActions: ObservableObject {
    private static let recoveryLog = Logger(subsystem: "app.richos.richfiles", category: "transfer")
    @Published private(set) var status = ""
    @Published private(set) var issues: [String] = []
    @Published private(set) var busy = false
    @Published private(set) var transfer: BrowserTransfer?
    @Published private(set) var transferAppearsStalled = false
    @Published private(set) var replacingFile = false
    @Published private(set) var interruptedTransfer: InterruptedTransferNotice?
    @Published private(set) var canRetryTransfer = false
    @Published private(set) var queuedTransfers: [BrowserQueuedTransfer] = []
    @Published private(set) var queuePaused = false
    @Published private var shelves: [UUID?: [FileReference]] = [:]
    var shelf: [FileReference] { shelf(for: nil) }
    @Published private(set) var cutURLs: Set<URL> = []
    @Published private(set) var trashItems: [BrowserTrashItem] = []
    @Published private(set) var untrashed: [FileReference] = []
    @Published private(set) var undoName: String?
    @Published private(set) var redoName: String?
    @Published private(set) var mutationRevision = UUID()
    // Deliver each completion to its pane, including back-to-back queued transfers.
    let mutations = PassthroughSubject<BrowserTransferArrival?, Never>()
    @Published private(set) var replacementReview: BrowserReplacementReview?
    @Published private(set) var replacementFeedback: BrowserReplacementFeedback?
    @Published private var emptyPasteboardGeneration: Int?
    private var coordinatingReview = false
    let replacementRestored = PassthroughSubject<[FileReference], Never>()

    var pasteAvailable: Bool { emptyPasteboardGeneration != pasteboard.changeCount }

    /// What the last Undo or Redo moved on disk, from where to where, in the order it moved
    /// them, so a view that keeps state by path (the sidebar's open folders) can follow, as
    /// the forward rename already does. Empty after any other change.
    private(set) var mutationMoves: [BrowserMovedPath] = []

    var canRestartAfterUpdate: Bool {
        !busy && transfer?.running != true && transferTask == nil && preparingQueue.isEmpty
            && queuedTransfers.isEmpty && replacementReview == nil && !replacingFile && currentDrag == nil && cutURLs.isEmpty
            && !canRetryTransfer && shelves.isEmpty
            && (undoRedoPersisted || (undoHistory.isEmpty && redoHistory.isEmpty))
    }

    var didMutate: (() -> Void)?
    var operationIssues: [String] { issuesAreFromTransfer ? [] : issues }

    private let pasteboard: NSPasteboard
    private let recoveryURL: URL?
    let peerRecoveryURL: URL?
    private var clipboard: ClipboardSelection?
    private var localDrag: BrowserDragSelection?
    private var transferTask: Task<Void, Never>?
    private var transferWatch: Task<Void, Never>?
    private var preparingQueue: [UUID: Task<Void, Never>] = [:]
    private var issuesAreFromTransfer = false
    private var retryRequest: BrowserTransferRequest?
    private var settledTransferID: UUID?
    private var unreadableRecoveryStore = false
    private var undoRedoPersisted = false
    private var undoHistory: [HistoryGroup] = []
    private var redoHistory: [HistoryGroup] = []

    private struct ClipboardSelection {
        let sources: [FileReference]
        let cut: Bool
        let generation: Int
        var entries: [URL: FileEntry] = [:]
    }

    init(pasteboard: NSPasteboard? = nil, recoveryURL: URL? = nil, peerRecoveryURL: URL? = nil) {
        self.pasteboard = pasteboard ?? .general
        self.recoveryURL = recoveryURL
        self.peerRecoveryURL = peerRecoveryURL
        if let recoveryURL {
            do {
                if let saved = try RecoveryState.load(from: recoveryURL) {
                    trashItems = saved.trash
                    undoHistory = saved.undo
                    redoHistory = saved.redo
                    undoRedoPersisted = true
                    interruptedTransfer = saved.interruptedTransfer
                    settledTransferID = saved.settledTransferID
                    updateHistoryNames()
                }
            } catch {
                unreadableRecoveryStore = true
                status = "Could not read saved recovery history."
            }
            if TransferJournal.exists(at: recoveryURL) { readInterruptedTransfer(at: recoveryURL) }
        }
    }

    static var recoveryLocation: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: false)
            .appendingPathComponent(RichFilesSupportDirectory.name, isDirectory: true)
            .appendingPathComponent("Recovery.json")
    }

    nonisolated static func readPeerTrash(from store: URL?) -> [BrowserTrashItem] {
        guard let store else { return [] }
        return (try? RecoveryState.load(from: store))?.trash ?? []
    }

    func refreshClipboard() {
        if let clipboard, clipboard.generation != pasteboard.changeCount {
            self.clipboard = nil
            cutURLs.removeAll()
        }
    }

    func acknowledgeInterruptedTransfer() {
        guard !busy, let notice = interruptedTransfer else { return }
        interruptedTransfer = nil
        if !persistRecovery() { interruptedTransfer = notice }
    }

    private func readInterruptedTransfer(at url: URL) {
        busy = true
        status = "Checking transfer recovery…"
        let started = ProcessInfo.processInfo.systemUptime
        let read = Task.detached(priority: .utility) { Result { try TransferJournal.interrupted(at: url) } }
        Task { [weak self] in
            let result = await read.value
            self?.finishInterruptedTransfer(result, started: started)
        }
    }

    private func finishInterruptedTransfer(_ result: Result<InterruptedTransfer?, Error>, started: TimeInterval) {
        busy = false
        status = ""
        switch result {
        case .failure:
            Self.recoveryLog.warning("interrupted transfer record unreadable")
            RichFilesDiagnostics.record(.recovery, id: UUID(), outcome: .unavailable,
                                        started: started, total: 0, confirmed: 0)
            status = "Could not read the interrupted transfer record."
        case .success(nil):
            break
        case .success(.some(let interrupted)):
            if settledTransferID == interrupted.notice.id {
                clearSettledTransfer { try interrupted.discard() }
                return
            }
            interruptedTransfer = interrupted.notice
            settledTransferID = interrupted.notice.id
            let history = moveHistory(for: interrupted.moves)
            applyTrashChanges(history.trash)
            redoHistory.removeAll()
            if !history.undo.isEmpty {
                undoHistory.append(HistoryGroup(title: "Move Before Interruption", steps: history.undo))
            }
            updateHistoryNames()
            status = "An interrupted transfer needs review."
            Self.recoveryLog.info("interrupted transfer found id=\(interrupted.notice.id.uuidString, privacy: .public) processed=\(interrupted.notice.processed) confirmed=\(interrupted.notice.succeeded) undoable=\(history.undo.count) incomplete_tail=\(interrupted.notice.incompleteTail)")
            RichFilesDiagnostics.record(.recovery, id: interrupted.notice.id, outcome: .interrupted,
                                        started: started, total: interrupted.notice.total,
                                        confirmed: interrupted.notice.succeeded)
            if persistRecovery() { clearSettledTransfer { try interrupted.discard() } }
        }
    }

    private func clearSettledTransfer(_ discard: () throws -> Void) {
        do { try discard() }
        catch {
            let message = "Recovery history was saved. The transfer record could not be removed."
            issues.append(message)
            status += status.isEmpty ? message : " " + message
        }
    }

    func isCut(_ url: URL) -> Bool {
        cutURLs.contains { $0.path == url.path }
    }

    /// Write standard file URLs. The cut intent stays local to this app and is
    /// valid only for this pasteboard generation and these selected identities.
    func copy(_ sources: [FileReference], cut: Bool = false) {
        let sources = unique(sources)
        guard !sources.isEmpty else { return }
        let board = pasteboard
        board.clearContents()
        clipboard = nil
        cutURLs.removeAll()
        guard board.writeObjects(sources.map { $0.url as NSURL }) else {
            status = "The clipboard could not accept those files."
            return
        }
        setClipboard(sources, cut: cut, generation: board.changeCount)
        status = cut ? "Cut \(itemCount(sources.count))." : "Copied \(itemCount(sources.count)) to the clipboard."
    }

    var canScheduleTransfer: Bool {
        !replacingFile && replacementReview == nil && !coordinatingReview && (!busy || transfer?.running == true)
    }

    func paste(into folder: URL, conflict: BrowserConflictPolicy? = nil,
               destination: BrowserTransferDestination? = nil, revealIn: UUID? = nil) {
        guard canScheduleTransfer else { return }
        refreshClipboard()
        if let clipboard {
            submitTransfer(BrowserTransferRequest(
                sources: clipboard.sources.map(BrowserTransferSource.captured),
                folder: folder, move: clipboard.cut, conflict: conflict ?? .skip,
                clipboardGeneration: clipboard.cut ? clipboard.generation : nil,
                destination: destination, revealIn: revealIn,
                confirmReplacement: conflict == nil && revealIn != nil, fromClipboard: true,
                clipboardEntries: clipboard.entries
            ))
            return
        }
        let board = pasteboard
        let objects = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        var seen: Set<String> = []
        let urls: [URL] = (objects ?? []).compactMap { object in
            guard let object = object as? NSURL else { return nil }
            let url = object as URL
            return url.isFileURL && seen.insert(url.path).inserted ? url : nil
        }
        guard !urls.isEmpty else {
            status = "The clipboard contains no files."
            return
        }
        submitTransfer(BrowserTransferRequest(
            sources: urls.map(BrowserTransferSource.clipboard), folder: folder,
            move: false, conflict: conflict ?? .skip, clipboardGeneration: nil, destination: destination, revealIn: revealIn,
            confirmReplacement: conflict == nil && revealIn != nil
        ))
    }

    func transfer(
        _ sources: [FileReference], into folder: URL, move: Bool,
        conflict: BrowserConflictPolicy = .skip, destination: BrowserTransferDestination? = nil, revealIn: UUID? = nil,
        reviewIn: UUID? = nil
    ) {
        submitTransfer(BrowserTransferRequest(
            sources: unique(sources).map(BrowserTransferSource.captured),
            folder: folder, move: move, conflict: conflict,
            clipboardGeneration: nil, destination: destination, revealIn: revealIn, reviewIn: reviewIn,
            confirmReplacement: conflict == .skip && reviewIn != nil
        ))
    }

    var currentDrag: BrowserDragSelection? {
        guard let localDrag, !localDrag.expired else { return nil }
        return localDrag
    }

    func beginDrag(primary: FileReference, sources: [FileReference]) -> UUID {
        let selection = BrowserDragSelection(primary: primary, sources: unique(sources))
        localDrag = selection
        return selection.token
    }

    func takeDrag(_ token: UUID, matching url: URL) -> BrowserDragSelection? {
        guard let drag = currentDrag, drag.token == token, drag.primary.url.path == url.path else { return nil }
        localDrag = nil
        return drag
    }

    func shelf(for window: UUID?) -> [FileReference] { shelves[window] ?? [] }

    func addToShelf(_ sources: [FileReference], in window: UUID? = nil) {
        let items = unique(sources + shelf(for: window))
        setShelf(items, in: window)
        status = "\(itemCount(items.count)) on the file shelf."
    }

    func removeFromShelf(_ source: FileReference, in window: UUID? = nil) {
        setShelf(shelf(for: window).filter { $0 != source }, in: window)
    }

    func clearShelf(in window: UUID? = nil) {
        shelves.removeValue(forKey: window)
    }

    private func setShelf(_ items: [FileReference], in window: UUID?) {
        if items.isEmpty { clearShelf(in: window) }
        else { shelves[window] = items }
    }

    private func removeMovedShelfItems(_ moved: [FileReference]) {
        guard !moved.isEmpty, !shelves.isEmpty else { return }
        let originals = Dictionary(moved.map { ($0.url.path, $0) }, uniquingKeysWith: { first, _ in first })
        for window in Array(shelves.keys) {
            setShelf(shelf(for: window).filter { originals[$0.url.path] != $0 }, in: window)
        }
    }

    func transferShelf(to destination: BrowserTransferDestination, move: Bool, in window: UUID? = nil) {
        submitTransfer(BrowserTransferRequest(
            sources: shelf(for: window).map(BrowserTransferSource.captured), folder: destination.url,
            move: move, conflict: .skip, clipboardGeneration: nil, destination: destination
        ))
    }

    func cancelTransfer() {
        guard transfer?.running == true || replacingFile else { return }
        status = "Cancelling transfer…"
        transferTask?.cancel()
    }

    func removeQueuedTransfer(_ id: UUID) {
        preparingQueue.removeValue(forKey: id)?.cancel()
        queuedTransfers.removeAll { $0.id == id }
        if queuedTransfers.isEmpty { queuePaused = false }
        startNextQueuedTransfer()
    }

    func continueQueue() {
        queuePaused = false
        startNextQueuedTransfer()
    }

    private func submitTransfer(_ request: BrowserTransferRequest) {
        guard canScheduleTransfer, !request.sources.isEmpty else { return }
        if !busy && queuedTransfers.isEmpty {
            startTransfer(request)
            return
        }
        let item = BrowserQueuedTransfer(folder: request.folder, move: request.move, total: request.sources.count)
        queuedTransfers.append(item)
        status = "Transfer queued."
        preparingQueue[item.id] = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { Result { try request.pinned() } }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self,
                  let index = self.queuedTransfers.firstIndex(where: { $0.id == item.id }) else { return }
            self.preparingQueue.removeValue(forKey: item.id)
            switch result {
            case .success(let ready): self.queuedTransfers[index].state = .ready(ready)
            case .failure(let error): self.queuedTransfers[index].state = .unavailable(error.localizedDescription)
            }
            self.startNextQueuedTransfer()
        }
    }

    private func startNextQueuedTransfer() {
        guard !busy, replacementReview == nil, !queuePaused, let next = queuedTransfers.first else { return }
        switch next.state {
        case .preparing: return
        case .unavailable:
            queuePaused = true
            status = "A queued transfer needs attention."
        case .ready(let request):
            queuedTransfers.removeFirst()
            startTransfer(request)
        }
    }

    func retryTransfer(conflict: BrowserConflictPolicy? = nil) {
        guard let request = retryRequest, !busy else { return }
        startTransfer(BrowserTransferRequest(
            sources: request.sources, folder: request.folder, move: request.move,
            conflict: conflict ?? request.conflict,
            clipboardGeneration: request.clipboardGeneration, destination: request.destination, revealIn: request.revealIn
        ))
    }

    func dismissTransfer() {
        guard transfer?.running != true, !replacingFile else { return }
        transfer = nil
        retryRequest = nil
        canRetryTransfer = false
    }

    func replaceConflict(_ issue: BrowserTransferIssue) {
        guard let current = transfer, !current.running, current.issues.contains(where: { $0.id == issue.id }),
              let reviewed = issue.conflict?.reviewed, let destination = retryRequest?.destination else { return }
        let recordsCutReplacement = retryRequest?.clipboardGeneration != nil && current.move
        let started = ProcessInfo.processInfo.systemUptime
        let knownTrash = trashItems
        let source = reviewed.incoming.reference
        let task = runMutation(title: "Replace", onSuccess: { [weak self] mutation in
            if mutation.completed {
                self?.resolveConflict(issue, transferID: current.id, source: source.url,
                                      moved: current.move ? source : nil)
            } else if mutation.changed {
                self?.resolveConflict(issue, transferID: current.id, source: source.url,
                                      partialFailure: mutation.issues.first ?? mutation.message)
            }
        }, onFinish: { [weak self] in
            guard let self else { return }
            self.replacingFile = false
            self.transferTask = nil
            if recordsCutReplacement {
                let replaced = self.transfer.map { $0.id == current.id && $0.succeeded > current.succeeded } == true
                RichFilesDiagnostics.record(.move, id: current.id, outcome: replaced ? .complete : .issues,
                                            started: started, total: 1, confirmed: replaced ? 1 : 0)
            }
        }) {
            try Task.checkCancellation()
            try destination.verify()
            if current.move, source.identity.device != reviewed.existing.reference.identity.device {
                do {
                    let result = try FileOperations.replaceMoveAcrossVolumes(
                        reviewed.incoming, replacing: reviewed.existing, isCancelled: { Task.isCancelled }
                    )
                    let receipt = result.receipt
                    let original = BrowserTrashItem(receipt: receipt.sourceBackup)
                    let previous = BrowserTrashItem(receipt: receipt.previousTarget)
                    let warnings = result.remainingStagingFolder.map { ["Temporary cleanup failed at \($0.path)."] } ?? []
                    return MutationResult(
                        message: "Moved \(receipt.installed.reference.url.lastPathComponent). Both originals are recoverable in Trash.",
                        issues: warnings, changed: true,
                        undo: [.undoCrossVolumeReplacement(receipt, original, previous)],
                        trashChanges: [.add(original), .add(previous)]
                    )
                } catch let partial as CrossVolumeReplacementNeedsReview {
                    return MutationResult(message: "Replacement needs review.", issues: [partial.localizedDescription],
                                          changed: true, trashChanges: changes(for: partial, known: knownTrash),
                                          completed: false)
                } catch is CancellationError {
                    return MutationResult(message: "Replacement cancelled.", completed: false)
                }
            }
            let receipt = current.move
                ? try FileOperations.replaceMove(reviewed.incoming, replacing: reviewed.existing)
                : try FileOperations.replaceCopy(reviewed.incoming, replacing: reviewed.existing,
                                                 isCancelled: { Task.isCancelled })
            let previous = BrowserTrashItem(receipt: receipt.previous)
            let undo: HistoryStep = current.move
                ? .undoMoveReplacement(reviewed.incoming.reference, receipt.installed, previous)
                : .replacement(receipt.installed, previous)
            let warnings = receipt.remainingStagingFolder.map {
                ["Temporary cleanup failed at \($0.path)."]
            } ?? []
            return MutationResult(message: "Replaced \(receipt.installed.reference.url.lastPathComponent). The previous file is in Trash.",
                                  issues: warnings, changed: true,
                                  undo: [undo], trashChanges: [.add(previous)])
        }
        if let task {
            replacingFile = true
            transferTask = task
        }
    }

    private func resolveConflict(_ issue: BrowserTransferIssue, transferID: UUID, source: URL,
                                 moved: FileReference? = nil, partialFailure: String? = nil) {
        guard var current = transfer, current.id == transferID,
              let index = current.issues.firstIndex(where: { $0.id == issue.id }) else { return }
        if let partialFailure {
            current.issues[index] = BrowserTransferIssue(name: issue.name, message: partialFailure, kind: .failed)
        } else {
            current.issues.remove(at: index)
            current.succeeded += 1
        }
        transfer = current
        if let moved { removeMovedShelfItems([moved]) }
        if let request = retryRequest {
            let generation: Int?
            if let moved { generation = consumeCut(request.clipboardGeneration, originals: [moved]) }
            else { generation = request.clipboardGeneration }
            let remaining = request.sources.filter { $0.url.path != source.path }
            retryRequest = remaining.isEmpty ? nil : BrowserTransferRequest(
                sources: remaining, folder: request.folder, move: request.move, conflict: request.conflict,
                clipboardGeneration: generation, destination: request.destination, revealIn: request.revealIn
            )
            canRetryTransfer = retryRequest != nil
        }
    }

    private func setClipboard(_ sources: [FileReference], cut: Bool, generation: Int) {
        clipboard = ClipboardSelection(sources: sources, cut: cut, generation: generation,
            entries: Dictionary(uniqueKeysWithValues: sources.compactMap { source in
                (try? FileEntry(url: source.url)).map { (source.url, $0) }
            }))
        cutURLs = cut ? Set(sources.map(\.url)) : []
    }

    private func startTransfer(_ request: BrowserTransferRequest) {
        guard !busy, !request.sources.isEmpty || !request.combinedFolders.isEmpty else { return }
        if request.confirmReplacement {
            prepareReplacement(request)
            return
        }
        busy = true
        retryRequest = nil
        canRetryTransfer = false
        issuesAreFromTransfer = true
        issues = []
        let progress = BrowserTransfer(
            id: request.reviewID ?? UUID(), destination: request.folder, move: request.move, total: request.sources.count
        )
        transfer = progress
        watchForStall(in: progress.id)
        status = progress.title + "…"
        let recoveryURL = recoveryURL
        transferTask = Task.detached(priority: .userInitiated) {
            let result = await BrowserTransferJob.perform(request, progress: progress, recoveryURL: recoveryURL) { progress in
                await self.setTransfer(progress)
            }
            await self.finishTransfer(result, request: request)
        }
    }

    private func prepareReplacement(_ request: BrowserTransferRequest) {
        busy = true
        coordinatingReview = true
        let started = ProcessInfo.processInfo.systemUptime
        let id = UUID()
        Task {
            let prepared = await Task.detached(priority: .userInitiated) {
                Result {
                    let destination = try request.destination ?? BrowserTransferDestination(folder: request.folder)
                    try destination.verify()
                    return BrowserReplacementReview(id: id, request: request, destination: destination)
                }
            }.value
            coordinatingReview = false
            busy = false
            switch prepared {
            case .success(let review):
                let clashes = review.items.count { $0.incoming != nil && $0.existing != nil }
                RichFilesDiagnostics.record(.replacementPreflight, id: id, outcome: .complete, started: started,
                                            total: request.sources.count, confirmed: clashes)
                if clashes > 0 {
                    replacementReview = review
                } else {
                    completeReplacement(review, items: review.items, decisions: [:], fromPreflight: true)
                }
            case .failure:
                RichFilesDiagnostics.record(.replacementPreflight, id: id, outcome: .unavailable, started: started,
                                            total: request.sources.count, confirmed: 0)
                postReplacementFeedback("The destination folder is unavailable.", undo: false, visit: request.reviewVisit)
                startNextQueuedTransfer()
            }
        }
    }

    func cancelReplacement(_ review: BrowserReplacementReview) {
        guard replacementReview?.id == review.id else { return }
        replacementReview = nil
        RichFilesDiagnostics.record(.replacementReview, id: review.id, outcome: .cancelled,
                                    started: review.started, total: review.items.count, confirmed: 0)
        startNextQueuedTransfer()
    }

    func failReplacement(_ review: BrowserReplacementReview, message: String) {
        postReplacementFeedback(message, undo: false, visit: review.request.reviewVisit)
        cancelReplacement(review)
    }

    func completeReplacement(_ review: BrowserReplacementReview, items: [BrowserReplacementItem],
                             decisions: [URL: BrowserReplacementChoice], combined: [FileReference] = [],
                             fromPreflight: Bool = false) {
        guard !busy, fromPreflight ? replacementReview == nil : replacementReview?.id == review.id else { return }
        let request = review.request
        let reviewedByUser = replacementReview != nil
        replacementReview = nil
        if reviewedByUser {
            RichFilesDiagnostics.record(.replacementReview, id: review.id, outcome: .complete,
                                        started: review.started, total: items.count,
                                        confirmed: items.count { $0.incoming != nil && decisions[$0.id] != .skip })
        }
        let missing = items.filter { $0.incoming == nil }
        var generation = request.clipboardGeneration
        if !missing.isEmpty && request.move {
            let gone = missing.compactMap { try? $0.input.reference() }
            if !gone.isEmpty { generation = consumeCut(generation, originals: gone) }
        }
        let selected = items.filter { $0.incoming != nil && decisions[$0.id] != .skip }
        if selected.isEmpty && (combined.isEmpty || !request.move) {
            if let first = missing.first {
                let name = first.input.url.lastPathComponent
                let folder = first.input.url.deletingLastPathComponent().lastPathComponent
                let action = request.move ? "cut" : "copied"
                if request.fromClipboard, missing.count == request.sources.count {
                    let board = pasteboard
                    if clipboard?.generation == board.changeCount {
                        board.clearContents()
                        clipboard = nil
                        cutURLs = []
                        emptyPasteboardGeneration = board.changeCount
                    } else if request.move && (board.pasteboardItems ?? []).isEmpty {
                        emptyPasteboardGeneration = board.changeCount
                    }
                }
                postReplacementFeedback("Nothing to paste. “\(name)” is no longer in “\(folder)”. It was moved or deleted after you \(action) it.",
                                        undo: false, visit: request.reviewVisit)
            }
            if let folder = combined.first?.url.lastPathComponent, missing.isEmpty {
                postReplacementFeedback("Combined the two “\(folder)” folders.", undo: false, visit: request.reviewVisit)
            }
            startNextQueuedTransfer()
            return
        }
        let sources = selected.map { item -> BrowserTransferSource in
            if request.fromClipboard, let reference = try? item.input.currentReference(followsEdits: true) {
                return .captured(reference)
            }
            if let entry = item.incoming, let reference = try? entry.operationReference() { return .captured(reference) }
            return item.input
        }
        let reviewed = Dictionary(uniqueKeysWithValues: selected.compactMap { item in
            item.replacement.map { (item.id, $0) }
        })
        var reviewedRequest = BrowserTransferRequest(
            sources: sources, folder: request.folder, move: request.move, conflict: .skip,
            clipboardGeneration: generation, destination: request.destination, revealIn: request.revealIn, reviewIn: request.reviewIn)
        reviewedRequest.decisions = decisions
        reviewedRequest.fromClipboard = request.fromClipboard
        reviewedRequest.reviewedTargets = reviewed
        reviewedRequest.itemDestinations = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0.destination) })
        reviewedRequest.missingNames = missing.map { $0.input.url.lastPathComponent }
        reviewedRequest.combinedFolders = combined
        reviewedRequest.reviewID = review.id
        let duplicate = !request.move && selected.allSatisfy {
            BrowserTransferJob.isSameFolder($0.input.url, request.folder)
        }
        if !duplicate { reviewedRequest.reviewName = review.folderName }
        startTransfer(reviewedRequest)
    }

    private func postReplacementFeedback(_ message: String, undo: Bool, visit: UUID?, historyID: UUID? = nil) {
        status = message
        replacementFeedback = BrowserReplacementFeedback(message: message, undo: undo, visit: visit, historyID: historyID)
    }

    func dismissReplacementFeedback(_ id: UUID) {
        if replacementFeedback?.id == id { replacementFeedback = nil }
    }

    private func setTransfer(_ progress: BrowserTransfer) {
        guard let previous = transfer, previous.running, previous.id == progress.id,
              previous.revision < progress.revision else { return }
        transfer = progress
        if progress.lastAdvance > previous.lastAdvance {
            if transferAppearsStalled { transferAppearsStalled = false }
            watchForStall(in: progress.id)
        }
    }

    private func watchForStall(in id: UUID) {
        guard transferWatch == nil else { return }
        transferWatch = Task { [weak self] in
            while let snapshot = self?.transfer, snapshot.id == id,
                  let remaining = snapshot.secondsUntilStall(at: ProcessInfo.processInfo.systemUptime) {
                if remaining == 0 {
                    self?.transferWatch = nil
                    self?.transferAppearsStalled = true
                    RichFilesDiagnostics.record(.transferStall, id: id, outcome: .issues, started: snapshot.lastAdvance,
                                                total: snapshot.total, confirmed: snapshot.succeeded)
                    return
                }
                do { try await Task.sleep(for: .seconds(remaining)) }
                catch { return }
            }
            self?.transferWatch = nil
        }
    }

    private func finishTransfer(_ result: BrowserTransferResult, request: BrowserTransferRequest) {
        transferWatch?.cancel()
        transferWatch = nil
        if transferAppearsStalled { transferAppearsStalled = false }
        transferTask = nil
        transfer = result.progress
        busy = false
        let changed = result.moves.filter { $0.original.url.absoluteString != $0.moved.url.absoluteString }
        removeMovedShelfItems(changed.map(\.original))
        var replacedOriginals: [FileReference] = []
        var replacementSteps: [HistoryStep] = []
        var replacementTrash: [TrashChange] = []
        var installed: [FileReference] = []
        for replacement in result.replacements {
            switch replacement {
            case .local(let receipt, let source):
                let previous = BrowserTrashItem(receipt: receipt.previous)
                replacementTrash.append(.add(previous))
                if let source {
                    replacedOriginals.append(source)
                    replacementSteps.append(.undoMoveReplacement(source, receipt.installed, previous))
                } else {
                    replacementSteps.append(.replacement(receipt.installed, previous))
                }
                installed.append(receipt.installed.reference)
            case .crossVolume(let receipt):
                let source = BrowserTrashItem(receipt: receipt.sourceBackup)
                let previous = BrowserTrashItem(receipt: receipt.previousTarget)
                replacementTrash += [.add(source), .add(previous)]
                replacementSteps.append(.undoCrossVolumeReplacement(receipt, source, previous))
                replacedOriginals.append(receipt.sourceBackup.original)
                installed.append(receipt.installed.reference)
            }
        }
        let emptied = result.emptiedFolders.map { BrowserTrashItem(receipt: $0) }
        let completedOriginals = replacedOriginals + result.emptiedFolders.map(\.original)
        removeMovedShelfItems(completedOriginals)
        let generation = consumeCut(request.clipboardGeneration, originals: result.moves.map(\.original) + completedOriginals)
        replacementTrash += emptied.map(TrashChange.add)
        for partial in result.partialReplacements {
            replacementTrash += changes(for: partial, known: trashItems)
        }
        if !result.retry.isEmpty, let destination = result.destination {
            retryRequest = BrowserTransferRequest(
                sources: result.retry, folder: request.folder, move: request.move, conflict: request.conflict,
                clipboardGeneration: generation, destination: destination, revealIn: request.revealIn
            )
            canRetryTransfer = true
        }
        let errors = result.progress.issues.map { "\($0.name): \($0.message)" }
        let succeeded = request.move ? changed.count + installed.count + emptied.count : result.progress.succeeded
        let unchanged = result.moves.count - changed.count
        let noMove = unchanged > 0 ? " \(itemCount(unchanged)) already in the destination." : ""
        let operation = request.move ? "Moved" : "Copied"
        let lead = result.progress.cancelled ? "Transfer cancelled. " : ""
        let history = moveHistory(for: changed)
        let backupNote = history.trash.isEmpty ? "" : " The cross-volume originals are in Trash for undo."
        if result.journal != nil { settledTransferID = result.progress.id }
        let duplicates = request.move ? [] : result.duplicates
        var message = lead + "\(operation) \(succeeded) of \(request.sources.count) items." + noMove + backupNote
        if duplicates.count == 1, succeeded == 1, request.sources.count == 1, lead.isEmpty {
            message = "Copied as “\(duplicates[0].url.lastPathComponent)”."
        }
        let items = (request.move ? changed.map(\.moved) : result.copies) + installed
        let combinedName = request.combinedFolders.first?.url.lastPathComponent
        let historyTitle: String
        if combinedName != nil { historyTitle = "Combine Folders" }
        else if !installed.isEmpty { historyTitle = "Replace" }
        else if request.decisions.values.contains(.keepBoth) { historyTitle = "Keep Both" }
        else if !duplicates.isEmpty { historyTitle = "Duplicate" }
        else { historyTitle = request.move ? "Move" : "Copy" }
        if let folder = request.reviewName {
            if result.progress.cancelled || !result.progress.issues.isEmpty {
                let reason = result.progress.cancelled ? "The transfer was cancelled." : "Some items couldn’t be transferred."
                message = succeeded == 0 ? "Nothing was \(operation.lowercased()) into “\(folder)”. " + reason :
                    "\(operation) \(itemCount(succeeded)) into “\(folder)”. " + reason
            } else if let combinedName {
                let detail = installed.isEmpty ? "" : " Replaced \(itemCount(installed.count)) inside it."
                message = "Combined the two “\(combinedName)” folders." + detail
            } else if installed.count == 1 && succeeded == 1, let item = installed.first {
                message = "Replaced “\(item.url.lastPathComponent)” in “\(folder)”."
            } else if !installed.isEmpty {
                let other = succeeded - installed.count
                message = "Replaced \(other == 0 ? "all " : "")\(installed.count) files in “\(folder)”" +
                    (other > 0 ? " and \(operation.lowercased()) \(itemCount(other))." : ".")
            } else if succeeded == 1, let item = items.first {
                let name = item.url.lastPathComponent
                message = historyTitle == "Keep Both"
                    ? "\(operation) into “\(folder)” as “\(name)”. Both versions are there now."
                    : "\(operation) “\(name)” into “\(folder)”."
            } else {
                message = "\(operation) \(itemCount(succeeded)) into “\(folder)”."
            }
            if !request.missingNames.isEmpty {
                message += " Left out: " + request.missingNames.map { "“" + $0 + "”" }.joined(separator: ", ") + "."
            }
        }
        let arrival = request.revealIn.flatMap { visit in
            items.isEmpty ? nil : BrowserTransferArrival(visit: visit, id: result.progress.id,
                started: ProcessInfo.processInfo.systemUptime, items: items)
        }
        let saved = finishMutation(MutationResult(
            message: message,
            issues: errors,
            changed: succeeded > 0 || !result.partialReplacements.isEmpty,
            undo: emptied.reversed().filter(\.canRestore).map(HistoryStep.restoreCombinedFolder) +
                Array(replacementSteps.reversed()) + history.undo +
                (request.reviewName != nil ? result.copies.reversed().map(HistoryStep.trash) :
                    duplicates.reversed().map(HistoryStep.trash)),
            trashChanges: history.trash + replacementTrash
        ), title: historyTitle, arrival: arrival, historyID: result.progress.id)
        if request.reviewName != nil {
            let group = undoHistory.last?.id == result.progress.id ? result.progress.id : nil
            postReplacementFeedback(message, undo: group != nil, visit: request.reviewVisit, historyID: group)
        }
        if saved, let journal = result.journal { clearSettledTransfer { try journal.discard() } }
        queuePaused = !queuedTransfers.isEmpty && (result.progress.cancelled || !result.progress.issues.isEmpty)
        startNextQueuedTransfer()
    }

    private func consumeCut(_ generation: Int?, originals: [FileReference]) -> Int? {
        refreshClipboard()
        guard let generation, let clipboard,
              clipboard.cut, clipboard.generation == generation else { return nil }
        guard !originals.isEmpty else { return generation }
        let moved = Set(originals.map { $0.url.path })
        let remaining = clipboard.sources.filter { !moved.contains($0.url.path) }
        let board = pasteboard
        guard board.changeCount == generation else {
            refreshClipboard()
            return nil
        }
        board.clearContents()
        self.clipboard = nil
        cutURLs.removeAll()
        guard !remaining.isEmpty, board.writeObjects(remaining.map { $0.url as NSURL }) else { return nil }
        setClipboard(remaining, cut: true, generation: board.changeCount)
        return board.changeCount
    }

    func create(in folder: URL, named name: String, directory: Bool, expectedFolder: FileIdentity?,
                useAvailableName: Bool = false, onCreated: ((FileReference) -> Void)? = nil) {
        runMutation(title: directory ? "New Folder" : "New File", onSuccess: { mutation in
            if let item = mutation.createdItem { onCreated?(item) }
        }) {
            let newItem = try FileOperations.createItem(in: folder, named: name, directory: directory,
                                                        expectedFolder: expectedFolder, useAvailableName: useAvailableName)
            return MutationResult(
                message: "Created \(newItem.url.lastPathComponent).", changed: true,
                createdItem: newItem
            )
        }
    }

    func create(from request: NameRequest, named name: String, onCreated: @escaping (FileReference) -> Void) {
        // Number the suggested folder name only after confirmation, leaving explicit names exact.
        let useAvailableName = request.directory && name == request.name
        create(in: request.folder, named: name, directory: request.directory,
               expectedFolder: request.expectedFolder, useAvailableName: useAvailableName, onCreated: onCreated)
    }

    func create(from template: NameRequest.Template, named name: String) {
        runMutation(title: "New File from Template") {
            let copy = try FileOperations.copyTemplate(
                template.file, into: template.destination.url, expectedFolder: template.destination.identity,
                named: name, isCancelled: { Task.isCancelled }
            )
            let warnings = copy.remainingStagingFolder.map { ["Temporary cleanup failed at \($0.path)."] } ?? []
            return MutationResult(message: "Created \(copy.copied.url.lastPathComponent).", issues: warnings, changed: true)
        }
    }

    func createImageCopy(_ action: ImageQuickAction, of source: FileReference, in folder: URL) {
        runMutation(title: "Save Image Copy") {
            let copy = try action.apply(to: source, in: folder)
            let warnings = copy.remainingStagingFolder.map { ["Temporary cleanup failed at \($0.path)."] } ?? []
            return MutationResult(message: "Saved \(copy.copied.url.lastPathComponent).", issues: warnings, changed: true)
        }
    }

    func rename(_ source: FileReference, to name: String, onRenamed: ((FileReference) -> Void)? = nil) {
        runMutation(title: "Rename", onSuccess: { mutation in
            if let item = mutation.createdItem { onRenamed?(item) }
        }) {
            let receipt = try FileOperations.rename(source, to: name)
            guard receipt.original.url.absoluteString != receipt.moved.url.absoluteString else {
                return MutationResult(message: "The name is unchanged.")
            }
            return MutationResult(
                message: "Renamed to \(receipt.moved.url.lastPathComponent).", changed: true,
                undo: [.undoMove(receipt, canRedoRename: true)], createdItem: receipt.moved
            )
        }
    }

    func trash(_ sources: [FileReference]) {
        trash(sources, reviewed: [:], keepers: [:])
    }

    @discardableResult
    func trashReviewed(_ files: [ReviewedFile], keeping keepers: [URL: ReviewedFile],
                       finished: @escaping ([BrowserTrashItem], [FileReference]) -> Void) -> Task<Void, Never>? {
        let reviewed = Dictionary(files.map { ($0.reference.url, $0) }, uniquingKeysWith: { first, _ in first })
        return trash(files.map(\.reference), reviewed: reviewed, keepers: keepers, finished: finished)
    }

    @discardableResult
    private func trash(_ sources: [FileReference], reviewed: [URL: ReviewedFile], keepers: [URL: ReviewedFile],
                       finished: (([BrowserTrashItem], [FileReference]) -> Void)? = nil) -> Task<Void, Never>? {
        let sources = unique(sources)
        guard !sources.isEmpty else { return nil }
        let retained = Set(keepers.values.map(\.reference.identity))
        return runMutation(title: "Move to Trash", onResult: { mutation in
            let moved = mutation.trashChanges.compactMap { change -> BrowserTrashItem? in
                if case .add(let item) = change { return item }
                return nil
            }
            finished?(moved, mutation.untrashed ?? [])
        }) {
            var items: [BrowserTrashItem] = []
            var issues: [String] = []
            var failures: [FileReference] = []
            for source in sources {
                do {
                    guard !retained.contains(source.identity) else { throw CleanupReviewError.keepOneCopy }
                    let receipt: TrashReceipt
                    if let file = reviewed[source.url] {
                        receipt = try FileOperations.trashCleanup(file, keeping: keepers[source.url])
                    } else {
                        receipt = try FileOperations.trash(source)
                    }
                    let item = BrowserTrashItem(receipt: receipt)
                    items.append(item)
                    if !item.canRestore {
                        issues.append("\(source.url.lastPathComponent): Use Finder to restore this item from Trash.")
                    }
                } catch {
                    failures.append(source)
                    issues.append("\(source.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            return MutationResult(
                message: "Moved \(items.count) of \(sources.count) items to Trash.",
                issues: issues, changed: !items.isEmpty,
                undo: items.reversed().filter(\.canRestore).map(HistoryStep.restore),
                trashChanges: items.map(TrashChange.add), untrashed: failures
            )
        }
    }

    func restore(_ entry: TrashListEntry, into alternateFolder: URL? = nil) {
        guard let item = entry.known, item.canRestore, entry.reference == item.reference else { return }
        runMutation(title: "Restore") {
            let restored = try FileOperations.restore(item.receipt, into: alternateFolder)
            return MutationResult(
                message: "Restored \(restored.url.lastPathComponent).", changed: true,
                undo: [.trash(restored)], trashChanges: [.remove(item.id)]
            )
        }
    }

    @discardableResult
    func restoreSelected(_ entries: [TrashListEntry], finished: (([UUID]) -> Void)? = nil) -> Task<Void, Never>? {
        guard !entries.isEmpty else { return nil }
        return runMutation(title: "Restore Selected", onResult: { mutation in
            finished?(mutation.trashChanges.compactMap { change in
                if case .remove(let id) = change { return id }
                return nil
            })
        }) {
            var restored: [(BrowserTrashItem, FileReference)] = []
            var issues: [String] = []
            for entry in entries {
                guard let item = entry.known, item.canRestore, entry.reference == item.reference else {
                    let nextStep = entry.reference == nil
                        ? "Check Finder’s Trash for this item."
                        : "Use Restore To… to choose a folder."
                    issues.append("\(entry.name): Original location unavailable. \(nextStep)")
                    continue
                }
                do {
                    restored.append((item, try FileOperations.restore(item.receipt)))
                } catch {
                    issues.append("\(entry.name): \(error.localizedDescription)")
                }
            }
            return MutationResult(
                message: "Restored \(restored.count) of \(entries.count) selected items.",
                issues: issues, changed: !restored.isEmpty,
                undo: restored.reversed().map { .trash($0.1) },
                trashChanges: restored.map { .remove($0.0.id) }
            )
        }
    }

    func restoreFromTrash(_ entry: TrashListEntry, into folder: URL) {
        if entry.known != nil {
            restore(entry, into: folder)
            return
        }
        guard let source = entry.reference else { return }
        runMutation(title: "Restore") {
            let moved = try FileOperations.move(source, into: folder)
            return MutationResult(message: "Restored \(moved.moved.url.lastPathComponent).", changed: true,
                                  undo: [.undoMove(moved, canRedoRename: false)])
        }
    }

    @discardableResult
    func deletePermanently(_ confirmed: [FileReference], trash: [BrowserTrashItem] = [],
                           afterTrashFailure: Bool = false,
                           finished: (([FileReference]) -> Void)? = nil) -> Task<Void, Never>? {
        let sources = unique(confirmed)
        let previousFailures = untrashed
        guard !sources.isEmpty else { return nil }
        return runMutation(title: "Delete Permanently", onResult: { mutation in
            finished?(mutation.removed)
        }) {
            var removed: [FileReference] = []
            var changes: [TrashChange] = []
            var issues: [String] = []
            for source in sources {
                do {
                    let remaining = try FileOperations.deletePermanently(source)
                    removed.append(source)
                    for item in trash where item.reference == source { changes.append(.remove(item.id)) }
                    if let remaining { issues.append("Temporary cleanup failed at \(remaining.path).") }
                } catch {
                    issues.append("\(source.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let deleted = Dictionary(uniqueKeysWithValues: removed.map { ($0.url.path, $0) })
            let remaining = afterTrashFailure ? previousFailures.filter { deleted[$0.url.path] != $0 } : nil
            return MutationResult(message: "Permanently deleted \(removed.count) of \(sources.count) items.",
                                  issues: issues, changed: !removed.isEmpty, trashChanges: changes, untrashed: remaining,
                                  removed: removed)
        }
    }

    func previewBatch(
        _ sources: [FileReference], in folder: URL, rules: [BatchRenameRule]
    ) async throws -> BatchRenamePlan {
        let work = Task.detached(priority: .userInitiated) {
            try BatchRenamePlan.preview(sources, in: folder, rules: rules)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    func apply(_ plan: BatchRenamePlan) {
        runMutation(title: "Batch Rename") {
            let outcomes = try plan.apply()
            var changed: [MoveReceipt] = []
            var issues: [String] = []
            for (proposal, outcome) in zip(plan.proposals, outcomes) {
                switch outcome {
                case .renamed(let receipt): changed.append(receipt)
                case .failed(let message): issues.append("\(proposal.source.url.lastPathComponent): \(message)")
                case .unchanged, .cancelled, .notAttempted: break
                }
            }
            return MutationResult(
                message: "Renamed \(itemCount(changed.count)).", issues: issues, changed: !changed.isEmpty,
                undo: changed.reversed().map { .undoMove($0, canRedoRename: true) }
            )
        }
    }

    func applySync(_ plan: FolderSyncPlan, resolving mergeIssue: BrowserTransferIssue? = nil) -> Task<Void, Never>? {
        let activeTransfer = transfer?.id
        if let mergeIssue {
            guard let transfer, !transfer.running, transfer.issues.contains(where: { $0.id == mergeIssue.id }) else {
                return nil
            }
        }
        let operation = mergeIssue == nil ? "Sync" : "Merge"
        return runMutation(title: "Folder " + operation, onSuccess: { [weak self] mutation in
            guard let issue = mergeIssue, let activeTransfer, let source = issue.conflict?.merge?.incoming.url,
                  mutation.completed else { return }
            self?.resolveConflict(issue, transferID: activeTransfer, source: source)
        }) {
            let result = try plan.apply(isCancelled: { Task.isCancelled })
            var undo: [HistoryStep] = []
            var changes: [TrashChange] = []
            var issues = result.problem.map { [$0] } ?? []
            for action in result.changes {
                switch action {
                case .copied(let copy):
                    undo.append(.trash(copy.copied))
                    if let stage = copy.remainingStagingFolder { issues.append("Temporary cleanup failed at \(stage.path).") }
                case .createdFolder(let folder):
                    undo.append(.trashEmpty(folder))
                case .replaced(let receipt):
                    let previous = BrowserTrashItem(receipt: receipt.previous)
                    changes.append(.add(previous))
                    undo.append(.replacement(receipt.installed, previous))
                    if let stage = receipt.remainingStagingFolder { issues.append("Temporary cleanup failed at \(stage.path).") }
                case .trashed(let receipt, let emptyFolder):
                    let item = BrowserTrashItem(receipt: receipt)
                    changes.append(.add(item))
                    if item.canRestore { undo.append(emptyFolder ? .restoreEmpty(item) : .restore(item)) }
                    else { issues.append("Moved to Trash. Open macOS Trash to find \(item.originalURL.path).") }
                }
            }
            let complete = !result.cancelled && result.problem == nil && result.changes.count == plan.changeCount
            let outcome = result.cancelled ? "stopped" : complete ? "finished" : "paused on an issue"
            return MutationResult(message: "\(operation) \(outcome). Applied \(result.changes.count) of \(plan.changeCount) changes.",
                                  issues: issues, changed: !result.changes.isEmpty,
                                  undo: Array(undo.reversed()), trashChanges: changes, completed: complete)
        }
    }

    func undo(in visit: UUID? = nil) {
        let origin = visit ?? replacementFeedback?.visit
        replacementFeedback = nil
        replay(undo: true, reviewVisit: origin)
    }
    func redo() { replay(undo: false) }

    @discardableResult
    private func runMutation(
        title: String, onSuccess: ((MutationResult) -> Void)? = nil, onFinish: (() -> Void)? = nil,
        onResult: ((MutationResult) -> Void)? = nil,
        _ operation: @escaping @Sendable () throws -> MutationResult
    ) -> Task<Void, Never>? {
        guard !busy, replacementReview == nil else { return nil }
        busy = true
        issuesAreFromTransfer = false
        issues = []
        status = title + "…"
        let worker = Task.detached(priority: .userInitiated) { Result { try operation() } }
        return Task {
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            busy = false
            switch result {
            case .success(let mutation):
                onSuccess?(mutation)
                finishMutation(mutation, title: title)
                onResult?(mutation)
            case .failure(let error) where error is CancellationError:
                status = "Operation cancelled."
                notifyMutation()
            case .failure(let error):
                status = error.localizedDescription
                issues = [status]
                notifyMutation()
            }
            onFinish?()
            startNextQueuedTransfer()
        }
    }

    @discardableResult
    private func finishMutation(_ mutation: MutationResult, title: String, arrival: BrowserTransferArrival? = nil,
                                historyID: UUID? = nil) -> Bool {
        applyTrashChanges(mutation.trashChanges)
        if let untrashed = mutation.untrashed { self.untrashed = untrashed }
        if mutation.changed {
            redoHistory.removeAll()
            let restoredIDs = Set(mutation.trashChanges.compactMap { change -> UUID? in
                if case .remove(let id) = change { return id }
                return nil
            })
            if !restoredIDs.isEmpty {
                undoHistory = undoHistory.compactMap { group in
                    let remaining = group.steps.filter { step in
                        switch step {
                        case .restore(let item), .restoreEmpty(let item), .restoreCombinedFolder(let item), .replacement(_, let item), .crossVolumeMove(_, let item):
                            return !restoredIDs.contains(item.id)
                        case .undoCrossVolumeReplacement(_, let source, let previous):
                            return !restoredIDs.contains(source.id) && !restoredIDs.contains(previous.id)
                        case .redoCrossVolumeReplacement(_, let archived):
                            return !restoredIDs.contains(archived.id)
                        default: return true
                        }
                    }
                    return remaining.isEmpty ? nil : HistoryGroup(title: group.title, steps: remaining, id: group.id)
                }
            }
            if !mutation.undo.isEmpty {
                undoHistory.append(HistoryGroup(title: title, steps: mutation.undo, id: historyID))
            }
            updateHistoryNames()
        }
        issues = mutation.issues
        status = mutation.message
        if let issue = mutation.issues.first { status += " " + issue }
        return notifyMutation(arrival: arrival)
    }

    func canUndoReplacement(_ message: BrowserReplacementFeedback) -> Bool {
        guard let id = message.historyID else { return false }
        return !busy && replacementReview == nil && undoHistory.contains { $0.id == id }
    }

    func undoReplacement(_ message: BrowserReplacementFeedback) {
        guard replacementFeedback?.id == message.id, canUndoReplacement(message), let id = message.historyID else { return }
        replacementFeedback = nil
        replay(undo: true, reviewVisit: message.visit, historyID: id)
    }

    private func replay(undo: Bool, reviewVisit: UUID? = nil, historyID: UUID? = nil) {
        let history = undo ? undoHistory : redoHistory
        let index = historyID.map { id in history.firstIndex { $0.id == id } } ?? history.indices.last
        guard !busy, replacementReview == nil, let index else { return }
        let group = history[index]
        busy = true
        issuesAreFromTransfer = false
        issues = []
        status = "\(undo ? "Undoing" : "Redoing") \(group.title)…"
        let knownTrash = trashItems
        Task {
            let result = await Task.detached(priority: .userInitiated) { group.perform(knownTrash: knownTrash) }.value
            busy = false
            applyTrashChanges(result.trashChanges)
            let pending = HistoryGroup(title: group.title, steps: result.remaining, id: group.id)
            let reverse = HistoryGroup(title: group.title, steps: result.inverse)
            if undo {
                undoHistory.remove(at: index)
                if !pending.steps.isEmpty { undoHistory.insert(pending, at: index) }
                if !reverse.steps.isEmpty { redoHistory.append(reverse) }
            } else {
                redoHistory.removeLast()
                if !pending.steps.isEmpty { redoHistory.append(pending) }
                if !reverse.steps.isEmpty { undoHistory.append(reverse) }
            }
            updateHistoryNames()
            let verb = undo ? "Undid" : "Redid"
            status = "\(verb) \(result.completed) of \(group.steps.count) changes."
            if let issue = result.issue {
                status += " " + issue
                issues = [issue]
            }
            notifyMutation(moves: result.inverse.reversed().compactMap(\.movedPath))
            if undo, ["Replace", "Combine Folders", "Keep Both"].contains(group.title) {
                replacementRestored.send(result.inverse.flatMap(\.restoredByReplacementUndo))
                if result.remaining.isEmpty, result.issue == nil, let reviewVisit {
                    let message: String
                    switch result.inverse.count == 1 ? result.inverse.first : nil {
                    case .redoMoveReplacement, .redoCrossVolumeReplacement:
                        message = "Both files are back where they were."
                    case .replacement(let installed, _):
                        let url = installed.reference.url
                        message = "The earlier “\(url.lastPathComponent)” is back in “\(url.deletingLastPathComponent().lastPathComponent)”."
                    default:
                        message = "Everything is back where it was."
                    }
                    postReplacementFeedback(message, undo: false, visit: reviewVisit)
                }
            }
        }
    }

    @discardableResult
    private func notifyMutation(moves: [BrowserMovedPath] = [], arrival: BrowserTransferArrival? = nil) -> Bool {
        let saved = persistRecovery()
        mutationMoves = moves
        mutationRevision = UUID()
        mutations.send(arrival)
        didMutate?()
        return saved
    }

    private func persistRecovery() -> Bool {
        undoRedoPersisted = false
        guard let recoveryURL else { return true }
        do {
            if unreadableRecoveryStore {
                let unreadable = try FileReference(url: recoveryURL)
                let name = recoveryURL.lastPathComponent + ".unreadable-" + UUID().uuidString
                _ = try FileOperations.move(unreadable, into: recoveryURL.deletingLastPathComponent(), named: name)
                unreadableRecoveryStore = false
            }
            try RecoveryState(trash: trashItems, undo: undoHistory, redo: redoHistory,
                              interruptedTransfer: interruptedTransfer, settledTransferID: settledTransferID)
                .save(to: recoveryURL)
            // An update preserves the same bounded history as an ordinary reopen.
            undoRedoPersisted = true
            return true
        } catch {
            let message = "Could not save recovery history for the next launch."
            issues.append(message)
            status += status.isEmpty ? message : " " + message
            return false
        }
    }

    private func applyTrashChanges(_ changes: [TrashChange]) {
        for change in changes {
            switch change {
            case .add(let item): trashItems.insert(item, at: 0)
            case .remove(let id): trashItems.removeAll { $0.id == id }
            }
        }
    }

    private func updateHistoryNames() {
        undoName = undoHistory.last?.title
        redoName = redoHistory.last?.title
    }

    private func unique(_ sources: [FileReference]) -> [FileReference] {
        var seen: Set<String> = []
        return sources.filter { seen.insert($0.url.path).inserted }
    }
}

struct BrowserMovedPath: Equatable, Sendable {
    let from: URL
    let to: URL
}

private func moveHistory(for moves: [BrowserCompletedMove]) -> (undo: [HistoryStep], trash: [TrashChange]) {
    var trash: [TrashChange] = []
    let undo = moves.reversed().map { move -> HistoryStep in
        switch move {
        case .sameVolume(let receipt):
            return .undoMove(receipt, canRedoRename: false)
        case .crossVolume(let receipt):
            let item = BrowserTrashItem(receipt: receipt.backup)
            trash.append(.add(item))
            return .crossVolumeMove(receipt, item)
        }
    }
    return (undo, trash)
}

struct BrowserReplacementFeedback: Identifiable {
    let id = UUID()
    let message: String
    let undo: Bool
    let visit: UUID?
    let historyID: UUID?
}

private func itemCount(_ count: Int) -> String { count == 1 ? "1 item" : "\(count) items" }

private struct MutationResult: Sendable {
    let message: String
    var issues: [String] = []
    var changed = false
    var undo: [HistoryStep] = []
    var trashChanges: [TrashChange] = []
    var createdItem: FileReference?
    var untrashed: [FileReference]?
    var completed = true
    var removed: [FileReference] = []
}

private enum TrashChange: Sendable {
    case add(BrowserTrashItem)
    case remove(UUID)
}

private func changes(for partial: CrossVolumeReplacementNeedsReview, known: [BrowserTrashItem]) -> [TrashChange] {
    let restored = known.filter { item in
        guard let reference = item.reference else { return false }
        return partial.restoredTrash.contains(reference)
    }
    return restored.map { .remove($0.id) } + partial.addedTrash.map { .add(BrowserTrashItem(receipt: $0)) }
}

private enum HistoryStep: Codable, Sendable {
    // Keep the serialized fields so earlier recovery snapshots still open.
    case undoMove(MoveReceipt, canRedoRename: Bool)
    case rename(FileReference, String)
    case restore(BrowserTrashItem)
    case trash(FileReference)
    case trashEmpty(FileReference)
    case restoreEmpty(BrowserTrashItem)
    case restoreCombinedFolder(BrowserTrashItem)
    case trashCombinedFolder(FileReference)
    case replacement(ReviewedFile, BrowserTrashItem)
    case undoMoveReplacement(FileReference, ReviewedFile, BrowserTrashItem)
    case redoMoveReplacement(ReviewedFile, ReviewedFile)
    case crossVolumeMove(CrossVolumeMoveReceipt, BrowserTrashItem)
    case undoCrossVolumeReplacement(CrossVolumeReplacementReceipt, BrowserTrashItem, BrowserTrashItem)
    case redoCrossVolumeReplacement(ReversedCrossVolumeReplacementReceipt, BrowserTrashItem)

    /// A step that undoes a move carries that move's receipt; in a replay's inverse, that is the
    /// move the replay just made.
    var movedPath: BrowserMovedPath? {
        guard case .undoMove(let receipt, _) = self else { return nil }
        return BrowserMovedPath(from: receipt.original.url, to: receipt.moved.url)
    }

    var restoredByReplacementUndo: [FileReference] {
        switch self {
        case .redoMoveReplacement(let source, let destination): return [source.reference, destination.reference]
        case .replacement(let installed, _): return [installed.reference]
        case .redoCrossVolumeReplacement(let receipt, _):
            return [receipt.source.reference, receipt.destination.reference]
        case .undoMove(let receipt, _): return [receipt.moved]
        case .trashEmpty(let restored), .trashCombinedFolder(let restored): return [restored]
        default: return []
        }
    }

    func perform() throws -> (inverse: HistoryStep?, trashChanges: [TrashChange]) {
        switch self {
        case .undoMove(let receipt, let canRedoRename):
            let inverse = try FileOperations.reverse(receipt)
            return (.undoMove(inverse, canRedoRename: canRedoRename), [])
        case .rename(let source, let name):
            let receipt = try FileOperations.rename(source, to: name)
            return (.undoMove(receipt, canRedoRename: true), [])
        case .restore(let item):
            let restored = try FileOperations.restore(item.receipt)
            return (.trash(restored), [.remove(item.id)])
        case .trash(let source):
            let item = BrowserTrashItem(receipt: try FileOperations.trash(source))
            return (item.canRestore ? .restore(item) : nil, [.add(item)])
        case .trashCombinedFolder(let source):
            let item = BrowserTrashItem(receipt: try FileOperations.trashEmptyFolder(source, allowingFinderMetadata: true))
            return (item.canRestore ? .restoreCombinedFolder(item) : nil, [.add(item)])
        case .restoreCombinedFolder(let item):
            let restored = try FileOperations.restore(item.receipt)
            return (.trashCombinedFolder(restored), [.remove(item.id)])
        case .trashEmpty(let source):
            let item = BrowserTrashItem(receipt: try FileOperations.trashEmptyFolder(source))
            return (item.canRestore ? .restoreEmpty(item) : nil, [.add(item)])
        case .restoreEmpty(let item):
            let restored = try FileOperations.restore(item.receipt)
            return (.trashEmpty(restored), [.remove(item.id)])
        case .replacement(let installed, let displaced):
            let restored = try FileOperations.restoreReplacedFile(displaced.receipt, replacing: installed)
            let previous = BrowserTrashItem(receipt: restored.previous)
            return (.replacement(restored.installed, previous), [.remove(displaced.id), .add(previous)])
        case .undoMoveReplacement(let original, let installed, let previous):
            let restored = try FileOperations.undoMoveReplacement(original, installed: installed, previous: previous.receipt)
            return (.redoMoveReplacement(restored.source, restored.destination), [.remove(previous.id)])
        case .redoMoveReplacement(let source, let destination):
            let receipt = try FileOperations.replaceMove(source, replacing: destination)
            let previous = BrowserTrashItem(receipt: receipt.previous)
            return (.undoMoveReplacement(source.reference, receipt.installed, previous), [.add(previous)])
        case .crossVolumeMove(let move, let archived):
            let reversed = try FileOperations.reverse(move)
            let previous = BrowserTrashItem(receipt: reversed.backup)
            return (.crossVolumeMove(reversed, previous), [.remove(archived.id), .add(previous)])
        case .undoCrossVolumeReplacement(let receipt, let original, let previous):
            let reversed = try FileOperations.reverse(receipt)
            let archived = BrowserTrashItem(receipt: reversed.archivedCopy)
            return (.redoCrossVolumeReplacement(reversed, archived),
                    [.remove(original.id), .remove(previous.id), .add(archived)])
        case .redoCrossVolumeReplacement(let receipt, let archived):
            let redone = try FileOperations.reverse(receipt)
            let original = BrowserTrashItem(receipt: redone.sourceBackup)
            let previous = BrowserTrashItem(receipt: redone.previousTarget)
            return (.undoCrossVolumeReplacement(redone, original, previous),
                    [.remove(archived.id), .add(original), .add(previous)])
        }
    }
}

private struct HistoryGroup: Codable, Sendable {
    let title: String
    let steps: [HistoryStep]
    var id: UUID? = nil

    struct Result: Sendable {
        var inverse: [HistoryStep] = []
        var remaining: [HistoryStep] = []
        var trashChanges: [TrashChange] = []
        var completed = 0
        var issue: String?
    }

    func perform(knownTrash: [BrowserTrashItem]) -> Result {
        var result = Result()
        for (index, step) in steps.enumerated() {
            do {
                let applied = try step.perform()
                if let inverse = applied.inverse { result.inverse.append(inverse) }
                result.trashChanges.append(contentsOf: applied.trashChanges)
                result.completed += 1
            } catch let partial as CrossVolumeReplacementNeedsReview {
                result.issue = partial.localizedDescription
                result.trashChanges.append(contentsOf: changes(for: partial, known: knownTrash))
                result.remaining = Array(steps.dropFirst(index + 1))
                break
            } catch {
                result.issue = error.localizedDescription
                switch error as? FileOperationError {
                case .moveNeedsReview, .replacementNeedsReview, .crossVolumeMoveNeedsReview:
                    result.remaining = Array(steps.dropFirst(index + 1))
                default:
                    result.remaining = Array(steps.dropFirst(index))
                }
                break
            }
        }
        result.inverse.reverse()
        return result
    }
}

private struct RecoveryState: Codable {
    var version = 1
    let trash: [BrowserTrashItem]
    let undo: [HistoryGroup]
    let redo: [HistoryGroup]
    let interruptedTransfer: InterruptedTransferNotice?
    let settledTransferID: UUID?

    private static let maxBytes = 4 * 1024 * 1024

    static func load(from url: URL) throws -> RecoveryState? {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw CocoaError(.fileReadNoPermission)
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size >= 0, info.st_size <= maxBytes else { throw CocoaError(.fileReadCorruptFile) }
        guard let bytes = try file.read(upToCount: maxBytes + 1), bytes.count <= maxBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let state = try JSONDecoder().decode(RecoveryState.self, from: bytes)
        guard state.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return state
    }

    func save(to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        guard let directory = try RichFilesSupportDirectory.open(parent, create: true) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        defer { try? directory.close() }
        let encoder = JSONEncoder()
        for budget in [512, 256, 128, 64, 32, 16, 8, 0] {
            let recent = RecoveryState(trash: Array(trash.prefix(min(2_000, 4 * budget))),
                                       undo: Self.recentGroups(undo, stepBudget: budget),
                                       redo: Self.recentGroups(redo, stepBudget: budget),
                                       interruptedTransfer: interruptedTransfer, settledTransferID: settledTransferID)
            let bytes = try encoder.encode(recent)
            if bytes.count <= Self.maxBytes {
                try bytes.write(to: url, options: .atomic)
                return
            }
        }
        throw CocoaError(.fileWriteOutOfSpace)
    }

    private static func recentGroups(_ groups: [HistoryGroup], stepBudget: Int) -> [HistoryGroup] {
        var remaining = stepBudget
        var result: [HistoryGroup] = []
        for group in groups.suffix(40).reversed() {
            guard remaining > 0 else { break }
            let steps = Array(group.steps.prefix(remaining))
            result.append(HistoryGroup(title: group.title, steps: steps, id: group.id))
            remaining -= steps.count
        }
        return result.reversed()
    }
}
