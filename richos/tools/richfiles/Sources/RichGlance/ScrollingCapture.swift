import AppKit
import Carbon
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
            case .down: return "Scrolls for you, to the end of the page"
            case .right: return "Scrolls for you, to the right end"
            case .both: return "Scrolls for you both ways, for big sheets"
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
    private enum Ending { case end, stoppedAuto, stopped, tooFast, switched(String), limit, time, nothing }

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
    /// Automatic scrolling is posting wheel steps. When nothing scrolls by itself, the same session
    /// goes on capturing what the user scrolls.
    private var scrollingByItself = false
    private var phase = Phase.running
    private var fellBack = false
    private var tooFast = false
    private var lastMoveDown = true
    private var reachedEnd = false
    private var switchedTo: String?
    private var arrowMark: ScrollAreaMark?
    private var coachMark: ScrollAreaMark?
    private var pageResult: CGImage?
    private var everythingResult: CGImage?
    private var stillParts: [String] = []
    private var ending = Ending.stopped
    private static let everythingKey = "RichGlanceScrollingPictureShowsEverything"

    private(set) var result: CGImage?
    var reviewWindow: NSWindow? { result == nil ? nil : resultPanel }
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
        if mode != .manual, !CGPreflightPostEventAccess() { phase = .asking }
        renderBar()
    }

    func start() {
        installKeys()
        guide.orderFrontRegardless()
        panel.orderFrontRegardless()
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
                for try await frame in opened.images {
                    guard recording, !Task.isCancelled else { break }
                    // System Settings is in front while RichGlance waits for the switch: no switch.
                    if phase == .waitingForAccess { continue }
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
                    } else {
                        _ = await verify(frame)
                    }
                }
            } catch {
                if recording { stop(.streamInterrupted) }
            }
        }
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, firstFrameMS == nil else { return }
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
        resultPanel?.close()
        guide.close()
        report(.cancelled)
    }

    private func installKeys() {
        var more: [Int: () -> Void] = [:]
        if phase == .running, mode == .manual { more[kVK_ANSI_R] = { [weak self] in self?.startOverPressed() } }
        if phase == .asking { more[kVK_ANSI_M] = { [weak self] in self?.scrollMyselfPressed() } }
        liveKeys = LiveCaptureKeys(escape: { [weak self] in self?.cancelPressed() }, stop: { [weak self] in
            guard let self else { return }
            switch phase {
            case .asking: openSettingsPressed()
            case .running where stopButton.isEnabled: stopPressed()
            default: break
            }
        }, more: more)
    }

    private func verify(_ frame: CGImage, resampling: Bool = false) async -> ScrollStitcher.Update {
        let progress = await assembler.append(frame, resampling: resampling)
        if recording, !Task.isCancelled { await updateProgress(progress) }
        return progress.update
    }

    private func updateProgress(_ progress: ScrollAssembly.Progress) async {
        received += 1
        movingShare = progress.moving ?? movingShare
        switch progress.update {
        case .initial:
            accepted += 1
            firstFrameMS = RichFilesDiagnostics.milliseconds(since: started)
            deadline?.cancel()
            stopButton.isEnabled = true
            if mode != .manual, phase == .running { startAutomatic() }
        case .moved(_, let dy):
            accepted += 1
            if dy != 0 { lastMoveDown = dy > 0 }
            if tooFast { tooFast = false }
        case .unchanged:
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

    private func renderBar() {
        // The words, the picture and the buttons are kept from one state to the next: take them out
        // of the old bar before they go into the new one.
        for view in [head, sub, sizeLabel, thumbnail, stopButton, startOverButton, cancelButton] as [NSView] {
            view.removeFromSuperview()
        }
        var buttons: [NSView] = []
        switch phase {
        case .asking:
            head.stringValue = "Allow RichGlance to scroll for you"
            sub.stringValue = "macOS asks for this once. Turn on RichGlance in the list that opens; scrolling then starts by itself."
            buttons = [ScrollKeyButton("Open System Settings", key: "↩", primary: true, target: self, action: #selector(openSettingsPressed)),
                       ScrollKeyButton("Scroll It Myself", key: "M", target: self, action: #selector(scrollMyselfPressed)), cancelButton]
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
            if scrollingByItself {
                head.stringValue = "Scrolling \(mode.way) by itself…"
                sub.stringValue = "Hands off. It ends by itself at the end of the page."
            } else if tooFast {
                head.stringValue = "Too fast. Scroll back \(lastMoveDown ? "up" : "down") a little."
                sub.stringValue = "When this line says Capturing again, carry on."
            } else if accepted > 1 {
                head.stringValue = "Capturing as you scroll…"
                sub.stringValue = "Keep a steady pace. Press Stop when you have it all."
            } else if fellBack {
                head.stringValue = "This did not scroll \(chosen.way) by itself."
                sub.stringValue = "Scroll it yourself now, in any direction. Stop finishes the picture."
            } else if mode == .manual {
                head.stringValue = "Scroll the page now."
                sub.stringValue = "Everything that passes through the gold frame goes into the picture."
            } else {
                head.stringValue = "Scrolling \(mode.way) by itself…"
                sub.stringValue = "Hands off. It ends by itself at the end of the page."
            }
            buttons = mode == .manual ? [stopButton, startOverButton, cancelButton] : [stopButton, cancelButton]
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
        let text = NSStackView(views: sub.stringValue.isEmpty ? [titleRow, buttonRow] : [titleRow, sub, buttonRow])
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
            let (dx, dy): (CGFloat, CGFloat) = switch mode { case .right: (1, 0); case .both: (1, -1); default: (0, -1) }
            arrowMark = ScrollAreaMark(.arrow(dx: dx, dy: dy), in: region)
            arrowMark?.show()
            excludeMark(arrowMark)
        } else if !going, let mark = arrowMark {
            mark.close()
            arrowMark = nil
        }
        let mustScroll = phase == .running && !scrollingByItself && (mode == .manual || fellBack) && (accepted <= 1 || tooFast)
        let words = tooFast ? "Too fast. Scroll back \(lastMoveDown ? "up" : "down") a little." : "Scroll the page now"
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
        var horizontal = mode != .down
        var direction: Int32 = -1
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
            let delta = direction * Int32(max(4, (ScrollStitcher.automaticStep(along: Double(dimension), moving: share) * stepScale).rounded()))
            guard CGPreflightPostEventAccess(),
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
            event.location = anchor
            event.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(200))
            guard recording, !Task.isCancelled else { return }
            // Take one more sample before giving up on a wheel step whose first paint has no
            // reliable placement.
            if let frame = latestAutomaticFrame {
                latestAutomaticFrame = nil
                var update = await verify(frame, resampling: true)
                if update == .unmatched {
                    try? await Task.sleep(for: .milliseconds(240))
                    guard recording, !Task.isCancelled else { return }
                    let settled = latestAutomaticFrame ?? frame
                    latestAutomaticFrame = nil
                    update = await verify(settled)
                }
                guard recording, !Task.isCancelled else { return }
                if update == .unmatched || update == .conflict {
                    // Scroll back to where the last view was placed and go on in shorter steps.
                    lost += 1
                    guard lost < 4 else { stop(.lostOverlap); return }
                    stepScale = max(0.125, stepScale / 2)
                    if let back = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                          wheel1: horizontal ? 0 : -delta, wheel2: horizontal ? -delta : 0, wheel3: 0) {
                        back.location = anchor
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
                guard let update = await confirmBoundary() else {
                    if recording { stop(.finalFrameUnavailable) }
                    return
                }
                guard recording, !Task.isCancelled else { return }
                if update == .unchanged {
                    if mode == .both, horizontal {
                        horizontal = false
                        direction = -1
                        inactive = 0
                        continue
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
            if mode == .both, !horizontal {
                horizontal = true
                // Alternate horizontal sweeps at successive vertical positions.
                nextSweep *= -1
                direction = nextSweep
            }
        }
        if recording, !Task.isCancelled { stop(.timeLimit) }
    }

    /// macOS delivers a wheel event to the window under the pointer, not to the location the event
    /// carries. After choosing Auto Scroll Down the pointer rests on the menu, outside the page, so
    /// every step scrolled whatever was under the menu. Move the pointer onto the middle of the
    /// selected area before a step whenever it is somewhere else.
    /// Whether the pointer is on the bar or on its way there from the area.
    private func pointerNearBar() -> Bool {
        let mouse = NSEvent.mouseLocation
        return panel.isVisible && panel.frame.insetBy(dx: -24, dy: -24).union(panel.frame.insetBy(dx: -60, dy: -60)
            .intersection(region.insetBy(dx: -60, dy: -60))).contains(mouse)
    }

    private func pointAtSelection() async {
        let display = CGDisplayBounds(displayID)
        let pointer = CGEvent(source: nil)?.location ?? .zero
        // The selected area in global display points (origin at the top left of the main display).
        let main = CGDisplayBounds(CGMainDisplayID())
        let area = CGRect(x: region.minX, y: main.maxY - region.maxY, width: region.width, height: region.height)
        guard !area.insetBy(dx: 2, dy: 2).contains(pointer), display.contains(anchor) else { return }
        if pointerBefore == nil { pointerBefore = pointer }
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: anchor,
                mouseButton: .left)?.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(60))
    }

    /// Put the pointer back where it was before automatic scrolling, unless the user moved it since.
    private func restorePointer() {
        guard let before = pointerBefore else { return }
        pointerBefore = nil
        guard let now = CGEvent(source: nil)?.location, abs(now.x - anchor.x) < 2, abs(now.y - anchor.y) < 2 else { return }
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: before,
                mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    private func confirmBoundary() async -> ScrollStitcher.Update? {
        for attempt in 0...1 {
            guard let image = try? await ScrollFrameStream.snapshot(
                displayID: displayID, size: displaySize, crop: crop, excluding: excludedWindows),
                recording, !Task.isCancelled else { return nil }
            let update = await verify(image, resampling: attempt == 0)
            if attempt == 1 || (update != .unmatched && update != .conflict) { return update }
        }
        return nil
    }

    private var nextSweep: Int32 = -1

    // MARK: - The bar's buttons

    @objc private func stopPressed() { stop(captureLastFrame: true) }

    @objc private func cancelPressed() {
        guard recording || completing != nil else { cancel?(); return }
        recording = false
        liveKeys = nil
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
        (canceled ?? cancel)?()
    }

    /// Start Over (R): throw the picture away and start again from what is on screen now.
    @objc private func startOverPressed() {
        guard recording, phase == .running, mode == .manual || fellBack else { return }
        assembler = ScrollAssembly()
        accepted = 0
        received = 0
        movingShare = nil
        tooFast = false
        firstFrameMS = nil
        thumbnail.image = nil
        sizeLabel.stringValue = ""
        renderBar()
    }

    @objc private func openSettingsPressed() {
        guard phase == .asking else { return }
        phase = .waitingForAccess
        _ = CGRequestPostEventAccess()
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
                if CGPreflightPostEventAccess() {
                    phase = .running
                    if #available(macOS 14.0, *) { _ = source.activate(from: .current, options: []) }
                    else { _ = source.activate(options: []) }
                    installKeys()
                    if firstFrameMS != nil { startAutomatic() } else { renderBar() }
                    return
                }
            }
        }
    }

    /// Scroll It Myself (M): manual capture starts at once.
    @objc private func scrollMyselfPressed() {
        guard phase == .asking || phase == .waitingForAccess else { return }
        accessWatch?.cancel()
        phase = .running
        mode = .manual
        installKeys()
        renderBar()
        if NSWorkspace.shared.frontmostApplication != source {
            if #available(macOS 14.0, *) { _ = source.activate(from: .current, options: []) }
            else { _ = source.activate(options: []) }
        }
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
        automatic?.cancel()
        deadline?.cancel()
        frames?.cancel()
        accessWatch?.cancel()
        restorePointer()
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
                    let progress = await assembler.append(final, final: true)
                    received += 1
                    if case .moved = progress.update { accepted += 1 }
                    if progress.update == .limit { failure = .sizeLimit }
                    if progress.update == .unmatched || progress.update == .conflict { lastViewLost = true }
                }
            }
            let (image, detail) = await assembler.finish(stoppingFor: failure, requireComplete: mode != .manual)
            let (page, parts) = await assembler.takePage()
            guard !Task.isCancelled else { return }
            report(detail == nil ? .complete : .issues, failure: detail)
            completing = nil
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
                if wasTooFast || lastViewLost { ending = .tooFast }
                else if reachedEnd { ending = .end }
                else if byItself, stoppedByHand { ending = .stoppedAuto }
                else { ending = .stopped }
            }
            everythingResult = image
            pageResult = parts.isEmpty ? image : page ?? image
            stillParts = parts
            showResult()
        }
    }

    func showError(_ message: String) { head.stringValue = message }

    // MARK: - The result

    private var sentences: (String, String) {
        switch ending {
        case .end: ("Captured to the end of the page.", "")
        case .stoppedAuto: ("Stopped early. This is the page down to where you pressed Stop.", "")
        case .stopped: ("Captured everything you scrolled through.", "")
        case .tooFast: ("The picture ends where the scrolling got too fast to follow.", "Capture Again starts over on the same area.")
        case .switched(let app): ("The capture ended when you switched to \(app). This is the page up to that point.",
                                  "Capture Again starts over on the same area.")
        case .limit: ("This is the longest picture RichGlance can make. The page goes on below it.",
                      "For the rest, start another scrolling capture from where the page is now.")
        case .time: ("Auto scroll ends after two minutes. This is the page up to that point.",
                     "For the rest, start another scrolling capture from where the page is now.")
        case .nothing: ("Nothing scrolled, so this is the area as it is on screen.",
                        "If something here should have scrolled, choose Capture Again and drag the box on the page itself.")
        }
    }

    private func showResult() {
        guide.orderOut(nil)
        panel.orderOut(nil)
        let everything = !stillParts.isEmpty && UserDefaults.standard.bool(forKey: Self.everythingKey)
        result = everything ? everythingResult : pageResult
        guard let image = result else { return }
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
            switch key {
            case "c": self?.copyPressed()
            case "e": self?.editPressed()
            case "a": self?.captureAgainPressed()
            default: return false
            }
            return true
        }
        resultPanel = window

        let (first, second) = sentences
        let headline = ScrollStyle.text(first, weight: .semibold, wraps: true)
        let list = stillParts.count > 1 ? stillParts.dropLast().joined(separator: ", ") + " and " + stillParts[stillParts.count - 1]
            : stillParts.first ?? ""
        let explanation = second.isEmpty && !stillParts.isEmpty
            ? "What stood still while the page scrolled (\(list)) is \(everything ? "in the picture once, where it was" : "left out")."
            : second
        let line = ScrollStyle.text(explanation, wraps: true)
        var heading: [NSView] = [headline]
        if !explanation.isEmpty { heading.append(line) }
        let words = NSStackView(views: heading)
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 2
        let width = min(1180, visible.width - 80)
        let height = min(860, visible.height - 80)
        headline.preferredMaxLayoutWidth = stillParts.isEmpty ? width - 40 : width - 520
        line.preferredMaxLayoutWidth = headline.preferredMaxLayoutWidth
        var top: [NSView] = [words]
        if !stillParts.isEmpty {
            let picture = PictureShowsControl()
            picture.everything = everything
            picture.changed = { [weak self] all in
                UserDefaults.standard.set(all, forKey: Self.everythingKey)
                self?.showResult()
            }
            top += [NSView(), picture]
        }
        let topRow = NSStackView(views: top)
        topRow.alignment = .top

        // The preview: as wide as the picture where it fits, scrolling.
        let scale = NSScreen.screens.first { $0.frame.intersects(region) }?.backingScaleFactor ?? 2
        let previewWidth = width - 40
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
        preview.heightAnchor.constraint(equalToConstant: max(120, height - 260)).isActive = true

        let returnLine = ScrollStyle.text(opensEditor ? "Return opens it in the editor."
                                          : "Return copies it and takes you back to \(source.localizedName ?? "the app").")
        let size = ScrollStyle.text("\(image.width) × \(image.height) px", weight: .bold)
        size.font = .monospacedDigitSystemFont(ofSize: 16, weight: .bold)
        let sayRow = NSStackView(views: [returnLine, NSView(), size])
        sayRow.widthAnchor.constraint(equalToConstant: previewWidth).isActive = true

        let copy = ScrollKeyButton("Copy Image", key: opensEditor ? "C" : "↩", primary: !opensEditor, target: self, action: #selector(copyPressed))
        let edit = ScrollKeyButton("Open in Editor", key: opensEditor ? "↩" : "E", primary: opensEditor, target: self, action: #selector(editPressed))
        let save = ScrollKeyButton("Save PNG…", key: "⌘S", target: self, action: #selector(savePressed))
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        (opensEditor ? edit : copy).keyEquivalent = "\r"
        let again = ScrollKeyButton("Capture Again", key: "A", target: self, action: #selector(captureAgainPressed))
        let done = ScrollKeyButton("Done", key: "esc", target: self, action: #selector(donePressed))
        let divider = NSBox()
        divider.boxType = .separator
        divider.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let buttons = NSStackView(views: [copy, edit, save, divider, again, NSView(), done])
        buttons.spacing = 8
        buttons.widthAnchor.constraint(equalToConstant: previewWidth).isActive = true
        topRow.widthAnchor.constraint(equalToConstant: previewWidth).isActive = true

        let stack = NSStackView(views: [topRow, preview, sayRow, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 18, right: 20)
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        let frame = window.frame
        window.setFrameOrigin(CGPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2))
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(opensEditor ? edit : copy)
        // Show the top of the picture first.
        document.scroll(.zero)
    }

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
    override func keyDown(with event: NSEvent) {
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

    private var stitcher = ScrollStitcher()
    private var page: CGImage?
    private var parts: [String] = []

    func append(_ image: CGImage, final: Bool = false, resampling: Bool = false) -> Progress {
        let update = stitcher.append(image, final: final, resampling: resampling)
        let bounds = stitcher.bounds
        return Progress(update: update, size: bounds.isNull ? .zero : bounds.size, moving: stitcher.movingShare)
    }

    func preview() -> CGImage? { stitcher.image(previewLimit: 136, page: true) }

    /// The picture with every still part once, and the reason the capture ended. `takePage()` then
    /// gives the page only and where the still parts were.
    func finish(stoppingFor stop: RichFilesDiagnostics.ScrollCaptureFailure?, requireComplete: Bool)
        -> (CGImage?, RichFilesDiagnostics.ScrollCaptureFailure?) {
        defer { stitcher = ScrollStitcher() }
        page = nil
        parts = []
        // Whatever was stitched before the capture ended is offered, with the reason it ended.
        if stop == .accessibility { return (nil, stop) }
        guard stitcher.movingShare != nil else {
            // Nothing scrolled: the visible area is the capture.
            guard let image = stitcher.image() else { return (nil, stop ?? .noFrame) }
            return (image, stop ?? .noMotion)
        }
        parts = stitcher.stillParts
        if !parts.isEmpty { page = stitcher.image(page: true) }
        if let image = stitcher.image(requireComplete: requireComplete) { return (image, stop) }
        guard let image = stitcher.image() else { return (nil, stop ?? .noFrame) }
        return (image, stop ?? .incompleteCoverage)
    }

    func takePage() -> (CGImage?, [String]) {
        defer { page = nil }
        return (page, parts)
    }
}
