import AppKit
import ImageIO
import RichFilesCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct BrowserReplacementSheet: View {
    let review: BrowserReplacementReview
    let maximumHeight: CGFloat
    @ObservedObject var actions: BrowserActions
    @Environment(\.colorScheme) private var scheme
    @State private var items: [BrowserReplacementItem] = []
    @State private var inner: [BrowserReplacementItem]?
    @State private var combiningParents: [BrowserReplacementItem] = []
    @State private var outsideDecisions: [URL: BrowserReplacementChoice] = [:]
    @State private var combinations: [BrowserFolderCombination] = []
    @State private var combining = false
    @State private var choosingEach = false
    @State private var decisions: [URL: BrowserReplacementChoice] = [:]
    @State private var highlighted = 0
    @State private var visibleItems: Set<URL> = []

    private var all: [BrowserReplacementItem] { inner ?? items }
    private var clashes: [BrowserReplacementItem] {
        all.filter { $0.previousExisting != nil || $0.existing != nil }
    }
    private var live: [BrowserReplacementItem] { clashes.filter { $0.incoming != nil } }
    private var clean: Int { all.count { $0.incoming != nil } - live.count }
    private var outsideItems: [BrowserReplacementItem] {
        guard inner != nil else { return [] }
        let parents = Set(combiningParents.map(\.id))
        return items.filter { !parents.contains($0.id) }
    }
    private var outsideCount: Int {
        outsideItems.count { $0.incoming != nil && outsideDecisions[$0.id] != .skip }
    }
    private var selectedCount: Int {
        clean + live.count { selection($0) != .skip }
            + (review.request.move ? combinations.count { $0.items.isEmpty } : 0)
    }
    private var folder: String { quoted(combiningParents.count == 1 ? combiningParents[0].input.url.lastPathComponent : review.folderName) }
    private var verb: String { review.verb }
    private var gerund: String { review.gerund }
    private var dark: Bool { scheme == .dark }
    private var palette: BrowserPalette { BrowserPalette(scheme) }
    private var panel: Color { palette.floating }
    private var card: Color { BrowserPalette.rgb(dark ? 0x111a2c : 0xf6f3ec) }
    private var edge: Color { palette.line }
    private var badgeInk: Color { BrowserPalette.rgb(dark ? 0xe6c77d : 0x5c4610) }
    private var badgeFill: Color { BrowserPalette.rgb(dark ? 0x2a2617 : 0xefe4c4) }
    private var signal: Color { palette.signal }

    init(review: BrowserReplacementReview, maximumHeight: CGFloat, actions: BrowserActions) {
        self.review = review
        self.maximumHeight = maximumHeight
        self.actions = actions
        _items = State(initialValue: review.items)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if combining {
                ProgressView("Checking the folders…")
            } else if let first = clashes.first, live.isEmpty {
                gone(first)
            } else if choosingEach {
                each
            } else if live.count == 1, inner == nil, let first = live.first {
                single(first)
            } else {
                batch
            }
        }
        .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 16)
        .frame(maxWidth: 648)
        .background(panel)
        .font(BrowserTypography.reading(16))
        .background {
            ReplacementKeys { event in
                switch event.keyCode {
                case 53: cancel()
                case 126: advance(-1)
                case 125: advance(1)
                case 36, 76:
                    if combining { return true }
                    if live.isEmpty || choosingEach { apply() }
                    else if !enabledOptions.isEmpty { enabledOptions[safeHighlight].run() }
                default: return false
                }
                return true
            }
        }
        .task(id: review.id) {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(450)) }
                catch { return }
                let stage = inner != nil
                var visible = visibleItems
                if let first = live.first ?? clashes.first, live.count <= 1 { visible.insert(first.id) }
                let shown = all.filter { visible.contains($0.id) }
                guard !shown.isEmpty else { continue }
                let request = review.request
                let refreshed = await Task.detached(priority: .utility) {
                    shown.map { $0.refreshed(move: request.move, followsEdits: !stage && request.fromClipboard) }
                }.value
                guard !Task.isCancelled else { return }
                if stage != (inner != nil) { continue }
                let updates = Dictionary(uniqueKeysWithValues: refreshed.map { ($0.id, $0) })
                if stage { inner = inner?.map { updates[$0.id] ?? $0 } }
                else { items = items.map { updates[$0.id] ?? $0 } }
            }
        }
    }

    private struct Choice {
        let label: String
        let details: String
        let icon: String
        var disabled = false
        let run: () -> Void
    }

    private var enabledOptions: [Choice] {
        let options = live.count == 1 && inner == nil ? live.first.map(singleOptions) ?? [] : batchOptions
        return options.filter { !$0.disabled }
    }
    private var safeHighlight: Int { min(highlighted, max(0, enabledOptions.count - 1)) }
    private func advance(_ delta: Int) {
        guard !enabledOptions.isEmpty else { return }
        highlighted = (safeHighlight + delta + enabledOptions.count) % enabledOptions.count
    }

    private func quoted(_ name: String) -> String { "“" + name + "”" }
    private func heading(_ value: String) -> some View {
        Text(value).font(BrowserTypography.reading(20).weight(.semibold)).accessibilityAddTraits(.isHeader)
    }

    private func filename(_ item: BrowserReplacementItem) -> some View {
        Label(item.input.url.lastPathComponent, systemImage: item.incoming?.kind == .directory ? "folder.fill" : "doc")
            .fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
    }

    @ViewBuilder private func gone(_ item: BrowserReplacementItem) -> some View {
        let origin = quoted(item.input.url.deletingLastPathComponent().lastPathComponent)
        heading("This \(item.previousIncoming?.kind == .directory ? "folder" : "file") is no longer in \(origin)")
        filename(item)
        Text("Another app moved or deleted it, so there is nothing to \(verb). Nothing in \(folder) changed.")
            .foregroundStyle(palette.hint)
        comparison(item, incomingGone: true)
        HStack {
            Spacer()
            if clean > 0 { Button("Cancel", action: cancel).buttonStyle(SheetButtonStyle()) }
            let title = clean == 0 ? "OK" : "\(verb.capitalized) the other \(clean == 1 ? "file" : "files")"
            Button(title, action: apply).buttonStyle(SheetButtonStyle(primary: true))
        }
    }

    @ViewBuilder private func single(_ item: BrowserReplacementItem) -> some View {
        if item.existing == nil {
            heading("Nothing is in the way any more")
            filename(item)
            Text("Another app moved or deleted the one that was in \(folder).").foregroundStyle(palette.hint)
        } else {
            heading("A \(item.existing?.kind == .directory ? "folder" : "file") with this name is already in \(folder)")
            filename(item)
            if item.mixed {
                Text("A folder and a file can’t have the same name in one place.").foregroundStyle(palette.hint)
            }
        }
        comparison(item)
        if same(item) {
            Label("Same size and date. These are probably the same file.", systemImage: "equal.circle")
                .foregroundStyle(palette.hint)
        }
        if clean > 0 {
            Text("The other \(clean) \(clean == 1 ? "item goes" : "items go") into \(folder) as usual.")
                .foregroundStyle(palette.hint)
        }
        choiceRows(singleOptions(item))
        if clean > 0 {
            HStack {
                Spacer()
                Button("Cancel", action: cancel).buttonStyle(SheetButtonStyle())
            }
        }
    }

    private func singleOptions(_ item: BrowserReplacementItem) -> [Choice] {
        let cancelChoice = Choice(label: "Don’t \(verb) it", details: cancellation, icon: "xmark", run: cancel)
        let alternate = clean > 0 && item.existing != nil ?
            Choice(label: "Skip this item", details: "Only the other \(clean) \(clean == 1 ? "item goes" : "items go") in.",
                   icon: "forward.end") { apply([item.id: .skip]) } : cancelChoice
        guard item.existing != nil else {
            return [Choice(label: review.request.move ? "Move it here" : "Copy it here",
                           details: "It goes into \(folder) with its own name.", icon: "arrow.right", run: apply), cancelChoice]
        }
        let keep = Choice(label: item.folders ? "Keep both folders" : "Keep both",
                          details: "The one you’re \(gerund) is named \(quoted(availableName(item))).", icon: "plus.square.on.square") {
            apply([item.id: .keepBoth])
        }
        let replaceLabel = item.mixed
            ? (item.incoming?.kind == .directory ? "Replace the file with this folder" : "Replace the folder with this file")
            : "Replace the one in \(folder)"
        let replacementResult = item.mixed
            ? (item.incoming?.kind == .directory ? "This folder takes the place of the file " : "This file takes the place of the folder ") +
                quoted(item.input.url.lastPathComponent) + ". You can undo this."
            : "The one you’re \(gerund) takes its place. You can undo this."
        let replaceDetails = item.locked ? "It’s locked, so it can’t be replaced. Unlock it in its Properties first." :
            item.canReplace ? replacementResult : "This item can’t be replaced here."
        let replace = Choice(label: replaceLabel, details: replaceDetails, icon: item.locked ? "lock" : "arrow.triangle.2.circlepath",
                             disabled: !item.canReplace) { apply([item.id: .replace]) }
        if item.folders {
            let combine = Choice(label: "Combine them into one folder",
                                 details: "Everything ends up in \(quoted(item.input.url.lastPathComponent)). Next you choose what happens to any files with the same name.",
                                 icon: "folder.badge.plus") { combineFolders(item) }
            return [combine, keep, alternate]
        }
        return (item.mixed ? [keep, replace] : [replace, keep]) + [alternate]
    }

    private var cancellation: String {
        review.request.move && review.fromClipboard && inner == nil ?
            "Nothing changes. It stays cut, so you can paste it somewhere else." : "Nothing changes."
    }

    private var batchOptions: [Choice] {
        let count = live.count
        let allReplaceable = live.allSatisfy { $0.existing == nil || $0.canReplace }
        let replace = Choice(label: "Replace all \(count)",
                             details: allReplaceable ? "All \(count) files in \(folder) are replaced in one go. You can undo this." :
                                "Some items can’t be replaced. Choose what to do for each file.",
                             icon: "arrow.triangle.2.circlepath", disabled: !allReplaceable) { apply(picks(.replace)) }
        let keep = Choice(label: "Keep both, for all \(count)",
                          details: "The ones you’re \(gerund) get “(2)” added to their names.", icon: "plus.square.on.square") {
            apply(picks(.keepBoth))
        }
        let skip = clean > 0 ?
            Choice(label: count == 1 ? "Skip this item" : "Skip these \(count)", details: "Only the other \(clean) \(clean == 1 ? "file goes" : "files go") in.", icon: "forward.end") {
                apply(picks(.skip))
            } :
            Choice(label: "Don’t \(verb) them", details: cancellation, icon: "xmark", run: cancel)
        let each = Choice(label: "Choose for each file…", details: "See both versions of each file side by side and decide one by one.",
                          icon: "list.bullet") { choosingEach = true; highlighted = 0 }
        return [replace, keep, skip, each]
    }

    private var batch: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(inner == nil ? (live.count == 1 ? "An item with this name is already in \(folder)" :
                    "\(live.count) items with these names are already in \(folder)") :
                "\(live.count) files in \(folder) have the same names")
            if inner != nil {
                Text(combiningParents.count == 1 ? "You’re combining the two \(folder) folders." :
                    "You’re combining \(combiningParents.count) folder pairs.").foregroundStyle(palette.hint)
            }
            if clean > 0 {
                Text("The other \(clean) \(clean == 1 ? "file goes" : "files go") in as usual.").foregroundStyle(palette.hint)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(live) { item in
                        HStack(spacing: 10) {
                            thumbnail(item.incoming, width: 46, height: 32)
                            Text(combiningParents.count > 1 ? "\(item.destination.url.lastPathComponent)/\(item.input.url.lastPathComponent)" :
                                item.input.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(hint(item)).foregroundStyle(palette.hint)
                        }.padding(8)
                            .onAppear { visibleItems.insert(item.id) }
                            .onDisappear { visibleItems.remove(item.id) }
                        if item.id != live.last?.id { Divider() }
                    }
                }
            }.frame(height: min(CGFloat(min(live.count, 4)) * 49, max(49, maximumHeight - 422)))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(edge) }
            choiceRows(batchOptions)
            if clean > 0 || inner != nil {
                HStack {
                    Spacer()
                    Text("Nothing changes if you cancel.").foregroundStyle(palette.hint)
                    Button("Cancel", action: cancel).buttonStyle(SheetButtonStyle())
                }
            }
        }
    }

    private var each: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Choose for each file")
            Text("\(live.count) \(live.count == 1 ? "file has" : "files have") the same \(live.count == 1 ? "name" : "names") in \(folder).")
                .foregroundStyle(palette.hint)
            HStack(spacing: 10) {
                Text("For all \(live.count):")
                Button("Replace all") { decisions = picks(.replace) }.buttonStyle(.link)
                Button("Keep both for all") { decisions = picks(.keepBoth) }.buttonStyle(.link)
                Button("Skip all") { decisions = picks(.skip) }.buttonStyle(.link)
            }
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(live) { item in
                        eachRow(item)
                            .onAppear { visibleItems.insert(item.id) }
                            .onDisappear { visibleItems.remove(item.id) }
                    }
                }.padding(2)
            }.frame(height: min(CGFloat(min(live.count, 4)) * 136, 470, max(110, maximumHeight - 175)))
            eachFooter
        }
    }

    private var eachFooter: some View {
        let counts = Dictionary(grouping: live, by: selection).mapValues(\.count)
        let count = selectedCount + outsideCount
        let parts = [(BrowserReplacementChoice.replace, "replaced"), (.combine, "combined"),
                     (.keepBoth, "kept as both"), (.skip, "skipped")]
        var summary = parts.compactMap { choice, label in counts[choice].map { "\($0) \(label)" } }
        if outsideCount > 0 {
            summary.append("\(outsideCount) outside the \(combiningParents.count == 1 ? "folder" : "folders") to \(verb)")
        }
        let title = count == 0 ? "Nothing to \(verb.capitalized)" : inner != nil && selectedCount > 0 ? "Combine Folders" :
            counts[.combine] != nil ? "Review Folders" :
            "\(verb.capitalized) \(count) \(count == 1 ? "File" : "Files")"
        return HStack {
            Button("Back") { choosingEach = false; highlighted = 0 }.buttonStyle(SheetButtonStyle())
            Spacer()
            Text(summary.joined(separator: " · ")).foregroundStyle(palette.hint)
            Button("Cancel", action: cancel).buttonStyle(SheetButtonStyle())
            Button(title, action: apply).buttonStyle(SheetButtonStyle(primary: true)).disabled(count == 0)
        }
    }

    private func eachRow(_ item: BrowserReplacementItem) -> some View {
        let options: [BrowserReplacementChoice] = item.folders ? [.combine, .keepBoth, .skip] : [.replace, .keepBoth, .skip]
        return VStack(alignment: .leading, spacing: 8) {
            filename(item)
            comparison(item, compact: true)
            HStack(spacing: 0) {
                ForEach(options, id: \.self) { option in
                    eachButton(option, item: item)
                }
            }.clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(10)
        .background(card, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(edge) }
    }

    private func eachButton(_ option: BrowserReplacementChoice, item: BrowserReplacementItem) -> some View {
        let chosen = selection(item) == option
        return Button {
            decisions[item.id] = option
        } label: {
            Text(chosen ? "✓ " + option.rawValue : option.rawValue)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(chosen ? palette.selectionFill : panel)
        }
        .buttonStyle(.plain)
        .disabled(option == .replace && !item.canReplace)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .overlay { Rectangle().strokeBorder(chosen ? palette.selectionEdge : palette.controlLine) }
    }

    private func choiceRows(_ choices: [Choice]) -> some View {
        VStack(spacing: 4) {
            ForEach(choices.indices, id: \.self) { index in
                let choice = choices[index]
                let selected = !choice.disabled && choices.prefix(index).count { !$0.disabled } == safeHighlight
                let row = ReplacementChoiceRow(
                    label: choice.label, details: choice.details, icon: choice.icon,
                    disabled: choice.disabled, highlighted: selected, card: card
                )
                if choice.disabled {
                    row.accessibilityElement(children: .combine)
                } else {
                    Button(action: choice.run) { row }.buttonStyle(.plain)
                }
            }
        }
    }

    private struct ReplacementChoiceRow: View {
        let label: String
        let details: String
        let icon: String
        let disabled: Bool
        let highlighted: Bool
        let card: Color
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false
        private var palette: BrowserPalette { BrowserPalette(scheme) }

        var body: some View {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon).font(.system(size: 18))
                    .frame(width: 34, height: 34)
                    .foregroundStyle(highlighted ? palette.pane : palette.folder)
                    .background(highlighted ? palette.signal : card, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).fontWeight(.semibold).foregroundStyle(disabled ? palette.hint : palette.ink)
                    Text(details).foregroundStyle(disabled ? palette.attention : palette.hint).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if highlighted || icon == "xmark" {
                    Text(highlighted ? "Enter" : "Esc").font(BrowserTypography.reading(14))
                        .foregroundStyle(palette.hint).padding(.top, 7)
                }
            }.padding(.vertical, 10).padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(highlighted ? palette.selectionFill : hovering && !disabled ? palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(highlighted ? palette.selectionEdge : .clear) }
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }

    private func comparison(_ item: BrowserReplacementItem, incomingGone: Bool = false, compact: Bool = false) -> some View {
        let incoming = item.incoming ?? item.previousIncoming
        let existing = item.existing ?? item.previousExisting
        let pictures = !compact && isImage(incoming) && isImage(existing)
        let sourceLabel = compact ? (review.request.move ? "Yours" : "The copy") :
            incomingGone ? "The one you were \(gerund)" : "The one you’re \(gerund)"
        let targetLabel = compact ? "Already there" : item.existing == nil ? "Was in \(folder)" : "Already in \(folder)"
        let origin = "From " + quoted(item.input.url.deletingLastPathComponent().lastPathComponent)
        return HStack(alignment: .top, spacing: 12) {
            version(incoming, other: existing, label: sourceLabel,
                    picture: pictures, gone: incomingGone,
                    note: item.edited && review.fromClipboard && !incomingGone ?
                        "Edited after you \(review.request.move ? "cut" : "copied") it" : nil,
                    origin: origin, compact: compact)
            version(existing, other: incoming, label: targetLabel,
                    picture: pictures, gone: item.existing == nil, note: item.locked ? "Locked" : nil,
                    origin: existing?.typeDescription, compact: compact)
        }
    }

    private func version(_ entry: FileEntry?, other: FileEntry?, label: String, picture: Bool,
                         gone: Bool, note: String?, origin: String?, compact: Bool) -> some View {
        let layout = picture ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        let width: CGFloat? = picture ? nil : compact ? 44 : 50
        let pictureHeight = min(104, max(56, maximumHeight - 458))
        let height: CGFloat = picture ? pictureHeight : compact ? 40 : 58
        return layout {
            thumbnail(entry, width: width, height: height).opacity(gone ? 0.35 : 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(label).fontWeight(.semibold)
                if gone {
                    Text("No longer there").foregroundStyle(palette.hint)
                    Text("Another app moved or deleted it").foregroundStyle(palette.hint)
                } else {
                    versionFacts(entry, other: other)
                    if let note {
                        Text(note).foregroundStyle(palette.attention).fontWeight(.semibold)
                    } else if let origin, !compact {
                        Text(origin).foregroundStyle(palette.hint).lineLimit(1).truncationMode(.middle)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(compact ? 0 : 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(gone || compact ? .clear : card, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                if !compact {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(
                        gone ? palette.controlLine : note == nil ? edge : signal,
                        style: StrokeStyle(lineWidth: 1, dash: gone ? [4, 4] : [])
                    )
                }
            }
    }

    @ViewBuilder
    private func versionFacts(_ entry: FileEntry?, other: FileEntry?) -> some View {
        if let size = entry?.size {
            HStack(spacing: 6) {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).foregroundStyle(palette.hint)
                if let otherSize = other?.size, size > otherSize { tag("Larger") }
            }
        } else if entry?.kind == .directory {
            Text("Folder").foregroundStyle(palette.hint)
        }
        if let date = entry?.modified {
            let timestamp = Text(date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(palette.hint)
            if let otherDate = other?.modified, date > otherDate {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        timestamp
                        tag("Newer")
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        timestamp.fixedSize(horizontal: false, vertical: true)
                        tag("Newer")
                    }
                }
            } else {
                timestamp.fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text).fontWeight(.semibold).foregroundStyle(badgeInk).padding(.horizontal, 6)
            .background(badgeFill, in: Capsule())
    }

    private func thumbnail(_ entry: FileEntry?, width: CGFloat?, height: CGFloat) -> some View {
        ReplacementThumbnail(entry: entry, image: isImage(entry))
            .frame(width: width, height: height).frame(maxWidth: width ?? .infinity)
            .background(panel, in: RoundedRectangle(cornerRadius: 7))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(edge) }
    }

    private func isImage(_ entry: FileEntry?) -> Bool {
        guard let entry, entry.kind == .regularFile else { return false }
        return UTType(filenameExtension: entry.url.pathExtension)?.conforms(to: .image) == true
    }

    private func same(_ item: BrowserReplacementItem) -> Bool {
        guard let incoming = item.incoming, let existing = item.existing, let size = incoming.size,
              let date = incoming.modified else { return false }
        return size == existing.size && date == existing.modified
    }

    private func hint(_ item: BrowserReplacementItem) -> String {
        if item.existing == nil { return "Nothing in the way any more" }
        if item.locked { return "Locked" }
        if same(item) { return "Same size and date" }
        if let a = item.incoming?.modified, let b = item.existing?.modified, a != b {
            return a > b ? (review.request.move ? "Yours is newer" : "The copy is newer") : "The one there is newer"
        }
        if let a = item.incoming?.size, let b = item.existing?.size, a != b {
            return a > b ? "Yours is larger" : "The one there is larger"
        }
        return ""
    }

    private func availableName(_ item: BrowserReplacementItem) -> String {
        let url = item.input.url
        let ext = item.incoming?.kind == .directory ? "" : url.pathExtension
        let stem = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        for index in 2...1000 {
            let name = "\(stem) (\(index))" + (ext.isEmpty ? "" : "." + ext)
            if (try? FileReference(url: item.destination.url.appendingPathComponent(name))) == nil { return name }
        }
        return "\(stem) (2)" + (ext.isEmpty ? "" : "." + ext)
    }

    private func selection(_ item: BrowserReplacementItem) -> BrowserReplacementChoice {
        if let decision = decisions[item.id], decision != .replace || item.canReplace { return decision }
        return item.folders ? .keepBoth : item.defaultChoice
    }

    private func picks(_ choice: BrowserReplacementChoice) -> [URL: BrowserReplacementChoice] {
        Dictionary(uniqueKeysWithValues: live.compactMap { item in
            guard item.existing != nil || choice == .skip else { return nil }
            return (item.id, choice == .replace && !item.canReplace ? .keepBoth : choice)
        })
    }

    private func combineFolders(_ parent: BrowserReplacementItem) {
        prepareCombinations([parent], outside: [:])
    }

    private func prepareCombinations(_ parents: [BrowserReplacementItem], outside: [URL: BrowserReplacementChoice]) {
        guard !combining else { return }
        combining = true
        let move = review.request.move
        Task {
            let plans = await Task.detached(priority: .userInitiated) {
                Result { try parents.map { try BrowserFolderCombination(parent: $0, move: move) } }
            }.value
            guard actions.replacementReview?.id == review.id else { return }
            combining = false
            switch plans {
            case .success(let plans):
                combiningParents = parents
                outsideDecisions = outside
                combinations = plans
                let children = plans.flatMap(\.items)
                inner = children
                choosingEach = false
                highlighted = 0
                if children.allSatisfy({ $0.existing == nil }) { apply([:]) }
            case .failure:
                actions.failReplacement(review, message: "Couldn’t check the folders in \(folder). Nothing changed.")
            }
        }
    }

    private func apply() {
        let choices = choosingEach ? Dictionary(uniqueKeysWithValues: live.map { ($0.id, selection($0)) }) : [:]
        if choosingEach, selectedCount + outsideCount == 0 { return }
        if inner == nil {
            let parents = live.filter { $0.folders && choices[$0.id] == .combine }
            if !parents.isEmpty {
                prepareCombinations(parents, outside: choices)
                return
            }
        }
        apply(choices)
    }

    private func apply(_ choices: [URL: BrowserReplacementChoice]) {
        let selected = Set(all.filter { $0.incoming != nil && choices[$0.id] != .skip }.map(\.id))
        let combined = combinations.flatMap { plan -> [FileReference] in
            let candidates = plan.items.map(\.id)
            guard candidates.isEmpty || candidates.contains(where: selected.contains) else { return [] }
            return plan.sources.filter { source in
                let descendants = candidates.filter { $0.path.hasPrefix(source.url.path + "/") }
                return descendants.isEmpty || descendants.contains(where: selected.contains)
            }
        }
        actions.completeReplacement(review, items: all + outsideItems,
                                    decisions: choices.merging(outsideDecisions) { child, _ in child }, combined: combined)
    }

    private func cancel() { actions.cancelReplacement(review) }
}

private struct ReplacementThumbnail: View {
    let entry: FileEntry?
    let image: Bool
    @State private var bitmap: CGImage?

    var body: some View {
        Group {
            if let bitmap {
                GeometryReader { geometry in
                    Image(decorative: bitmap, scale: 1)
                        .resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
            } else {
                Image(systemName: entry?.kind == .directory ? "folder.fill" : "doc")
                    .font(.system(size: 24)).foregroundStyle(.secondary)
            }
        }.task(id: entry.map { "\($0.url.path)\($0.modified?.timeIntervalSince1970 ?? 0)" }) {
            bitmap = nil
            guard image, let url = entry?.url else { return }
            let result = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil as CGImage? }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 600
                ] as CFDictionary)
            }.value
            if !Task.isCancelled { bitmap = result }
        }
        .accessibilityHidden(true)
    }
}

struct BrowserReplacementOverlay: View {
    let review: BrowserReplacementReview
    let toolbarHeight: CGFloat
    @ObservedObject var actions: BrowserActions
    @Environment(\.colorScheme) private var scheme
    @State private var contentHeight: CGFloat?

    var body: some View {
        GeometryReader { geometry in
            let top = max(58, toolbarHeight + 8)
            let available = max(0, geometry.size.height - top - 16)
            let width = min(648, max(0, geometry.size.width - 28))
            let outline = RoundedRectangle(cornerRadius: 14)
            let palette = BrowserPalette(scheme)
            let dark = scheme == .dark
            ZStack(alignment: .top) {
                (dark ? Color.black.opacity(0.38) : BrowserPalette.rgb(0x0c1322).opacity(0.22))
                    .accessibilityHidden(true)
                ScrollView(showsIndicators: (contentHeight ?? 0) > available) {
                    BrowserReplacementSheet(review: review, maximumHeight: available, actions: actions)
                        .frame(width: width)
                        .background {
                            GeometryReader { content in
                                Color.clear.preference(key: ReplacementContentHeight.self, value: content.size.height)
                            }
                        }
                }
                .onPreferenceChange(ReplacementContentHeight.self) { height in
                    if height > 0 { contentHeight = height }
                }
                .frame(width: width, height: min(available, contentHeight ?? available))
                .clipShape(outline)
                .background {
                    outline.fill(palette.floating)
                        .shadow(color: .black.opacity(dark ? 0.55 : 0.18), radius: 15, y: 10)
                }
                .overlay { outline.strokeBorder(palette.controlLine) }
                .padding(.top, top)
            }
        }
    }

    private struct ReplacementContentHeight: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }
}

@MainActor
struct BrowserReplacementToast: View {
    let message: BrowserReplacementFeedback
    @ObservedObject var actions: BrowserActions
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let dark = scheme == .dark
        HStack(spacing: 14) {
            Image(systemName: message.undo ? "checkmark.circle" : "info.circle")
                .foregroundStyle(BrowserPalette.rgb(dark ? 0x5c4610 : 0xe6c77d))
                .accessibilityHidden(true)
            Text(message.message)
            if message.undo {
                Button("Undo") { actions.undoReplacement(message) }
                    .fontWeight(.semibold)
                    .buttonStyle(.plain)
                    .foregroundStyle(BrowserPalette.rgb(dark ? 0x5c4610 : 0xe6c77d))
                    .disabled(!actions.canUndoReplacement(message))
            }
        }
        .font(BrowserTypography.reading(16))
        .foregroundStyle(BrowserPalette.rgb(dark ? 0x0c1322 : 0xeef1f6))
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(BrowserPalette.rgb(dark ? 0xe7e3d9 : 0x1a2030), in: RoundedRectangle(cornerRadius: 9))
        .shadow(radius: 8, y: 4)
        .onHover { hovering = $0 }
        .task(id: hovering) {
            guard !hovering else { return }
            do { try await Task.sleep(for: .seconds(9)) }
            catch { return }
            actions.dismissReplacementFeedback(message.id)
        }
        .padding(12)
    }
}

private struct ReplacementKeys: NSViewRepresentable {
    var handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.handle = handle }

    final class MonitorView: NSView {
        var handle: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, !self.isHiddenOrHasHiddenAncestor, let window = self.window, event.window === window,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
                return self.handle?(event) == true ? nil : event
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
