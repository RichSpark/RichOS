import AppKit
import ApplicationServices
import Carbon
import ImageIO
import RichFilesCore

/// Scrolling capture as round 120 draws it: it starts the moment a way is chosen, a bar under the
/// area says what is happening, and it always ends in a picture of the page.
@MainActor
final class ScrollingCapture: NSObject, NSWindowDelegate {
    enum Mode: String, CaseIterable {
        // Round 120's order: Auto Scroll Down first (Return starts it), Scroll Manually last.
        case down, right, both, manual

        var title: String {
            switch self {
            case .manual: return "Scroll Manually"
            case .down: return "Auto Scroll Down"
            case .right: return "Auto Scroll Right"
            case .both: return "Auto Scroll Down and Right"
            }
        }

        var detail: String {
            switch self {
            // Round 120.1: it starts from where the page is now, and says so before anything starts.
            case .down: return "Scrolls for you, from here to the end of the page"
            case .right: return "Scrolls for you, from here to the right end"
            case .both: return "Scrolls for you both ways from here, for big sheets"
            case .manual: return "You scroll, RichGlance captures what passes"
            }
        }

        /// "Scrolling down by itself…", "This did not scroll right by itself."
        var way: String {
            switch self {
            case .down, .manual: return "down"
            case .right: return "right"
            case .both: return "down and right"
            }
        }
    }

    /// What the bar under the area is showing.
    private enum Phase { case asking, waitingForAccess, running, putting, failed }
    /// Why the capture ended, for the result's first sentence.
    private enum Ending { case end, stoppedAuto, stopped, tooFast, switched(String), limit, wide, time, nothing }

    private var mode: Mode
    private let chosen: Mode
    private let source: NSRunningApplication
    private let anchor: CGPoint
    private let displayID: CGDirectDisplayID
    private let displaySize: CGSize
    private let crop: CGRect
    private let region: CGRect
    private let visible: CGRect
    private let guide: NSWindow
    private let panel: ScrollPanel
    private var resultPanel: ScrollPanel?
    private var assembler = ScrollAssembly()
    private let head = ScrollStyle.text("", size: 18, weight: .bold)
    private let sub = ScrollStyle.text("", color: ScrollStyle.muted)
    private let sizeLabel = ScrollStyle.text("", weight: .bold)
    private let thumbnail = NSImageView()
    private lazy var stopButton = ScrollKeyButton("Stop", key: "↩", primary: true, target: self, action: #selector(stopPressed))
    private lazy var startOverButton = ScrollKeyButton("Start Over", key: "R", target: self, action: #selector(startOverPressed))
    private lazy var cancelButton = ScrollKeyButton("Cancel", key: "esc", target: self, action: #selector(cancelPressed))
    private var stream: ScrollFrameStream?
    private var frames: Task<Void, Never>?
    private var automatic: Task<Void, Never>?
    private var latestAutomaticFrame: CGImage?
    private var excludedWindows: Set<CGWindowID> = []
    private var deadline: Task<Void, Never>?
    private var completing: Task<Void, Never>?
    private var accessWatch: Task<Void, Never>?
    private var exclusion: Task<Void, Never>?
    private var excluding = 0
    private let started = ProcessInfo.processInfo.systemUptime
    private let id: UUID
    private var firstFrameMS: Int?
    private var received = 0
    private var accepted = 0
    private var movingShare: CGSize?
    private var lastPreview = 0.0
    private var reported = false
    private var recording = true
    private var liveKeys: LiveCaptureKeys?
    /// Where the pointer was before automatic scrolling moved it onto the selected area.
    private var pointerBefore: CGPoint?
    private var pointerAtStart: CGPoint?
    private var manualPointerMonitor: Any?
    private var manualPointerCleared = false
    /// Automatic scrolling is posting wheel steps. When nothing scrolls by itself, the same session
    /// goes on capturing what the user scrolls.
    private var scrollingByItself = false
    /// Try the edge only when there is no scrolling pane under the middle of the selection.
    private var tryEdge = false
    private var sweepColumn = 0
    private var sweepRightEdge: Int?
    private var phase = Phase.running
    /// On the question macOS asks once: 0 Open System Settings is gold, 1 Scroll It Myself.
    private var askGold = 0
    private var fellBack = false
    private var tooFast = false
    private var lastMoveDown = true
    private var reachedEnd = false
    private var switchedTo: String?
    private var arrowMark: ScrollAreaMark?
    private var coachMark: ScrollAreaMark?
    /// One picture of the page. A page too long for one picture is captured as several parts, each
    /// beginning at the first row below the part before it.
    private struct Part {
        let page: CGImage
        let everything: CGImage
        let stillParts: [String]
        var did: String?
        /// At the limit, the first rows of the next part (the page only, everything), for the preview.
        var upcoming: (page: CGImage?, everything: CGImage?) = (nil, nil)
    }
    private var parts: [Part] = []
    private var shown = 0
    /// Where the next part begins, while the last part ended at the limit and the page goes on.
    private var continuation: ScrollStitcher.Continuation?
    /// The way the part being captured goes on from the part before it: down, unless the page was being
    /// scrolled sideways, or up or to the left by hand, when the picture filled.
    private var goesOn: (sideways: Bool, backward: Bool) = (false, false)
    /// "Scrolling up by itself…", "Scroll the page up now.": a later part names the way it goes on.
    private var way: String {
        guard !parts.isEmpty, mode != .both else { return mode.way }
        return goesOn.sideways ? (goesOn.backward ? "left" : "right") : (goesOn.backward ? "up" : "down")
    }
    /// Start Over was pressed since the last view was kept (for the replay of kept views).
    private var startedOver = false
    /// What the panel says after a later part: canceled, or nothing was below.
    private enum After { case none, canceled(Int), nothingBelow(Int) }
    private var after = After.none
    /// The number of the part being captured.
    private var partNumber: Int { parts.count + 1 }
    private var ending = Ending.stopped
    /// Round 120.2: which of the result's main buttons is gold; reset each time a result opens.
    private var gold: Int?
    private static let everythingKey = "RichGlanceScrollingPictureShowsEverything"

    private(set) var result: CGImage?
    var reviewWindow: NSWindow? { result == nil ? nil : resultPanel }
    /// Copy, edit and save act on the part shown and leave the panel open while there is more than one
    /// part or the page still goes on.
    var keepsOpen: Bool { parts.count > 1 || continuation != nil }
    /// "part 2", for the save panel's proposed name; nil for a page in one picture.
    var partName: String? { keepsOpen ? "part \(shown + 1)" : nil }
    var opensEditor = false
    var copy: (() -> Void)?
    var edit: (() -> Void)?
    var save: (() -> Void)?
    /// Done in the result: leave with nothing more to say.
    var cancel: (() -> Void)?
    /// Cancel while capturing: leave with "Scrolling capture canceled. Nothing was copied or saved."
    var canceled: (() -> Void)?
    var retry: (() -> Void)?

    init(mode: Mode, source: NSRunningApplication, anchor: CGPoint, displayID: CGDirectDisplayID,
         displaySize: CGSize, crop: CGRect, region: CGRect, visible: CGRect, id: UUID) {
        self.mode = mode
        self.chosen = mode
        self.source = source
        self.anchor = anchor
        self.displayID = displayID
        self.displaySize = displaySize
        self.crop = crop
        self.region = region
        self.visible = visible
        self.id = id
        // Keep the rounded stroke and its antialiasing entirely outside the captured pixels.
        guide = NSWindow(contentRect: region.insetBy(dx: -6, dy: -6), styleMask: .borderless,
                         backing: .buffered, defer: false)
        guide.backgroundColor = .clear
        guide.isOpaque = false
        guide.hasShadow = false
        guide.ignoresMouseEvents = true
        guide.level = .floating
        guide.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        guide.isReleasedWhenClosed = false
        guide.contentView = ScrollGuide()
        // The bar: a floating surface that never takes the keyboard from the app being scrolled.
        panel = ScrollPanel(contentRect: CGRect(x: 0, y: 0, width: 640, height: 130),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Scrolling Capture"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        super.init()
        panel.delegate = self
        panel.cancel = { [weak self] in self?.cancelPressed() }
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.setAccessibilityElement(false)
        thumbnail.wantsLayer = true
        thumbnail.layer?.borderWidth = 1
        thumbnail.layer?.borderColor = NSColor.separatorColor.cgColor
        thumbnail.widthAnchor.constraint(equalToConstant: 72).isActive = true
        thumbnail.heightAnchor.constraint(equalToConstant: 84).isActive = true
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 16, weight: .bold)
        stopButton.isEnabled = false
        if mode != .manual, !Self.canPostScrollEvents { phase = .asking }
        renderBar()
    }

    func start() {
        // Preserve the user's starting point before preparing a hover-free first frame.
        pointerAtStart = CGEvent(source: nil)?.location
        installKeys()
        guide.orderFrontRegardless()
        panel.orderFrontRegardless()
        prepareManualBaseline()
        // The frame, the bar and any mark already on the area are never part of the picture.
        excludedWindows.formUnion([guide, panel].compactMap { CGWindowID(exactly: $0.windowNumber) })
        frames = Task { [weak self] in
            guard let self else { return }
            do {
                let first = excludedWindows
                let opened = try await ScrollFrameStream.open(displayID: displayID, size: displaySize,
                                                              crop: crop, excluding: first)
                guard recording, !Task.isCancelled else { await opened.stop(); return }
                stream = opened
                // A mark shown while the stream opened is left out before the first view is read.
                if excludedWindows != first { try? await opened.exclude(excludedWindows) }
                // The menu and capture overlay have just closed. Let the source finish repainting
                // before locking the baseline. The stream buffers the latest complete frame.
                try await Task.sleep(for: .milliseconds(180))
                // The bar has been on screen for a moment now: left out once more, by the app, so the first
                // view cannot hold it; the views composed until then are not used.
                excluding += 1
                try? await opened.exclude(excludedWindows)
                try? await Task.sleep(for: .milliseconds(150))
                excluding -= 1
                for try await frame in opened.images {
                    guard recording, !Task.isCancelled else { break }
                    // System Settings is in front while RichGlance waits for the switch: no switch.
                    if phase == .asking || phase == .waitingForAccess { continue }
                    // A view taken while a new mark is being left out of the stream can show it.
                    if excluding > 0 { continue }
                    if let front = NSWorkspace.shared.frontmostApplication, front != source {
                        // Activating the source can take longer than opening the stream.
                        if front == .current, firstFrameMS == nil { continue }
                        switchedTo = front.localizedName
                        stop(.sourceChanged)
                        break
                    }
                    if scrollingByItself {
                        latestAutomaticFrame = frame
                    } else if firstFrameMS == nil, manualPointerMonitor != nil {
                        guard let first = try await readManualBaseline() else { continue }
                        _ = await verify(first)
                    } else if firstFrameMS == nil, let parked = parkPointerOutsideCapture() {
                        // The capture overlay or an app switch can leave a browser's stale hover
                        // on the page. Wait until the source is in front to clear it.
                        defer { restoreParkedPointer(parked) }
                        try await Task.sleep(for: .milliseconds(160))
                        guard recording, !Task.isCancelled, NSWorkspace.shared.frontmostApplication == source else { continue }
                        let first = try? await ScrollFrameStream.snapshot(displayID: displayID, size: displaySize, crop: crop,
                                                                         excluding: excludedWindows)
                        guard recording, !Task.isCancelled else { return }
                        _ = await verify(first ?? frame)
                    } else {
                        _ = await verify(frame)
                    }
                }
            } catch {
                if recording { stop(.streamInterrupted) }
            }
        }
        waitForFirstFrame()
    }

    private func waitForFirstFrame() {
        deadline?.cancel()
        guard firstFrameMS == nil, phase == .running, manualPointerMonitor == nil else { return }
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, firstFrameMS == nil, phase == .running else { return }
            stop(.noFrame)
        }
    }

    func appActivated(_ app: NSRunningApplication) {
        // System Settings comes forward while RichGlance asks for access; that is no switch.
        if phase == .waitingForAccess { return }
        if recording, app != source, app != .current || firstFrameMS != nil {
            switchedTo = app.localizedName
            stop(.sourceChanged)
        }
    }

    func close() {
        liveKeys = nil
        recording = false
        endManualBaseline()
        restorePointer()
        automatic?.cancel()
        frames?.cancel()
        deadline?.cancel()
        completing?.cancel()
        accessWatch?.cancel()
        if let stream { Task { await stream.stop() } }
        stream = nil
        closeMarks()
        panel.delegate = nil
        panel.close()
        resultPanel?.key = nil
        resultPanel?.close()
        resultPanel = nil
        guide.close()
        report(.cancelled)
    }

    private func installKeys() {
        // The keys before these are given up first: macOS refuses a key the app already holds, and
        // letting the old ones go afterwards would leave Return and Esc with nobody (review
        // rv-20261130T222435Z-258ba650-fa78 #2: dead after Scroll It Myself).
        liveKeys = nil
        // System Settings owns the keyboard while showing the authorization sheet.
        guard phase != .waitingForAccess else { return }
        var more: [Int: () -> Void] = [:]
        // A later part has no Start Over: starting it again would lose where the part before ended.
        if phase == .running, mode == .manual, parts.isEmpty { more[kVK_ANSI_R] = { [weak self] in self?.startOverPressed() } }
        if phase == .asking {
            more[kVK_ANSI_M] = { [weak self] in self?.scrollMyselfPressed() }
            let move = { [weak self] in
                guard let self, phase == .asking else { return }
                askGold = 1 - askGold
                renderBar()
            }
            for code in [kVK_LeftArrow, kVK_RightArrow, kVK_Space] { more[code] = move }
        }
        liveKeys = LiveCaptureKeys(escape: { [weak self] in self?.cancelPressed() }, stop: { [weak self] in
            guard let self else { return }
            switch phase {
            case .asking: if askGold == 0 { openSettingsPressed() } else { scrollMyselfPressed() }
            case .running where stopButton.isEnabled: stopPressed()
            default: break
            }
        }, more: more)
    }

    private func verify(_ frame: CGImage, resampling: Bool = false, expected: (dx: Int, dy: Int)? = nil) async -> ScrollStitcher.Update {
        let pointer = pointerRows() ?? automaticHoverRows(after: expected)
        let progress = await assembler.append(frame, resampling: resampling, expected: expected, pointer: pointer,
                                              placing: !scrollingByItself)
        keepForTesting(frame, progress.update, expected: expected, pointer: pointer, placing: !scrollingByItself,
                       resampling: resampling)
        if recording, !Task.isCancelled { await updateProgress(progress) }
        return progress.update
    }

    private var keptForTesting = 0

    /// The rows of the view within 130 points of the pointer, when it is over the selected area: a row,
    /// a link or a picture under it can light up. By hand they are left out of placing a view; while it
    /// scrolls by itself (the pointer at the area's edge, over the scroll bar or a margin) every row
    /// places it. Either way they reach the picture only where no other view shows them.
    private func pointerRows() -> Range<Int>? {
        let mouse = NSEvent.mouseLocation
        guard region.contains(mouse) else { return nil }
        let scale = crop.height / max(1, region.height)
        let row = Int(((region.maxY - mouse.y) * scale).rounded())
        let reach = Int((130 * scale).rounded())
        return (row - reach)..<(row + reach)
    }

    private func automaticHoverRows(after step: (dx: Int, dy: Int)?) -> Range<Int>? {
        // The browser can paint a highlight at the wheel target or leave it on the row
        // that just moved past it. Give the clean pixels already captured there priority.
        guard scrollingByItself, accepted > 1, let step else { return nil }
        let center = Int(crop.height / 2)
        let projected = center - step.dy
        let reach = Int((130 * crop.height / max(1, region.height)).rounded())
        return (min(projected, center) - reach)..<(max(projected, center) + reach)
    }

    /// A debug build keeps every view the stitcher is given, with what the stitcher made of it, in the
    /// folder the RichGlanceScrollingFramesForTesting default names, so a capture in the test VM can be
    /// replayed through the stitcher on the host. A release build never does.
    private func keepForTesting(_ frame: CGImage, _ update: ScrollStitcher.Update,
                                expected: (dx: Int, dy: Int)? = nil, pointer: Range<Int>? = nil,
                                placing: Bool = true, resampling: Bool = false, final: Bool = false) {
        #if DEBUG
        guard let folder = UserDefaults.standard.string(forKey: "RichGlanceScrollingFramesForTesting"), !folder.isEmpty else { return }
        keptForTesting += 1
        // The name carries everything the stitcher was given, for glance-scroll-replay.swift: the step sent
        // (s<dx>,<dy>), the rows under the pointer (p<from>_<to>), and -auto (scrolling by itself: the pointer's
        // rows place the view too), -again (resampling), -final and -over (Start Over came before it).
        let sent = expected.map { "-s\($0.dx),\($0.dy)" } ?? ""
        let rows = pointer.map { "-p\($0.lowerBound)_\($0.upperBound)" } ?? ""
        // -over: Start Over was pressed before this view, which begins the picture again.
        let flags = (placing ? "" : "-auto") + (resampling ? "-again" : "") + (final ? "-final" : "") + (startedOver ? "-over" : "")
        startedOver = false
        let url = URL(fileURLWithPath: folder).appendingPathComponent(String(format: "%04d-part%d-%@%@%@%@.png", keptForTesting, partNumber, "\(update)", sent, rows, flags))
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        if let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, frame, nil)
            CGImageDestinationFinalize(destination)
        }
        #endif
    }

    private func updateProgress(_ progress: ScrollAssembly.Progress) async {
        received += 1
        movingShare = progress.moving ?? movingShare
        // A frame arrived: the screen can be read.
        deadline?.cancel()
        // The first view placed starts the capture. A later part's first view is placed against the
        // view the part before ended on, so it can come as unchanged or moved.
        if firstFrameMS == nil, progress.update == .initial || progress.update == .unchanged || progress.update.isMove {
            accepted += 1
            firstFrameMS = RichFilesDiagnostics.milliseconds(since: started)
            stopButton.isEnabled = true
            if mode != .manual, phase == .running { startAutomatic() }
            if case .moved(_, let dy) = progress.update, dy != 0 { lastMoveDown = dy > 0 }
        } else {
            switch progress.update {
            case .moved(_, let dy):
                accepted += 1
                if dy != 0 { lastMoveDown = dy > 0 }
                if tooFast { tooFast = false }
            default: break
            }
        }
        switch progress.update {
        case .initial, .moved, .unchanged:
            break
        case .unmatched, .conflict:
            // By hand, a jump of more than the view cannot be placed. Nothing is lost: scrolling
            // back to where it was picks the capture up again.
            if !scrollingByItself, accepted > 1 || mode == .manual || fellBack { tooFast = true }
        case .limit:
            stop(.sizeLimit)
            return
        }
        sizeLabel.stringValue = "\(Int(progress.size.width)) × \(Int(progress.size.height)) px"
        renderBar()
        let now = ProcessInfo.processInfo.systemUptime
        if progress.update != .unchanged, now - lastPreview > 0.35 {
            lastPreview = now
            let preview = await assembler.preview()
            if recording, let preview { thumbnail.image = NSImage(cgImage: preview, size: .zero) }
        }
    }

    private func startAutomatic() {
        scrollingByItself = true
        renderBar()
        automatic = Task { [weak self] in
            // The moving arrow has just shown on the area: no step is read until it is left out.
            await self?.marksExcluded()
            await self?.driveScroll()
        }
    }

    // MARK: - The bar

    /// "Part 2 · " before the bar's first line in a later part.
    private var partPrefix: String { parts.isEmpty ? "" : "Part \(partNumber) · " }

    private func renderBar() {
        // The words, the picture and the buttons are kept from one state to the next: take them out
        // of the old bar before they go into the new one.
        for view in [head, sub, sizeLabel, thumbnail, stopButton, startOverButton, cancelButton] as [NSView] {
            view.removeFromSuperview()
        }
        var buttons: [NSView] = []
        switch phase {
        case .asking:
            // Round 120.2: ← → and Space move the gold between the two ways; Return runs the gold one.
            head.stringValue = "Allow RichGlance to scroll for you"
            sub.stringValue = askGold == 0
                ? "macOS asks for this once. Return opens its list; turn on RichGlance there and scrolling starts by itself."
                : "Return lets you scroll the page yourself. macOS does not have to allow anything for that."
            let settings = ScrollKeyButton("Open System Settings", key: "", primary: askGold == 0, target: self, action: #selector(openSettingsPressed))
            let myself = ScrollKeyButton("Scroll It Myself", key: "M", primary: askGold == 1, target: self, action: #selector(scrollMyselfPressed))
            settings.showsReturn = askGold == 0
            myself.showsReturn = askGold == 1
            buttons = [settings, myself, cancelButton]
        case .waitingForAccess:
            head.stringValue = "Waiting for the RichGlance switch in System Settings…"
            sub.stringValue = "Scrolling starts by itself as soon as it is on."
            buttons = [ScrollKeyButton("Scroll It Myself", key: "M", target: self, action: #selector(scrollMyselfPressed)), cancelButton]
        case .failed:
            head.stringValue = "RichGlance could not read the screen just now."
            sub.stringValue = "Nothing was captured. Try Again starts the same capture on the same area."
            buttons = [ScrollKeyButton("Try Again", key: "↩", primary: true, target: self, action: #selector(tryAgainPressed)),
                       ScrollKeyButton("Close", key: "esc", target: self, action: #selector(closePressed))]
        case .putting:
            head.stringValue = "Putting the picture together…"
            sub.stringValue = ""
            buttons = [cancelButton]
        case .running:
            // A later part says which part it is and that it carries on from the part before.
            let carriesOn = "It carries on from exactly where part \(partNumber - 1) ended."
            if manualPointerMonitor != nil {
                head.stringValue = "Move the pointer to the browser toolbar"
                sub.stringValue = "Then scroll when the capture is ready."
            } else if scrollingByItself || (!tooFast && accepted <= 1 && !fellBack && mode != .manual) {
                head.stringValue = partPrefix + "Scrolling \(way) by itself…"
                sub.stringValue = parts.isEmpty ? "Hands off. It ends by itself at the end of the page." : "Hands off. " + carriesOn
            } else if tooFast {
                head.stringValue = "Too fast. Scroll back \(lastMoveDown ? "up" : "down") a little."
                sub.stringValue = "When this line says Capturing again, carry on."
            } else if accepted > 1 {
                head.stringValue = partPrefix + "Capturing as you scroll…"
                sub.stringValue = "Keep a steady pace. Press Stop when you have it all."
            } else if fellBack {
                head.stringValue = "This did not scroll \(chosen.way) by itself."
                sub.stringValue = "Scroll it yourself now, in any direction. Stop finishes the picture."
            } else if !parts.isEmpty {
                head.stringValue = partPrefix + "Scroll the page \(way) now."
                sub.stringValue = carriesOn
            } else {
                head.stringValue = "Scroll the page now."
                sub.stringValue = "Everything that passes through the gold frame goes into the picture."
            }
            cancelButton.title = parts.isEmpty ? "Cancel" : "Cancel Part \(partNumber)"
            cancelButton.setAccessibilityLabel(cancelButton.title)
            // There is no Start Over in a later part.
            buttons = mode == .manual && parts.isEmpty ? [stopButton, startOverButton, cancelButton] : [stopButton, cancelButton]
        }
        (guide.contentView as? ScrollGuide)?.dashed = tooFast
        updateMarks()
        let titleRow = NSStackView(views: [head, NSView(), sizeLabel])
        titleRow.distribution = .fill
        head.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        sub.preferredMaxLayoutWidth = 520
        sub.lineBreakMode = .byWordWrapping
        sub.maximumNumberOfLines = 2
        let buttonRow = NSStackView(views: buttons)
        buttonRow.spacing = 8
        var lines: [NSView] = sub.stringValue.isEmpty ? [titleRow] : [titleRow, sub]
        if phase == .asking { lines.append(GoldKeysLine()) }
        let text = NSStackView(views: lines + [buttonRow])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 6
        titleRow.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        let showsPicture = phase == .running || phase == .putting
        let row = NSStackView(views: showsPicture ? [thumbnail, text] : [text])
        row.alignment = .top
        row.spacing = 14
        row.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 16)
        let surface = ScrollSurface()
        row.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
                                     row.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
                                     row.topAnchor.constraint(equalTo: surface.topAnchor),
                                     row.bottomAnchor.constraint(equalTo: surface.bottomAnchor)])
        panel.contentView = surface
        var size = surface.fittingSize
        size.width = max(size.width, 560)
        panel.setContentSize(size)
        placeBar()
    }

    /// Centered under the area, 16 pt away; then above; then beside; last inside the area along its
    /// bottom, where it is left out of the picture.
    private func placeBar() {
        let size = panel.frame.size
        let x = min(max(visible.minX + 12, region.midX - size.width / 2), visible.maxX - size.width - 12)
        let y = min(max(visible.minY + 12, region.midY - size.height / 2), visible.maxY - size.height - 12)
        let choices = [
            CGPoint(x: x, y: region.minY - size.height - 16),
            CGPoint(x: x, y: region.maxY + 16),
            CGPoint(x: region.minX - size.width - 16, y: y),
            CGPoint(x: region.maxX + 16, y: y)
        ]
        let position = choices.first { visible.insetBy(dx: 8, dy: 8).contains(CGRect(origin: $0, size: size)) }
        panel.setFrameOrigin(position ?? CGPoint(x: x, y: max(visible.minY + 12, region.minY + 16)))
    }

    /// The moving arrow while it scrolls by itself; "Scroll the page now" while the user has to act.
    private func updateMarks() {
        let going = phase == .running && scrollingByItself
        if going, arrowMark == nil {
            var (dx, dy): (CGFloat, CGFloat) = switch mode { case .right: (1, 0); case .both: (1, -1); default: (0, -1) }
            if goesOn.backward, mode != .both { (dx, dy) = (-dx, -dy) }
            arrowMark = ScrollAreaMark(.arrow(dx: dx, dy: dy), in: region)
            arrowMark?.show()
            excludeMark(arrowMark)
        } else if !going, let mark = arrowMark {
            mark.close()
            arrowMark = nil
        }
        let mustScroll = phase == .running && manualPointerMonitor == nil && !scrollingByItself &&
            (mode == .manual || fellBack) && (accepted <= 1 || tooFast)
        let words = tooFast ? "Too fast. Scroll back \(lastMoveDown ? "up" : "down") a little."
            : parts.isEmpty ? "Scroll the page now" : "Scroll \(way) now for part \(partNumber)"
        if mustScroll, coachMark?.window.title != words {
            coachMark?.close()
            coachMark = ScrollAreaMark(.coach(words), in: region)
            coachMark?.window.title = words
            coachMark?.show()
            excludeMark(coachMark)
        } else if !mustScroll, let mark = coachMark {
            mark.close()
            coachMark = nil
        }
    }

    /// A mark on the area is never part of the picture: the live stream leaves it out from the moment it
    /// shows, and the views taken until the stream has done so are not used.
    private func excludeMark(_ mark: ScrollAreaMark?) {
        guard let mark, let id = CGWindowID(exactly: mark.window.windowNumber) else { return }
        excludedWindows.insert(id)
        guard let stream else { return }
        let windows = excludedWindows
        let previous = exclusion
        excluding += 1
        exclusion = Task { [weak self] in
            await previous?.value
            try? await stream.exclude(windows)
            // The view being composed when the filter changed can still show the mark.
            try? await Task.sleep(for: .milliseconds(150))
            self?.excluding -= 1
        }
    }

    /// Waits until every mark shown so far is left out of the live views.
    private func marksExcluded() async { await exclusion?.value }

    private func closeMarks() {
        arrowMark?.close()
        arrowMark = nil
        coachMark?.close()
        coachMark = nil
    }

    // MARK: - Automatic scrolling

    private func driveScroll() async {
        var horizontal = mode == .right || (mode == .both && sweepRightEdge == nil)
        let scale = Double(crop.width / max(1, region.width))
        // A later part goes on the way the capture was going: up (or left) after scrolling that way by hand.
        let onward: Int32 = goesOn.backward && mode != .both ? 1 : -1
        var direction = onward
        var inactive = 0
        // A step the next view could not be placed after is undone and the steps get shorter.
        var stepScale = 1.0
        var lost = 0
        let until = ContinuousClock.now + .seconds(120)
        while recording, !Task.isCancelled, ContinuousClock.now < until {
            if source.isTerminated || NSWorkspace.shared.frontmostApplication != source {
                switchedTo = NSWorkspace.shared.frontmostApplication?.localizedName
                stop(.sourceChanged)
                return
            }
            if pointerNearBar() {
                // The user is reaching for Stop or Cancel: wait, never pull the pointer back.
                try? await Task.sleep(for: .milliseconds(120))
                continue
            }
            let before = accepted
            let dimension = horizontal ? region.width : region.height
            let share = movingShare.map { Double(horizontal ? $0.width : $0.height) }
            var step = max(4, (ScrollStitcher.automaticStep(along: Double(dimension), moving: share) * stepScale).rounded())
            if mode == .both, horizontal, let sweepRightEdge {
                let remaining = direction > 0 ? sweepColumn : sweepRightEdge - sweepColumn
                if remaining <= 0 {
                    horizontal = false
                    direction = -1
                    (inactive, lost, stepScale) = (0, 0, 1)
                    continue
                }
                step = min(step, max(1, (Double(remaining) / scale).rounded(.down)))
            }
            let delta = direction * Int32(step)
            guard Self.canPostScrollEvents,
                  let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                      wheel1: horizontal ? 0 : delta, wheel2: horizontal ? delta : 0, wheel3: 0) else {
                // Access was taken away while it scrolled: ask on the bar, keep what was captured.
                scrollingByItself = false
                phase = .asking
                installKeys()
                renderBar()
                return
            }
            latestAutomaticFrame = nil
            await pointAtSelection()
            guard recording, !Task.isCancelled else { return }
            event.location = restingPoint
            event.post(tap: .cghidEventTap)
            // The move this step should make, in pixels, for a page whose rows repeat.
            let pixels = Int((Double(-delta) * scale).rounded())
            let sent = horizontal ? (dx: pixels, dy: 0) : (dx: 0, dy: pixels)
            // The wheel goes to the selected pane. Sample after the mouse leaves the page,
            // so browser hover outlines never become part of the stitched content.
            try? await Task.sleep(for: .milliseconds(65))
            guard recording, !Task.isCancelled else { return }
            parkAfterWheel()
            latestAutomaticFrame = nil
            try? await Task.sleep(for: .milliseconds(135))
            guard recording, !Task.isCancelled else { return }
            // Take one more sample before giving up on a wheel step whose first paint has no
            // reliable placement.
            let sampled: CGImage?
            if let latestAutomaticFrame {
                sampled = latestAutomaticFrame
            } else {
                sampled = try? await ScrollFrameStream.snapshot(displayID: displayID, size: displaySize, crop: crop,
                                                                excluding: excludedWindows)
            }
            if let frame = sampled, recording, !Task.isCancelled {
                latestAutomaticFrame = nil
                var update = await verify(frame, resampling: true, expected: sent)
                if update == .unmatched {
                    try? await Task.sleep(for: .milliseconds(240))
                    guard recording, !Task.isCancelled else { return }
                    let settled = latestAutomaticFrame ?? frame
                    latestAutomaticFrame = nil
                    update = await verify(settled, expected: sent)
                }
                guard recording, !Task.isCancelled else { return }
                if case .moved(let dx, _) = update { sweepColumn += dx }
                if update == .unmatched || update == .conflict {
                    // Scroll back to where the last view was placed and go on in shorter steps.
                    lost += 1
                    guard lost < 4 else { stop(.lostOverlap); return }
                    stepScale = max(0.125, stepScale / 2)
                    if let back = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                          wheel1: horizontal ? 0 : -delta, wheel2: horizontal ? -delta : 0, wheel3: 0) {
                        await pointAtSelection()
                        guard recording, !Task.isCancelled else { return }
                        back.location = restingPoint
                        back.post(tap: .cghidEventTap)
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                    latestAutomaticFrame = nil
                    continue
                }
                lost = 0
            }
            if accepted == before {
                inactive += 1
                guard inactive == 2 else { continue }
                // Silence from the live stream does not establish a scroll boundary. Its last
                // paint may still be queued. Verify a fresh view before switching axes or ending.
                guard let update = await confirmBoundary(expected: sent) else {
                    if recording { stop(.finalFrameUnavailable) }
                    return
                }
                guard recording, !Task.isCancelled else { return }
                if case .moved(let dx, _) = update { sweepColumn += dx }
                if update == .unchanged {
                    if mode == .both, horizontal {
                        if sweepRightEdge == nil { sweepRightEdge = sweepColumn }
                        horizontal = false
                        direction = -1
                        (inactive, lost, stepScale) = (0, 0, 1)
                        continue
                    }
                    if accepted <= 1, !tryEdge {
                        tryEdge = true
                        (inactive, lost, stepScale) = (0, 0, 1)
                        sweepColumn = 0
                        sweepRightEdge = nil
                        horizontal = mode != .down
                        direction = onward
                        continue
                    }
                    if accepted <= 1, !parts.isEmpty {
                        // A later part that cannot scroll on: the page ended where the part before ended.
                        reachedEnd = true
                        stop(captureLastFrame: panel.frame.intersects(region))
                        return
                    }
                    if accepted <= 1 {
                        // Nothing scrolled by itself (the page is at its end, does not scroll this way,
                        // or ignores the wheel). The same capture goes on with what the user scrolls.
                        scrollingByItself = false
                        fellBack = true
                        latestAutomaticFrame = nil
                        restorePointer()
                        renderBar()
                        return
                    }
                    reachedEnd = true
                    // This sample already verified the end. A panel overlapping the crop needs
                    // one more check with the controls hidden to guard against compositor leakage.
                    stop(captureLastFrame: panel.frame.intersects(region))
                    return
                }
                if accepted == before {
                    inactive = 0
                    continue
                }
            }
            inactive = 0
            if mode == .both, !horizontal, let sweepRightEdge, sweepRightEdge > 0 {
                horizontal = true
                // Once the first sweep establishes the right edge, every band covers the same
                // columns, even when the sheet can scroll to the left of the start.
                direction = sweepColumn > 0 ? 1 : -1
            }
        }
        if recording, !Task.isCancelled { stop(.timeLimit) }
    }

    /// Whether the pointer is on the bar or on its way there from the area.
    private func pointerNearBar() -> Bool {
        // Where automatic scrolling itself rests the pointer is never the user reaching for the bar.
        if let now = CGEvent(source: nil)?.location {
            if near(now, restingPoint) || near(now, parkingPoint) { return false }
            if let start = pointerAtStart, near(now, start) { return false }
        }
        let mouse = NSEvent.mouseLocation
        return panel.isVisible && panel.frame.insetBy(dx: -24, dy: -24).union(panel.frame.insetBy(dx: -60, dy: -60)
            .intersection(region.insetBy(dx: -60, dy: -60))).contains(mouse)
    }

    // macOS gives the wheel to the view under the pointer. Start with the pane the user selected.
    private var restingPoint: CGPoint {
        tryEdge ? CGPoint(x: anchor.x + max(0, region.width / 2 - 10), y: anchor.y) : anchor
    }

    private var parkingPoint: CGPoint {
        let display = CGDisplayBounds(displayID)
        let top = display.minY + 12
        let bottom = display.maxY - 12
        let y = top < anchor.y - region.height / 2 ? top : bottom
        return CGPoint(x: min(max(anchor.x, display.minX + 12), display.maxX - 12), y: y)
    }

    private func near(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) < 2 && abs(a.y - b.y) < 2
    }

    private func prepareManualBaseline() {
        guard mode == .manual, firstFrameMS == nil, manualPointerMonitor == nil, !Self.canPostScrollEvents,
              let bundleID = source.bundleIdentifier,
              bundleID == "com.google.Chrome" || bundleID.hasPrefix("com.google.Chrome.") else { return }
        // Chrome can keep a page hover from before the selection overlay opened. Without permission
        // to post a move, wait for a real mouse move to the toolbar before reading any page pixels.
        manualPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.manualPointerMonitor != nil,
                      NSWorkspace.shared.frontmostApplication == self.source else { return }
                self.manualPointerCleared = self.outsideManualPage()
            }
        }
        renderBar()
    }

    private func outsideManualPage() -> Bool {
        let mouse = NSEvent.mouseLocation
        guard let point = CGEvent(source: nil)?.location else { return false }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]
        let window = windows?.lazy.compactMap { info -> CGRect? in
            guard info[kCGWindowOwnerPID as String] as? pid_t == self.source.processIdentifier,
                  info[kCGWindowLayer as String] as? Int == 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }.first { $0.contains(anchor) }
        // A move above the page or outside its window sends Chrome a mouse exit. A move to
        // another link just beside a narrow selection can light part of that link in the selection.
        guard let window else { return mouse.y >= region.maxY }
        return !window.contains(point) || point.y < window.minY + 60
    }

    private func readManualBaseline() async throws -> CGImage? {
        while recording, manualPointerMonitor != nil {
            try await Task.sleep(for: .milliseconds(40))
            guard manualPointerCleared else { continue }
            try await Task.sleep(for: .milliseconds(160))
            guard recording, manualPointerCleared, NSWorkspace.shared.frontmostApplication == source,
                  outsideManualPage() else { continue }
            let frame = try await ScrollFrameStream.snapshot(displayID: displayID, size: displaySize, crop: crop,
                                                              excluding: excludedWindows)
            guard recording, !Task.isCancelled, NSWorkspace.shared.frontmostApplication == source,
                  outsideManualPage() else { continue }
            endManualBaseline()
            return frame
        }
        return nil
    }

    private func endManualBaseline() {
        if let manualPointerMonitor { NSEvent.removeMonitor(manualPointerMonitor) }
        manualPointerMonitor = nil
        manualPointerCleared = false
    }

    private func parkPointerOutsideCapture() -> CGPoint? {
        guard phase == .running, NSWorkspace.shared.frontmostApplication == source,
              Self.canPostScrollEvents, let from = CGEvent(source: nil)?.location else { return nil }
        postMouseMove(to: parkingPoint)
        return from
    }

    private func restoreParkedPointer(_ from: CGPoint?) {
        guard let from, let now = CGEvent(source: nil)?.location, near(now, parkingPoint) else { return }
        postMouseMove(to: from)
    }

    private func parkAfterWheel() {
        guard let now = CGEvent(source: nil)?.location, near(now, restingPoint) else { return }
        postMouseMove(to: parkingPoint)
    }

    private func postMouseMove(to point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point,
                mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    private func pointAtSelection() async {
        let display = CGDisplayBounds(displayID)
        let pointer = CGEvent(source: nil)?.location ?? .zero
        let rest = restingPoint
        guard !near(pointer, rest), display.contains(rest) else { return }
        if pointerBefore == nil { pointerBefore = pointer }
        postMouseMove(to: rest)
        try? await Task.sleep(for: .milliseconds(40))
    }

    /// Put the pointer back where it was before automatic scrolling, unless the user moved it since.
    private func restorePointer() {
        guard let before = pointerBefore else { return }
        pointerBefore = nil
        let rest = restingPoint
        guard let now = CGEvent(source: nil)?.location, near(now, rest) || near(now, parkingPoint) else { return }
        postMouseMove(to: before)
    }

    private func confirmBoundary(expected: (dx: Int, dy: Int)) async -> ScrollStitcher.Update? {
        for attempt in 0...1 {
            guard let image = try? await ScrollFrameStream.snapshot(
                displayID: displayID, size: displaySize, crop: crop, excluding: excludedWindows),
                recording, !Task.isCancelled else { return nil }
            let update = await verify(image, resampling: attempt == 0, expected: expected)
            if attempt == 1 || (update != .unmatched && update != .conflict) { return update }
        }
        return nil
    }

    // MARK: - The bar's buttons

    @objc private func stopPressed() { stop(captureLastFrame: true) }

    @objc private func cancelPressed() {
        guard recording || completing != nil else { cancel?(); return }
        recording = false
        liveKeys = nil
        endManualBaseline()
        restorePointer()
        automatic?.cancel()
        frames?.cancel()
        deadline?.cancel()
        accessWatch?.cancel()
        completing?.cancel()
        completing = nil
        if let stream { Task { await stream.stop() } }
        stream = nil
        closeMarks()
        report(.cancelled)
        if !parts.isEmpty {
            // Cancel Part 2 throws away part 2 only: the parts before it are still here.
            after = .canceled(partNumber)
            ending = .stopped
            gold = nil
            showResult()
            return
        }
        (canceled ?? cancel)?()
    }

    // MARK: - Parts

    /// Continue with Auto Scroll (Return) or Continue Manually (M): the next part starts at once on the
    /// same area, from exactly where the part before ended.
    @objc private func continueAutoPressed() { continueCapture(manually: false) }
    @objc private func continueManuallyPressed() { continueCapture(manually: true) }

    private func continueCapture(manually: Bool) {
        guard let next = continuation, !recording, completing == nil else { return }
        continuation = nil
        after = .none
        gold = nil
        shown = parts.count - 1
        resultPanel?.orderOut(nil)
        result = nil
        // Auto scroll goes the way the capture was going: down after a manual capture, or the way the
        // page was being scrolled by hand when the picture filled.
        let sweep = mode == .both && sweepRightEdge != nil && !fellBack && !next.sideways && !next.backward
        mode = manually ? .manual : sweep ? .both : next.sideways ? .right : .down
        if !sweep { tryEdge = false }
        goesOn = (next.sideways, next.backward)
        assembler = ScrollAssembly(continuing: next)
        accepted = 0
        received = 0
        movingShare = nil
        firstFrameMS = nil
        lastPreview = 0
        fellBack = false
        tooFast = false
        reachedEnd = false
        switchedTo = nil
        scrollingByItself = false
        reported = false
        ending = .stopped
        excludedWindows = []
        thumbnail.image = nil
        sizeLabel.stringValue = ""
        stopButton.isEnabled = false
        phase = mode != .manual && !Self.canPostScrollEvents ? .asking : .running
        recording = true
        renderBar()
        if NSWorkspace.shared.frontmostApplication != source {
            if #available(macOS 14.0, *) { _ = source.activate(from: .current, options: []) }
            else { _ = source.activate(options: []) }
        }
        start()
    }

    /// Showing: Part 1 · Part 2 (click, or press 1 or 2).
    private func show(part index: Int) {
        guard parts.indices.contains(index), index != shown else { return }
        shown = index
        showResult()
    }

    /// Copy, edit or save took the part shown; the panel stays open and says so.
    func didOutput(_ what: String) {
        guard keepsOpen, parts.indices.contains(shown) else { return }
        parts[shown].did = what
        showResult()
    }

    /// Start Over (R): throw the picture away and start again from what is on screen now.
    @objc private func startOverPressed() {
        guard recording, phase == .running, mode == .manual || fellBack, parts.isEmpty else { return }
        assembler = ScrollAssembly()
        startedOver = true
        accepted = 0
        received = 0
        movingShare = nil
        tooFast = false
        firstFrameMS = nil
        thumbnail.image = nil
        sizeLabel.stringValue = ""
        prepareManualBaseline()
        waitForFirstFrame()
        renderBar()
    }

    private static var canPostScrollEvents: Bool {
        // The Accessibility switch can become trusted during this process. Quartz's
        // event preflight alone can keep the earlier denial until the next launch.
        AXIsProcessTrusted() || CGPreflightPostEventAccess()
    }

    @objc private func openSettingsPressed() {
        guard phase == .asking else { return }
        phase = .waitingForAccess
        deadline?.cancel()
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        installKeys()
        renderBar()
        // Checked once a second only while this question is on the bar.
        accessWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, recording, phase == .waitingForAccess else { return }
                if Self.canPostScrollEvents {
                    await resumeAfterPermissionPrompt()
                    return
                }
            }
        }
    }

    /// Scroll It Myself (M): manual capture starts at once.
    @objc private func scrollMyselfPressed() {
        guard phase == .asking || phase == .waitingForAccess else { return }
        accessWatch?.cancel()
        mode = .manual
        if phase == .waitingForAccess {
            accessWatch = Task { [weak self] in await self?.resumeAfterPermissionPrompt() }
        } else {
            phase = .running
            installKeys()
            prepareManualBaseline()
            waitForFirstFrame()
            renderBar()
        }
    }

    private func resumeAfterPermissionPrompt() async {
        let workspace = NSWorkspace.shared
        if let settings = workspace.frontmostApplication, settings.bundleIdentifier == "com.apple.systempreferences" {
            // Settings did not yield activation to RichGlance. Put it away after the grant so
            // it cannot obscure the selected window behind it.
            _ = settings.hide()
        }
        if workspace.frontmostApplication != source, let appURL = source.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.addsToRecentItems = false
            _ = try? await workspace.openApplication(at: appURL, configuration: configuration)
        }
        // Keep ignoring Settings frames until the original source is actually back.
        let until = ContinuousClock.now + .seconds(5)
        while NSWorkspace.shared.frontmostApplication != source {
            guard recording, !Task.isCancelled else { return }
            if ContinuousClock.now >= until { stop(.sourceChanged); return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard recording, !Task.isCancelled else { return }
        phase = .running
        installKeys()
        prepareManualBaseline()
        waitForFirstFrame()
        if mode != .manual, firstFrameMS != nil { startAutomatic() } else { renderBar() }
    }

    @objc private func tryAgainPressed() { retry?() }
    @objc private func closePressed() { cancel?() }
    @objc private func copyPressed() { copy?() }
    @objc private func editPressed() { edit?() }
    @objc private func savePressed() { save?() }
    @objc private func captureAgainPressed() { retry?() }
    @objc private func donePressed() { cancel?() }

    private typealias Failure = RichFilesDiagnostics.ScrollCaptureFailure

    private func stop(_ failure: Failure? = nil, captureLastFrame: Bool = false) {
        guard recording else { return }
        let stoppedByHand = failure == nil && captureLastFrame && !reachedEnd
        var lastViewLost = false
        recording = false
        liveKeys = nil
        endManualBaseline()
        automatic?.cancel()
        deadline?.cancel()
        frames?.cancel()
        accessWatch?.cancel()
        if !captureLastFrame { restorePointer() }
        let wasTooFast = tooFast
        let byItself = scrollingByItself || (chosen != .manual && !fellBack && mode != .manual)
        scrollingByItself = false
        tooFast = false
        closeMarks()
        stopButton.isEnabled = false
        let controlsCoverSelection = panel.frame.intersects(region)
        if controlsCoverSelection {
            guide.orderOut(nil)
            panel.orderOut(nil)
        } else {
            phase = .putting
            renderBar()
        }
        let closing = stream
        stream = nil
        completing = Task { [weak self] in
            guard let self else { return }
            if let closing { await closing.stop() }
            guard !Task.isCancelled else { return }
            var failure = failure
            if captureLastFrame {
                if NSWorkspace.shared.frontmostApplication != source {
                    switchedTo = NSWorkspace.shared.frontmostApplication?.localizedName
                    failure = .sourceChanged
                } else if let final = try? await ScrollFrameStream.snapshot(
                            displayID: displayID, size: displaySize, crop: crop,
                            excluding: controlsCoverSelection ? [] : excludedWindows),
                          NSWorkspace.shared.frontmostApplication == source {
                    // Read the current view again so coalesced or late delivery cannot hide a change.
                    guard !Task.isCancelled else { return }
                    let pointer = pointerRows()
                    let progress = await assembler.append(final, final: true, pointer: pointer)
                    keepForTesting(final, progress.update, pointer: pointer, final: true)
                    received += 1
                    if case .moved = progress.update { accepted += 1 }
                    if progress.update == .limit { failure = .sizeLimit }
                    if progress.update == .unmatched || progress.update == .conflict { lastViewLost = true }
                }
            }
            if failure == nil, await assembler.hasVisibleOverlayThumb,
               NSWorkspace.shared.frontmostApplication == source {
                // A transient scrollbar can still cover the last view when Stop is pressed.
                // Give it time to fade, then take only a repaint of that same viewport.
                try? await Task.sleep(for: .milliseconds(850))
                if !Task.isCancelled, NSWorkspace.shared.frontmostApplication == source,
                   let clean = try? await ScrollFrameStream.snapshot(
                    displayID: displayID, size: displaySize, crop: crop,
                    excluding: controlsCoverSelection ? [] : excludedWindows),
                   !Task.isCancelled, NSWorkspace.shared.frontmostApplication == source {
                    let pointer = pointerRows()
                    let update = await assembler.fillBehindOverlay(clean, pointer: pointer)
                    received += 1
                    if update == .unchanged { keepForTesting(clean, update, pointer: pointer, final: true) }
                }
            }
            restorePointer()
            let (image, detail) = await assembler.finish(stoppingFor: failure, requireComplete: mode != .manual)
            let (page, still) = await assembler.takePage()
            let next = await assembler.takeContinuation()
            let upcoming = await assembler.takeUpcoming()
            let nothingBelow = await assembler.endedWithNothingBelow
            guard !Task.isCancelled else { return }
            report(detail == nil ? .complete : .issues, failure: detail)
            completing = nil
            if nothingBelow, !parts.isEmpty {
                // The page ended exactly where the part before ended.
                after = .nothingBelow(partNumber - 1)
                ending = .end
                showResult()
                return
            }
            guard let image else {
                // The one message with no picture.
                phase = .failed
                guide.orderFront(nil)
                panel.orderFrontRegardless()
                renderBar()
                return
            }
            switch detail {
            case .noMotion?: ending = .nothing
            case .sourceChanged?: ending = .switched(switchedTo ?? "another app")
            case .sizeLimit?: ending = .limit
            case .timeLimit?: ending = .time
            case .lostOverlap?: ending = .tooFast
            default:
                // After scrolling by itself, a last view that could not be placed (the pointer went back
                // and another row lit up) takes nothing from the picture: it is the page down to there.
                if wasTooFast || (lastViewLost && !byItself) { ending = .tooFast }
                else if reachedEnd { ending = .end }
                else if byItself, stoppedByHand { ending = .stoppedAuto }
                else { ending = .stopped }
            }
            parts.append(Part(page: still.isEmpty ? image : page ?? image, everything: image, stillParts: still,
                              upcoming: detail == .sizeLimit ? upcoming : (nil, nil)))
            gold = nil
            shown = parts.count - 1
            // At the limit the page goes on: the panel offers the next part, from exactly here. Down and
            // Right that filled the picture on its first sweep to the right met a sheet wider than any
            // picture: a later part could not hold the rows below beside the columns before it, so none
            // is offered and the panel says so.
            let wide = mode == .both && next?.sideways == true
            if detail == .sizeLimit, wide { ending = .wide }
            continuation = detail == .sizeLimit && !wide ? next : nil
            after = .none
            showResult()
        }
    }

    func showError(_ message: String) { head.stringValue = message }

    // MARK: - The result

    private var sentences: (String, String) {
        let count = parts.count
        switch after {
        case .canceled(let part):
            return ("Part \(part) canceled. \(part == 2 ? "Part 1 is" : "Parts 1 to \(part - 1) are") still here.",
                    "Capture Again starts over on the same area.")
        case .nothingBelow(let part):
            return ("The page ended there. Nothing was \(goesOn.backward ? "above" : "below") part \(part).", "")
        case .none:
            break
        }
        if let continuation {
            // Scrolled up by hand until the picture filled: the rest of the page is above it.
            let beyond = !continuation.backward ? "below" : continuation.sideways ? "to the left of" : "above"
            return (count == 1 ? "This page is too long for one picture. This is part 1, and the page goes on \(beyond) it."
                    : "Part \(count) is full too, and the page still goes on \(beyond) it.", "")
        }
        if count > 1 {
            switch ending {
            case .end: return ("Captured to the \(goesOn.backward ? "top" : "end") of the page, in \(count) pictures.", "")
            case .stopped, .stoppedAuto: return ("Stopped. Part \(count) ends where you pressed Stop.", "")
            default: break
            }
        }
        switch ending {
        case .end: return ("Captured from where the page was to the end of the page.", "")
        case .stoppedAuto: return ("Stopped early. This is the page down to where you pressed Stop.", "")
        case .stopped: return ("Captured everything you scrolled through.", "")
        case .tooFast: return ("The picture ends where the scrolling got too fast to follow.", "Capture Again starts over on the same area.")
        case .switched(let app): return ("The capture ended when you switched to \(app). This is the page up to that point.",
                                         "Capture Again starts over on the same area.")
        case .wide: return ("This sheet is wider than the widest picture RichGlance can make. This is it up to there.",
                            "For the rest, start another scrolling capture from where the sheet is now.")
        case .limit: return ("This is the longest picture RichGlance can make. The page goes on below it.",
                             "For the rest, start another scrolling capture from where the page is now.")
        case .time: return ("Auto scroll ends after two minutes. This is the page up to that point.",
                            "For the rest, start another scrolling capture from where the page is now.")
        case .nothing: return ("Nothing scrolled, so this is the area as it is on screen.",
                               "If something here should have scrolled, choose Capture Again and drag the box on the page itself.")
        }
    }

    private func showResult() {
        guide.orderOut(nil)
        panel.orderOut(nil)
        guard parts.indices.contains(shown) else { cancel?(); return }
        let part = parts[shown]
        let everything = !part.stillParts.isEmpty && UserDefaults.standard.bool(forKey: Self.everythingKey)
        result = everything ? part.everything : part.page
        guard let image = result else { return }
        let multi = parts.count > 1
        let offer = continuation != nil
        let number = shown + 1
        let window = resultPanel ?? ScrollPanel(contentRect: CGRect(x: 0, y: 0, width: 900, height: 700),
                                                styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "Scrolling Capture"
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.backgroundColor = ScrollStyle.floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.cancel = { [weak self] in self?.donePressed() }
        window.performAction = { [weak self] key in
            guard let self else { return false }
            switch key {
            case "c": copyPressed()
            case "e": editPressed()
            case "a": captureAgainPressed()
            case "m" where continuation != nil: continueManuallyPressed()
            case let digit where (Int(digit) ?? 0) >= 1 && (Int(digit) ?? 0) <= parts.count:
                show(part: (Int(digit) ?? 1) - 1)
            default: return false
            }
            return true
        }
        resultPanel = window

        let width = min(1180, visible.width - 80)
        let height = min(860, visible.height - 80)
        let previewWidth = width - 40
        let (first, second) = sentences
        let headline = ScrollStyle.text(first, size: 18, weight: .semibold, wraps: true)
        headline.preferredMaxLayoutWidth = previewWidth
        let still = part.stillParts
        let list = still.count > 1 ? still.dropLast().joined(separator: ", ") + " and " + still[still.count - 1] : still.first ?? ""
        let explanation = second.isEmpty && !still.isEmpty
            ? "What stood still while the page scrolled (\(list)) is \(everything ? "in the picture once, where it was" : "left out")."
            : second
        var rows: [NSView] = [headline]

        // Round 120.1: at the maximum, right under the message, the block with the two ways on.
        var ring: [(button: ScrollKeyButton, saying: String)] = []
        if offer {
            let auto = ScrollKeyButton("Continue with Auto Scroll", key: "", target: self, action: #selector(continueAutoPressed))
            let manual = ScrollKeyButton("Continue Manually", key: "M", target: self, action: #selector(continueManuallyPressed))
            ring += [(auto, "Return scrolls on by itself for part \(parts.count + 1). M lets you scroll it yourself."),
                     (manual, "Return lets you scroll on yourself for part \(parts.count + 1).")]
            let block = ContinueBlock(part: parts.count, buttons: [auto, manual],
                                      arrow: continuation?.backward == true && continuation?.sideways == false ? "arrow.up" : "arrow.down")
            block.widthAnchor.constraint(equalToConstant: previewWidth).isActive = true
            rows.append(block)
        }

        if !explanation.isEmpty || !still.isEmpty {
            let line = ScrollStyle.text(explanation, wraps: true)
            line.preferredMaxLayoutWidth = still.isEmpty ? previewWidth : previewWidth - 520
            var items: [NSView] = [line]
            if !still.isEmpty {
                let picture = PictureShowsControl()
                picture.everything = everything
                picture.changed = { [weak self] all in
                    UserDefaults.standard.set(all, forKey: Self.everythingKey)
                    self?.showResult()
                }
                items += [NSView(), picture]
            }
            let row = NSStackView(views: items)
            row.alignment = .centerY
            row.widthAnchor.constraint(equalToConstant: previewWidth).isActive = true
            rows.append(row)
        }

        // More than one part: Showing: Part 1 · Part 2, each its own picture.
        if multi {
            var tabs: [NSView] = [ScrollStyle.text("Showing", weight: .medium, color: ScrollStyle.muted)]
            for (index, each) in parts.enumerated() {
                let label = "Part \(index + 1)" + (each.did.map { " · \($0) ✓" } ?? "")
                let tab = ScrollKeyButton(label, key: "\(index + 1)", primary: index == shown, target: self, action: #selector(partPressed(_:)))
                tab.tag = index
                tab.setAccessibilityValue(index == shown ? "shown" : "")
                tabs.append(tab)
            }
            let tabRow = NSStackView(views: tabs)
            tabRow.spacing = 6
            let say = ScrollStyle.text("Each part is its own picture. Copy, save or open one, then show the other.", wraps: true)
            say.preferredMaxLayoutWidth = max(240, previewWidth - tabRow.fittingSize.width - 24)
            let row = NSStackView(views: [tabRow, say])
            row.alignment = .centerY
            row.spacing = 12
            row.widthAnchor.constraint(equalToConstant: previewWidth).isActive = true
            rows.append(row)
        }

        // The preview: as wide as the picture where it fits, scrolling.
        let scale = NSScreen.screens.first { $0.frame.intersects(region) }?.backingScaleFactor ?? 2
        let shownWidth = min(CGFloat(image.width) / scale, previewWidth - 40)
        let shownHeight = CGFloat(image.height) * shownWidth / CGFloat(image.width)
        let document = ScrollPreview(frame: CGRect(x: 0, y: 0, width: previewWidth - 2, height: shownHeight + 32))
        let imageView = NSImageView(frame: CGRect(x: (previewWidth - 2 - shownWidth) / 2, y: 16, width: shownWidth, height: shownHeight))
        imageView.image = NSImage(cgImage: image, size: NSSize(width: shownWidth, height: shownHeight))
        imageView.imageScaling = .scaleAxesIndependently
        imageView.wantsLayer = true
        imageView.layer?.borderWidth = 1
        imageView.layer?.borderColor = ScrollStyle.control.usingColorSpace(.sRGB)?.cgColor
        document.addSubview(imageView)
        let preview = NSScrollView()
        preview.drawsBackground = true
        preview.backgroundColor = ScrollStyle.well
        preview.hasVerticalScroller = true
        preview.autohidesScrollers = true
        preview.documentView = document
        preview.setAccessibilityLabel("Scrolling screenshot preview")
        preview.widthAnchor.constraint(equalToConstant: previewWidth).isActive = true
        let chrome: CGFloat = 260 + (offer ? 90 : 0) + (multi ? 50 : 0)
        preview.heightAnchor.constraint(equalToConstant: max(120, height - chrome)).isActive = true

        // At the maximum the preview ends where part 1 ends: a gold line, and the first rows of part 2
        // dimmed under it (never in the picture). It opens there.
        let above = continuation?.backward == true && continuation?.sideways == false
        if offer, above {
            // Scrolled up by hand: the page goes on above the part, so the line is over its first row.
            let line = PartEndLine(part: number, width: shownWidth, above: true)
            line.frame.origin = CGPoint(x: imageView.frame.minX, y: 16)
            imageView.frame.origin.y = line.frame.maxY + 6
            document.frame.size.height = imageView.frame.maxY + 16
            document.addSubview(line)
        } else if offer, let rowsImage = everything ? part.upcoming.everything : part.upcoming.page {
            let line = PartEndLine(part: number, width: shownWidth)
            line.frame.origin = CGPoint(x: imageView.frame.minX, y: imageView.frame.maxY + 6)
            let nextHeight = CGFloat(rowsImage.height) * shownWidth / CGFloat(rowsImage.width)
            let next = NSImageView(frame: CGRect(x: imageView.frame.minX, y: line.frame.maxY + 6, width: shownWidth, height: nextHeight))
            next.image = NSImage(cgImage: rowsImage, size: NSSize(width: shownWidth, height: nextHeight))
            next.imageScaling = .scaleAxesIndependently
            next.alphaValue = 0.4
            next.setAccessibilityElement(false)
            document.frame.size.height = next.frame.maxY + 16
            document.addSubview(line)
            document.addSubview(next)
        } else if offer {
            let line = PartEndLine(part: number, width: shownWidth)
            line.frame.origin = CGPoint(x: imageView.frame.minX, y: imageView.frame.maxY + 6)
            document.frame.size.height = line.frame.maxY + 16
            document.addSubview(line)
        }

        // Round 120.2: ← → and Space move the gold through the main buttons (never Done); Return runs
        // the gold one, and the sentence says what that does.
        let keepsOpen = offer || multi
        let app = source.localizedName ?? "the app"
        let copy = ScrollKeyButton("Copy Image", key: "C", target: self, action: #selector(copyPressed))
        let edit = ScrollKeyButton("Open in Editor", key: "E", target: self, action: #selector(editPressed))
        let save = ScrollKeyButton("Save PNG…", key: "⌘S", target: self, action: #selector(savePressed))
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        let again = ScrollKeyButton("Capture Again", key: "A", target: self, action: #selector(captureAgainPressed))
        let tail = keepsOpen ? " This panel stays open until you press Done." : ""
        ring += [
            (copy, keepsOpen ? (part.did == "Copied" ? "Part \(number) is copied. Return copies it again." : "Return copies part \(number).") + tail
                : "Return copies it and takes you back to \(app)."),
            (edit, keepsOpen ? "Return opens part \(number) in the editor." + tail : "Return opens it in the editor."),
            (save, keepsOpen ? "Return saves part \(number) as a PNG file." + tail : "Return saves it as a PNG file."),
            (again, "Return starts over on the same area.")
        ]
        let entries = ring
        let start = offer ? 0 : entries.firstIndex { $0.button === (opensEditor ? edit : copy) } ?? 0
        if gold == nil || !(entries.indices.contains(gold ?? -1)) { gold = start }
        let returnLine = ScrollStyle.text("")
        let sizeWords = (keepsOpen ? "Part \(number) · " : "") + "\(image.width) × \(image.height) px"
        let size = ScrollStyle.text(sizeWords, weight: .bold)
        size.font = .monospacedDigitSystemFont(ofSize: 16, weight: .bold)
        let sayRow = NSStackView(views: [returnLine, NSView(), size])
        sayRow.widthAnchor.constraint(equalToConstant: previewWidth).isActive = true
        let keysLine = GoldKeysLine()
        // Takes the gold place as an argument: a nested function that read self.gold would hold this
        // capture (and every stitched picture) through the result window's key handler.
        func markGold(_ gold: Int?) {
            for (index, entry) in entries.enumerated() {
                entry.button.primary = index == gold
                entry.button.showsReturn = index == gold
            }
            returnLine.stringValue = entries[gold ?? 0].saying
        }
        markGold(gold)
        let done = ScrollKeyButton("Done", key: "esc", target: self, action: #selector(donePressed))
        let divider = NSBox()
        divider.boxType = .separator
        divider.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let buttons = NSStackView(views: [copy, edit, save, divider, again, NSView(), done])
        buttons.spacing = 8
        buttons.widthAnchor.constraint(equalToConstant: previewWidth).isActive = true
        window.key = { [weak self, weak preview] event in
            guard let self else { return false }
            let flags = event.modifierFlags.intersection([.shift, .command, .control, .option])
            switch event.keyCode {
            case 36, 76 where flags.isEmpty:
                if !event.isARepeat, let gold = self.gold { entries[gold].button.performClick(nil) }
            case 124 where flags.isEmpty, 49 where flags.isEmpty:
                self.gold = ((self.gold ?? 0) + 1) % entries.count
                markGold(self.gold)
            case 123 where flags.isEmpty, 49 where flags == .shift:
                self.gold = ((self.gold ?? 0) + entries.count - 1) % entries.count
                markGold(self.gold)
            case 125 where flags.isEmpty, 126 where flags.isEmpty:
                // ↑ ↓ scroll the preview, with no click in it first.
                guard let clip = preview?.contentView else { return true }
                let step: CGFloat = event.keyCode == 125 ? 60 : -60
                let limit = max(0, (preview?.documentView?.frame.height ?? 0) - clip.bounds.height)
                clip.scroll(to: CGPoint(x: 0, y: min(max(0, clip.bounds.origin.y + step), limit)))
                preview?.reflectScrolledClipView(clip)
            default:
                return false
            }
            return true
        }

        let stack = NSStackView(views: rows + [preview, sayRow, keysLine, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(6, after: sayRow)
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 18, right: 20)
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        let frame = window.frame
        window.setFrameOrigin(CGPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2))
        window.makeKeyAndOrderFront(nil)
        // The keys are the panel's, not a focused button's: Space moves the gold.
        window.makeFirstResponder(nil)
        // The top of the picture first; at the maximum the end of the part, with the line under it.
        document.scroll(offer && !above ? CGPoint(x: 0, y: max(0, document.frame.height - (preview.contentSize.height))) : .zero)
    }

    @objc private func partPressed(_ sender: NSButton) { show(part: sender.tag) }

    private func report(_ outcome: RichFilesDiagnostics.Outcome, failure: Failure? = nil) {
        guard !reported else { return }
        reported = true
        RichFilesDiagnostics.record(.glanceScrollCapture, id: id, outcome: outcome, started: started,
                                    total: received, confirmed: accepted, firstRowsMS: firstFrameMS, scrollCaptureFailure: failure)
    }
}

private final class ScrollPanel: NSPanel {
    var cancel: (() -> Void)?
    var performAction: ((String) -> Bool)?
    /// Keys handled by their code first: Return, the arrows and Space on the result.
    var key: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if key?(event) == true { return }
        let flags = event.modifierFlags.intersection([.shift, .command, .control, .option])
        if flags.isEmpty, event.keyCode == 53 {
            if !event.isARepeat { cancel?() }
            return
        }
        if flags.isEmpty, let key = event.charactersIgnoringModifiers?.lowercased(), performAction?(key) == true { return }
        super.keyDown(with: event)
    }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { cancel?() }
}

/// The gold frame on the selected area; dashed while the scrolling is too fast to follow.
private final class ScrollGuide: NSView {
    var dashed = false { didSet { if dashed != oldValue { needsDisplay = true } } }
    override func draw(_ dirtyRect: CGRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
        if dashed { path.setLineDash([8, 6], count: 2, phase: 0) }
        NSColor(srgbRed: 0.20, green: 0.14, blue: 0.03, alpha: 1).setStroke()
        path.lineWidth = 3
        path.stroke()
        NSColor(srgbRed: 1, green: 0.76, blue: 0.10, alpha: 1).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

private final class ScrollPreview: NSView {
    override var isFlipped: Bool { true }
}

actor ScrollAssembly {
    struct Progress: Sendable {
        let update: ScrollStitcher.Update
        let size: CGSize
        let moving: CGSize?
    }

    private let limit: Int
    private var stitcher: ScrollStitcher
    private var page: CGImage?
    private var parts: [String] = []
    private var next: ScrollStitcher.Continuation?
    private var upcoming: (page: CGImage?, everything: CGImage?) = (nil, nil)
    private var nothingBelow = false

    init(dimensionLimit: Int = ScrollStitcher.dimensionLimit) {
        limit = dimensionLimit
        stitcher = ScrollStitcher(dimensionLimit: dimensionLimit)
    }

    /// The next part of a page too long for one picture, beginning after the part before it.
    init(continuing part: ScrollStitcher.Continuation, dimensionLimit: Int = ScrollStitcher.dimensionLimit) {
        limit = dimensionLimit
        stitcher = ScrollStitcher(continuing: part, dimensionLimit: dimensionLimit)
    }

    func append(_ image: CGImage, final: Bool = false, resampling: Bool = false,
                expected: (dx: Int, dy: Int)? = nil, pointer: Range<Int>? = nil, placing: Bool = true) -> Progress {
        let update = stitcher.append(image, final: final, resampling: resampling, expected: expected, pointer: pointer,
                                     placing: placing)
        return Progress(update: update, size: stitcher.size, moving: stitcher.movingShare)
    }

    func preview() -> CGImage? { stitcher.image(previewLimit: 136, page: true) }

    var hasVisibleOverlayThumb: Bool { stitcher.hasVisibleOverlayThumb }

    func fillBehindOverlay(_ image: CGImage, pointer: Range<Int>?) -> ScrollStitcher.Update {
        stitcher.append(image, pointer: pointer, stationaryOnly: true)
    }

    /// The picture with every still part once, and the reason the capture ended. `takePage()` then
    /// gives the page only, where the still parts were and, after the limit, where the next part
    /// begins.
    func finish(stoppingFor stop: RichFilesDiagnostics.ScrollCaptureFailure?, requireComplete: Bool)
        -> (CGImage?, RichFilesDiagnostics.ScrollCaptureFailure?) {
        defer { stitcher = ScrollStitcher(dimensionLimit: limit) }
        page = nil
        parts = []
        next = stop == .sizeLimit ? stitcher.continuation : nil
        upcoming = stop == .sizeLimit ? (stitcher.nextRows(192, page: true), stitcher.nextRows(192, page: false)) : (nil, nil)
        // A later part that holds nothing new: the page ended where the part before ended.
        nothingBelow = stitcher.addsNothing
        if nothingBelow { return (nil, stop ?? .noMotion) }
        // Whatever was stitched before the capture ended is offered, with the reason it ended.
        if stop == .accessibility { return (nil, stop) }
        guard stitcher.movingShare != nil else {
            // Nothing scrolled: the visible area is the capture.
            guard let image = stitcher.image() else { return (nil, stop ?? .noFrame) }
            return (image, stop ?? .noMotion)
        }
        parts = stitcher.stillParts
        var (image, reason) = (stitcher.image(requireComplete: requireComplete), stop)
        if image == nil {
            image = stitcher.image()
            reason = stop ?? .incompleteCoverage
        }
        guard let image else { return (nil, stop ?? .noFrame) }
        // The page only is the same picture without its still parts: a crop, not a second copy.
        if !parts.isEmpty, let rect = stitcher.pageRect(in: image) { page = image.cropping(to: rect) }
        return (image, reason)
    }

    /// The first rows of the next part, for the preview at the limit (the page only, everything).
    func takeUpcoming() -> (page: CGImage?, everything: CGImage?) {
        defer { upcoming = (nil, nil) }
        return upcoming
    }

    /// Where the next part begins, when this one ended at the limit.
    func takeContinuation() -> ScrollStitcher.Continuation? {
        defer { next = nil }
        return next
    }

    /// The part just finished held nothing beyond the part before it.
    var endedWithNothingBelow: Bool { nothingBelow }

    func takePage() -> (CGImage?, [String]) {
        defer { page = nil }
        return (page, parts)
    }
}
