import Darwin
import Foundation
import RichFilesCore

enum BrowserReplacementChoice: String, CaseIterable, Sendable {
    case replace = "Replace"
    case keepBoth = "Keep both"
    case skip = "Skip"
    case combine = "Combine"
}

struct BrowserReplacementItem: Identifiable, Sendable {
    var id: URL { input.url }
    let input: BrowserTransferSource
    let destination: BrowserTransferDestination
    var incoming: FileEntry?
    var existing: FileEntry?
    var previousIncoming: FileEntry?
    var previousExisting: FileEntry?
    var replacement: BrowserFileConflict.Replacement?
    var locked = false

    var edited: Bool {
        guard let incoming, let previousIncoming else { return false }
        return incoming.modified != previousIncoming.modified || incoming.size != previousIncoming.size ||
            incoming.identity != previousIncoming.identity
    }
    var folders: Bool { incoming?.kind == .directory && existing?.kind == .directory }
    var mixed: Bool { (incoming?.kind == .directory) != (existing?.kind == .directory) }
    var canReplace: Bool { replacement != nil && !locked && !folders }
    var defaultChoice: BrowserReplacementChoice {
        folders ? .combine : mixed || !canReplace ? .keepBoth : .replace
    }

    func refreshed(move: Bool, followsEdits: Bool) -> Self {
        var item = self
        let current = try? input.currentReference(followsEdits: followsEdits)
        item.incoming = current.flatMap { try? FileEntry(url: $0.url) }
        let target = destination.url.appendingPathComponent(input.url.lastPathComponent)
        let sameFolder = BrowserTransferJob.isSameFolder(input.url, destination.url)
        item.existing = sameFolder ? nil : try? FileEntry(url: target)
        item.previousIncoming = previousIncoming ?? incoming
        item.previousExisting = existing ?? previousExisting
        var status = stat()
        item.locked = lstat(target.path, &status) == 0 &&
            status.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) != 0
        if item.locked == locked, sameVersion(item.incoming, incoming), sameVersion(item.existing, existing) {
            return item
        }
        item.replacement = nil
        if let current, let existing = item.existing, !item.locked, !item.folders,
           !item.mixed || !move || current.identity.device == existing.identity.device {
            item.replacement = BrowserTransferJob.describeConflict(
                .captured(current), existing: existing.url, move: move, includingFolder: item.mixed)?.reviewed
        }
        return item
    }

    private func sameVersion(_ lhs: FileEntry?, _ rhs: FileEntry?) -> Bool {
        lhs?.identity == rhs?.identity && lhs?.modified == rhs?.modified && lhs?.size == rhs?.size
    }
}

struct BrowserReplacementReview: Sendable {
    let id: UUID
    let request: BrowserTransferRequest
    let items: [BrowserReplacementItem]
    let started = ProcessInfo.processInfo.systemUptime

    var folderName: String { request.folder.lastPathComponent }
    var verb: String { request.move ? "move" : "copy" }
    var gerund: String { request.move ? "moving" : "copying" }
    var fromClipboard: Bool { request.confirmReplacement && request.fromClipboard }

    init(id: UUID, request: BrowserTransferRequest, destination: BrowserTransferDestination) {
        self.id = id
        self.request = request
        items = request.sources.map { input in
            let item = BrowserReplacementItem(input: input, destination: destination,
                incoming: request.clipboardEntries[input.url])
            return item.refreshed(move: request.move, followsEdits: request.fromClipboard)
        }
    }
}

struct BrowserFolderCombination: Sendable {
    private(set) var sources: [FileReference] = []
    private(set) var items: [BrowserReplacementItem] = []

    init(parent: BrowserReplacementItem, move: Bool) throws {
        try addChildren(of: parent, move: move)
    }

    private mutating func addChildren(of item: BrowserReplacementItem, move: Bool) throws {
        guard let source = item.incoming, let target = item.existing else {
            throw FileOperationError.sourceChanged(item.input.url)
        }
        let reference = try source.operationReference()
        let destination = try BrowserTransferDestination(folder: target.url)
        guard destination.identity == target.identity, reference.identity != target.identity,
              !destination.url.path.hasPrefix(reference.url.path + "/") else {
            throw FileOperationError.folderChanged(target.url)
        }
        sources.append(reference)
        let children = try FileManager.default.contentsOfDirectory(at: reference.url, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        for url in children {
            if url.lastPathComponent == ".DS_Store",
               (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                continue
            }
            let child = BrowserReplacementItem(input: .captured(try FileReference(url: url)), destination: destination)
                .refreshed(move: move, followsEdits: false)
            if child.folders {
                try addChildren(of: child, move: move)
            } else {
                items.append(child)
            }
        }
    }
}
