import AppKit
import RichFilesCore

@MainActor
final class CaptureCanvas: NSView {
    private static let lensSize: CGFloat = 168
    private static let rim: CGFloat = 2
    private static let cell: CGFloat = 9
    private static let clearance: CGFloat = 9
    private static let margin: CGFloat = 6
    private static let darkStroke = NSColor(srgbRed: 12 / 255, green: 19 / 255, blue: 34 / 255, alpha: 1)
    private static let lightStroke = NSColor(srgbRed: 253 / 255, green: 252 / 255, blue: 248 / 255, alpha: 1)
    private static let guide = NSColor(srgbRed: 1, green: 193 / 255, blue: 26 / 255, alpha: 1)
    private static let guideEdge = NSColor(srgbRed: 56 / 255, green: 30 / 255, blue: 4 / 255, alpha: 1)
    private static let readoutSurface = NSColor(white: 0.14, alpha: 0.97)
    private static let gold = NSColor(srgbRed: 194 / 255, green: 163 / 255, blue: 92 / 255, alpha: 1)
    private static let blankCursor = NSCursor(image: NSImage(size: CGSize(width: 8, height: 8), flipped: false) { _ in true }, hotSpot: .zero)
    private var dark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    private var surface: NSColor {
        dark ? NSColor(srgbRed: 0.094, green: 0.141, blue: 0.251, alpha: 1)
            : NSColor(srgbRed: 0.992, green: 0.988, blue: 0.973, alpha: 1)
    }
    private var ink: NSColor {
        dark ? NSColor(srgbRed: 0.875, green: 0.894, blue: 0.933, alpha: 1) : Self.darkStroke
    }
    private var border: NSColor {
        dark ? NSColor(srgbRed: 147 / 255, green: 153 / 255, blue: 165 / 255, alpha: 1)
            : NSColor(srgbRed: 83 / 255, green: 87 / 255, blue: 94 / 255, alpha: 1)
    }
    private var lensGround: NSColor {
        dark ? NSColor(srgbRed: 6 / 255, green: 10 / 255, blue: 20 / 255, alpha: 1)
            : NSColor(srgbRed: 220 / 255, green: 215 / 255, blue: 203 / 255, alpha: 1)
    }
    let image: CGImage
    private(set) var selection: GlanceCaptureSelection
    private var fixedRepeat = false
    var copiesText = false
    var copy: (() -> Void)?
    var edit: (() -> Void)?
    var save: (() -> Void)?
    var pin: (() -> Void)?
    var scroll: ((Int) -> Void)?
    var escape: (() -> Void)?
    var cancel: (() -> Void)?
    var chooseTarget: ((CGPoint?) -> Void)?
    var nextTarget: (() -> Void)?
    var aim: ((CGPoint) -> Void)?
    var changeMode: ((CaptureMode) -> Void)?
    var changeDelay: ((Int) -> Void)?
    var changePointer: ((Bool) -> Void)?
    var changeAction: ((ScreenshotStore.Action) -> Void)?
    private(set) var mode = CaptureMode.region
    private(set) var isActiveDisplay = true
    private(set) var locked = false
    var authenticationFrames: [CGRect] = []
    private var targetRect: CGRect?
    private var targetDescription = ""
    private var originTitle = ""
    private var doesIncludePointer = false
    private var delay = 0
    private let controls = CaptureControls()
    private let actions = CaptureActionBar()
    private var wasReady = false
    private var ways: ScrollWays?
    private var pointerTracking: NSTrackingArea?
    private var crosshairRestore: Task<Void, Never>?
    private var regionDrag: (anchor: CGPoint, initial: GlanceCaptureSelection, handle: Int)?
    private var failure: String?
    /// The magnifier and the size beside it, for VoiceOver and the accessibility tree.
    private let lensElement = NSAccessibilityElement()
    private let readoutElement = NSAccessibilityElement()
    private var drawsLens = false
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var geometry: GlanceCaptureGeometry {
        GlanceCaptureGeometry(frame: CGSize(width: image.width, height: image.height), view: bounds.size)
    }

    init(image: CGImage, frame: CGRect, pointer: CGPoint) {
        self.image = image
        selection = GlanceCaptureSelection(width: image.width, height: image.height, pointer: pointer)
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Region selection")
        lensElement.setAccessibilityRole(.image)
        lensElement.setAccessibilityLabel("Magnifier")
        readoutElement.setAccessibilityRole(.staticText)
        readoutElement.setAccessibilityLabel("Selection size")
        for element in [lensElement, readoutElement] { element.setAccessibilityParent(self) }
        actions.run = { [weak self] in self?.perform($0) }
        actions.back = { [weak self] in self?.startOver() }
        actions.changeAction = { [weak self] in self?.changeAction?($0) }
        actions.nextDelay = { [weak self] in self?.nextDelay() }
        actions.changePointer = { [weak self] in self?.changePointer?($0) }
        controls.modeChanged = { [weak self] in self?.changeMode?($0) }
        controls.delayChanged = { [weak self] in self?.changeDelay?($0) }
        controls.pointerChanged = { [weak self] in self?.changePointer?($0) }
        controls.canceled = { [weak self] in self?.cancel?() }
        addSubview(controls)
        addSubview(actions)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    var ready: Bool { mode == .region ? selection.phase == .refining && selection.canCapture : locked }
    /// Choosing what to capture: no region started, no window or display chosen. The capture bar is on
    /// screen only then (round 119).
    var aiming: Bool { mode == .region ? selection.phase == .aiming : !locked }
    var visibleCrop: CGRect? { mode == .region ? selection.crop : targetRect.map(geometry.sourceRect) }

    func configure(mode: CaptureMode, active: Bool, delay: Int, pointer: Bool, action: ScreenshotStore.Action, origin: String) {
        self.mode = mode
        isActiveDisplay = active
        self.delay = delay
        doesIncludePointer = pointer
        originTitle = origin
        controls.update(mode: mode, delay: delay, includesPointer: pointer)
        actions.configure(startsOn: action, copiesText: copiesText, delay: delay, pointer: pointer)
        refresh()
    }

    func prefillRepeat(_ regionSize: CGSize) {
        let width = min(CGFloat(image.width), regionSize.width)
        let height = min(CGFloat(image.height), regionSize.height)
        let origin = CGPoint(x: (CGFloat(image.width) - width) / 2, y: (CGFloat(image.height) - height) / 2)
        selection.restore(CGRect(origin: origin, size: CGSize(width: width, height: height)))
        fixedRepeat = width == regionSize.width && height == regionSize.height
        refresh()
    }

    func updateTarget(_ rect: CGRect?, description: String, locked: Bool) {
        targetRect = rect
        targetDescription = description
        self.locked = locked
        refresh()
    }

    func focusAction() {
        window?.makeFirstResponder(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let activity: NSTrackingArea.Options = window is NSPanel ? .activeAlways : .activeInActiveApp
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseMoved, .inVisibleRect, activity],
                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        pointerTracking = tracking
    }

    private var usesGuides: Bool { mode == .region && isActiveDisplay && selection.phase != .refining }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: usesGuides ? Self.blankCursor : .arrow)
        if usesGuides {
            for frame in authenticationFrames { addCursorRect(frame, cursor: .crosshair) }
        }
        if usesGuides, !controls.isHidden { addCursorRect(controls.frame, cursor: .arrow) }
    }

    // The live authentication panel stays above even the highest public window level.
    // WindowServer draws the pointer there and normally sends moves to the panel.
    func trackAuthenticationPointer(_ location: CGPoint) {
        crosshairRestore?.cancel()
        let point = convert(location, from: nil)
        guard authenticationFrames.contains(where: { $0.contains(point) }) else { return }
        aim?(location)
        if mode == .region, selection.phase != .refining {
            let previous = selection.target
            selection.movePointer(to: geometry.sourcePoint(point))
            if previous != selection.target { refresh() }
            NSCursor.crosshair.set()
            // On entry the dialog can install its arrow after our last mouse move.
            // Reassert after a frame and cover late updates without polling at rest.
            crosshairRestore = Task { [weak self] in
                for delay in [16, 48, 150, 250] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled, let self, let window, window.isKeyWindow, window.isVisible,
                          needsAuthenticationCrosshair(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
                    else { return }
                    NSCursor.crosshair.set()
                }
            }
        } else {
            NSCursor.arrow.set()
        }
    }

    func needsAuthenticationCrosshair(at point: CGPoint) -> Bool {
        usesGuides && authenticationFrames.contains { $0.contains(point) }
    }

    override func mouseMoved(with event: NSEvent) {
        // A move crossing into a live dialog can arrive relative to the dialog.
        // Use the same screen position as the global monitor, even for a local move.
        if !authenticationFrames.isEmpty, usesGuides, let window {
            let location = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            if needsAuthenticationCrosshair(at: convert(location, from: nil)) {
                trackAuthenticationPointer(location)
                return
            }
        }
        aim?(event.locationInWindow)
        if isActiveDisplay, mode == .region { movePointer(event) }
    }

    override func mouseDown(with event: NSEvent) {
        aim?(event.locationInWindow)
        guard isActiveDisplay else { return }
        if mode != .region { chooseTarget?(event.locationInWindow); return }
        if selection.phase == .refining, let box = selection.crop {
            let local = convert(event.locationInWindow, from: nil)
            let handles = positions(geometry.viewRect(box))
            if !fixedRepeat, let index = handles.firstIndex(where: { hypot($0.x - local.x, $0.y - local.y) <= 10 }) {
                regionDrag = (source(event), selection, index)
            } else if geometry.viewRect(box).contains(local) {
                regionDrag = (source(event), selection, 8)
            }
        } else if selection.phase == .placing {
            selection.movePointer(to: source(event))
            selection.shiftReturn()
        } else {
            selection.mouseDown(at: source(event))
        }
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .region else { return }
        guard let drag = regionDrag, let box = drag.initial.crop else { movePointer(event); return }
        let point = source(event)
        let dx = (point.x - drag.anchor.x).rounded()
        let dy = (point.y - drag.anchor.y).rounded()
        selection = drag.initial
        if drag.handle == 8 {
            selection.translate(dx: Int(dx), dy: Int(dy))
        } else {
            let starting = positions(box)[drag.handle]
            let movedX = min(CGFloat(image.width), max(0, starting.x + dx))
            let movedY = min(CGFloat(image.height), max(0, starting.y + dy))
            let active = drag.initial.target
            if drag.handle < 4 {
                let fixed = positions(box)[(drag.handle + 2) % 4]
                selection.refine(active: CGPoint(x: movedX, y: movedY), fixed: fixed)
            } else {
                let fixed = drag.initial.active == .first ? drag.initial.second : drag.initial.first
                var a = CGPoint(x: active.x, y: active.y)
                var b = CGPoint(x: fixed.x, y: fixed.y)
                switch drag.handle {
                case 4: if a.y <= b.y { a.y = min(movedY, b.y - 1) } else { b.y = min(movedY, a.y - 1) }
                case 5: if a.x >= b.x { a.x = max(movedX, b.x + 1) } else { b.x = max(movedX, a.x + 1) }
                case 6: if a.y >= b.y { a.y = max(movedY, b.y + 1) } else { b.y = max(movedY, a.y + 1) }
                default: if a.x <= b.x { a.x = min(movedX, b.x - 1) } else { b.x = min(movedX, a.x - 1) }
                }
                selection.refine(active: a, fixed: b)
            }
        }
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        guard mode == .region else { return }
        regionDrag = nil
        selection.mouseUp()
        refresh()
        focusAction()
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        // While the four ways are open, the keys are theirs.
        if let ways, ways.handleKey(event) { return true }
        let modifiers = event.modifierFlags.intersection([.shift, .command, .control, .option])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        defer { needsDisplay = true }
        if modifiers == [.shift], event.keyCode == 36, mode == .region {
            if !event.isARepeat { selection.shiftReturn(); refresh(); focusAction() }
        } else if modifiers == [.shift], event.keyCode == 49 {
            // Shift–Space walks the gold button back; it does nothing while aiming or dragging.
            if ready, regionDrag == nil, !copiesText, !event.isARepeat { actions.walk(by: -1) }
        } else if !copiesText, modifiers == [.command], key == "s" {
            if !event.isARepeat { perform(.save) }
        } else if modifiers.isEmpty || modifiers == .option {
            let direction: [UInt16: (Int, Int)] = [123: (-1, 0), 124: (1, 0), 125: (0, 1), 126: (0, -1)]
            if let move = direction[event.keyCode], mode == .region {
                if modifiers == .option || fixedRepeat { selection.translate(dx: move.0, dy: move.1) }
                else { selection.nudge(dx: move.0, dy: move.1) }
                refresh()
                return true
            }
            guard modifiers.isEmpty else { return false }
            switch event.keyCode {
            case 48:
                if !event.isARepeat {
                    if mode == .region { selection.switchCorner(); refresh() }
                    else { nextTarget?() }
                }
            case 53: if !event.isARepeat { escape?() }
            case 36, 76:
                if !event.isARepeat {
                    if mode != .region, !ready { chooseTarget?(nil) }
                    else { performReturn() }
                }
            case 49:
                // Space walks the targets while aiming and the five actions once a target is ready.
                if !copiesText, !event.isARepeat {
                    if ready { if regionDrag == nil { actions.walk(by: 1) } } else if aiming { changeMode?(mode.next) }
                }
            default:
                guard ["m", "r", "t", "p", "c", "e", "s"].contains(key) else { return false }
                guard !event.isARepeat else { return true }
                if copiesText, !["m", "r", "c"].contains(key) { return true }
                switch key {
                case "m": if mode == .region { selection.toggleLens(); refresh() }
                case "r": startOver()
                case "t": nextDelay()
                // A badged key runs its button and, like a click, makes it the gold one.
                case "p": if ready { perform(.pin) } else { changePointer?(!doesIncludePointer) }
                case "c": perform(.copy)
                case "e": perform(.edit)
                default: if scroll != nil, ready { perform(.scroll) }
                }
            }
        } else { return false }
        return true
    }

    /// Return runs the gold button.
    private func performReturn() {
        if copiesText { copy?() } else { perform(actions.gold) }
    }

    private func perform(_ action: CaptureAction) {
        actions.choose(action)
        switch action {
        case .copy: copy?()
        case .edit: edit?()
        case .save: save?()
        case .pin: pin?()
        case .scroll: showScrollWays()
        }
    }

    private func nextDelay() {
        let values = CaptureControls.seconds
        changeDelay?(values[((values.firstIndex(of: delay) ?? 0) + 1) % values.count])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        guard isActiveDisplay || targetRect != nil else { return }
        if mode != .region {
            if let targetRect { drawTarget(targetRect, context: context) }
            drawFailure()
            return
        }
        let target = geometry.viewPoint(selection.target)
        if let crop = selection.crop, !crop.isEmpty {
            let box = geometry.viewRect(crop)
            let shade = CGMutablePath()
            shade.addRect(bounds)
            shade.addRect(box)
            context.setFillColor(Self.darkStroke.withAlphaComponent(0.5).cgColor)
            context.addPath(shade)
            context.drawPath(using: .eoFill)
            let line = 1 / (window?.backingScaleFactor ?? 1)
            for start in stride(from: box.minY, to: box.maxY, by: 14) {
                for x in [box.minX, box.maxX] { vertical(x, start, min(start + 9, box.maxY), in: context, thickness: line) }
            }
            for start in stride(from: box.minX, to: box.maxX, by: 14) {
                for y in [box.minY, box.maxY] { horizontal(y, start, min(start + 9, box.maxX), in: context, thickness: line) }
            }
        }
        crosshair(at: target, context: context)
        if selection.phase != .aiming {
            drawCorners(at: target, context: context)
            if selection.phase == .refining, let crop = selection.crop { drawHandles(geometry.viewRect(crop), context: context) }
        }
        let position = lensPlacement(around: target)
        label(guideText, in: position.label, size: 16, compact: true)
        if selection.showsLens { drawLens(in: position.lens, context: context) }
        drawFailure()
        if let window {
            drawsLens = selection.showsLens
            lensElement.setAccessibilityFrame(window.convertToScreen(convert(position.lens, to: nil)))
            readoutElement.setAccessibilityFrame(window.convertToScreen(convert(position.label, to: nil)))
            readoutElement.setAccessibilityValue(guideText)
        }
    }

    override func accessibilityChildren() -> [Any]? {
        let own: [Any] = mode == .region && isActiveDisplay ? (drawsLens ? [lensElement] : []) + [readoutElement] : []
        return (super.accessibilityChildren() ?? []) + own
    }

    private func drawFailure() {
        if let message = failure {
            let width = min(bounds.width - 2 * Self.margin, 675)
            label(message, in: CGRect(x: (bounds.width - width) / 2, y: Self.margin, width: width, height: 34), size: 16)
        }
    }

    func showError(_ message: String) {
        failure = message
        setAccessibilityValue(message)
        needsDisplay = true
    }

    private func startOver() { if ready { escape?() } }

    /// Round 120's four ways, under Scrolling Capture… and as arrows on the selected area, with Auto
    /// Scroll Down gold, so S, Return captures a whole page.
    private func showScrollWays() {
        guard scroll != nil, ways == nil, let crop = visibleCrop, let button = actions.scrollButton else { return }
        let list = ScrollWays(frame: bounds, area: geometry.viewRect(crop), under: convert(button.bounds, from: button))
        list.pick = { [weak self] index in self?.scroll?(index) }
        list.closed = { [weak self] in self?.ways = nil; self?.focusAction() }
        ways = list
        addSubview(list)
    }

    func resetSelection() -> Bool {
        fixedRepeat = false
        guard let window else { return false }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard selection.discardSelection(at: geometry.sourcePoint(point)) else { return false }
        refresh()
        window.makeFirstResponder(self)
        return true
    }

    private func source(_ event: NSEvent) -> CGPoint {
        geometry.sourcePoint(convert(event.locationInWindow, from: nil))
    }

    private func movePointer(_ event: NSEvent) {
        let before = selection.target
        selection.movePointer(to: source(event))
        if before != selection.target { refresh() }
    }

    private var dimensions: String {
        "\(selection.crop == nil ? "Display" : "Crop") \(readout)"
    }

    private static let cornerHint = "Press Shift-Return to set a corner"
    private static let cornerHintWidth = ceil((cornerHint as NSString).size(withAttributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
    ]).width) + 24

    // A mouse down here belongs to the live dialog. Keep dimensions during an
    // existing drag (which AppKit delivers to us) and once the choice is made.
    private var needsCornerHint: Bool {
        guard selection.phase == .aiming || selection.phase == .placing else { return false }
        return authenticationFrames.contains { $0.contains(geometry.viewPoint(selection.target)) }
    }

    var guideText: String {
        if mode == .region { return needsCornerHint ? Self.cornerHint : readout }
        if mode == .window, !locked, let targetRect, authenticationFrames.contains(targetRect.intersection(bounds)) {
            return "Press Return to capture"
        }
        return targetDescription
    }

    private var readout: String {
        guard let crop = selection.crop else { return "\(image.width) × \(image.height) px" }
        return "\(Int(crop.width)) × \(Int(crop.height)) px"
    }

    private func refresh() {
        failure = nil
        setAccessibilityValue(mode == .region ? dimensions : targetDescription)
        window?.invalidateCursorRects(for: self)
        controls.isHidden = !isActiveDisplay || copiesText || !aiming
        // The after-capture bar: from the moment a target is ready, hidden while a handle or the box is
        // dragged. A new target starts the gold on the remembered button.
        if ready, !wasReady, regionDrag == nil { actions.startOver() }
        wasReady = ready
        actions.isHidden = !isActiveDisplay || !ready || regionDrag != nil
        let area = mode == .region ? selection.crop.map(geometry.viewRect) : targetRect
        if !actions.isHidden, let area {
            actions.describe(size: mode == .region ? readout : targetDescription, origin: originTitle)
            actions.frame = actionPlacement(around: area)
            actions.bounds = CGRect(origin: .zero, size: actions.fittingSize)
        }
        let controlsSize = fitted(controls.fittingSize)
        let bottom = CGRect(x: (bounds.width - controlsSize.width) / 2,
                            y: bounds.maxY - controlsSize.height - 14, width: controlsSize.width, height: controlsSize.height)
        // Along the bottom; at the top only while aiming a region below it.
        let point = geometry.viewPoint(selection.target)
        let aimsBelow = mode == .region && point.y > bottom.maxY && (bottom.minX...bottom.maxX).contains(point.x)
        controls.frame = aimsBelow ? CGRect(x: bottom.minX, y: 14, width: bottom.width, height: bottom.height) : bottom
        controls.bounds = CGRect(origin: .zero, size: controls.fittingSize)
        needsDisplay = true
    }

    private func positions(_ box: CGRect) -> [CGPoint] {
        [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
         CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY),
         CGPoint(x: box.midX, y: box.minY), CGPoint(x: box.maxX, y: box.midY),
         CGPoint(x: box.midX, y: box.maxY), CGPoint(x: box.minX, y: box.midY)]
    }

    private func drawHandles(_ box: CGRect, context: CGContext) {
        let a = geometry.viewPoint(selection.first)
        let b = geometry.viewPoint(selection.second)
        for (index, point) in positions(box).enumerated() where point != a && point != b {
            let width: CGFloat = index < 4 ? 12 : index.isMultiple(of: 2) ? 22 : 8
            let height: CGFloat = index < 4 ? 12 : index.isMultiple(of: 2) ? 8 : 22
            let handle = CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
            context.setFillColor(Self.lightStroke.cgColor)
            context.fill(handle)
            context.setStrokeColor(Self.darkStroke.cgColor)
            context.setLineWidth(2)
            context.stroke(handle)
        }
    }

    func targetOutline(_ rect: CGRect) -> CGRect {
        let box = rect.intersection(bounds)
        if authenticationFrames.contains(box) {
            return box.insetBy(dx: -4, dy: -4).intersection(bounds.insetBy(dx: 2, dy: 2))
        }
        return box.insetBy(dx: 2, dy: 2)
    }

    private func drawTarget(_ rect: CGRect, context: CGContext) {
        context.saveGState()
        let box = targetOutline(rect)
        defer { context.restoreGState() }
        guard box.width > 0, box.height > 0 else { return }
        if locked {
            let shade = CGMutablePath()
            shade.addRect(bounds)
            shade.addRect(box)
            context.addPath(shade)
            context.setFillColor(Self.darkStroke.withAlphaComponent(0.50).cgColor)
            context.drawPath(using: .eoFill)
        } else {
            context.setLineDash(phase: 0, lengths: [8, 5])
        }
        context.setLineWidth(3)
        context.setStrokeColor(Self.darkStroke.cgColor)
        context.stroke(box)
        context.setLineWidth(1)
        context.setStrokeColor(Self.lightStroke.cgColor)
        context.stroke(box)
        if locked {
            context.setLineWidth(4)
            context.setStrokeColor(Self.gold.cgColor)
            for (i, point) in positions(box).prefix(4).enumerated() {
                let x: CGFloat = i == 0 || i == 3 ? 14 : -14
                let y: CGFloat = i < 2 ? 14 : -14
                context.move(to: CGPoint(x: point.x + x, y: point.y))
                context.addLine(to: point)
                context.addLine(to: CGPoint(x: point.x, y: point.y + y))
                context.strokePath()
            }
        }
        let width = min(450, bounds.width - 16)
        let labelX = min(bounds.maxX - width - 8, max(8, box.midX - width / 2))
        let below = authenticationFrames.contains(rect.intersection(bounds)) ? box.maxY + 4 : box.minY + 8
        let labelY = box.minY > 30 ? box.minY - 30 : below
        label(guideText, in: CGRect(x: labelX, y: labelY, width: width, height: 26), size: 16)
    }

    /// The lens and its size sit diagonally off the target, in the first quadrant clear of the selection
    /// and the after-capture bar. The bar never covers either: when every quadrant meets the bar, the
    /// nearest one slides just past the bar's edge, keeping clear of the target itself.
    private func lensPlacement(around center: CGPoint) -> (lens: CGRect, label: CGRect) {
        let normal = preferredLensPlacement(around: center)
        guard !authenticationFrames.isEmpty else { return normal }
        let area = selection.showsLens ? normal.lens.union(normal.label) : normal.label
        let usable = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        for dialog in authenticationFrames where dialog.intersects(area) {
            let shifts = [CGPoint(x: dialog.minX - Self.clearance - area.maxX, y: 0),
                          CGPoint(x: dialog.maxX + Self.clearance - area.minX, y: 0),
                          CGPoint(x: 0, y: dialog.minY - Self.clearance - area.maxY),
                          CGPoint(x: 0, y: dialog.maxY + Self.clearance - area.minY)]
            for shift in shifts {
                let moved = area.offsetBy(dx: shift.x, dy: shift.y)
                guard usable.contains(moved), !moved.contains(center),
                      actions.isHidden || !actions.frame.intersects(moved),
                      !authenticationFrames.contains(where: { $0.intersects(moved) }) else { continue }
                return (normal.lens.offsetBy(dx: shift.x, dy: shift.y), normal.label.offsetBy(dx: shift.x, dy: shift.y))
            }
        }
        return normal
    }

    private func preferredLensPlacement(around center: CGPoint) -> (lens: CGRect, label: CGRect) {
        let size = Self.lensSize
        let outside = size + 2 * Self.rim
        let labelWidth: CGFloat = needsCornerHint ? Self.cornerHintWidth : (selection.showsLens ? outside : 184)
        let labelHeight: CGFloat = 26
        let usable = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        let quadrants: [(CGFloat, CGFloat)] = [(-1, 1), (1, 1), (-1, -1), (1, -1)]
        let crop = selection.crop.map(geometry.viewRect)
        let aim = CGRect(x: center.x - 10, y: center.y - 10, width: 20, height: 20)
        var firstFit: (CGRect, CGRect)?
        var clearOfBar: (CGRect, CGRect)?
        var moved: (placement: (CGRect, CGRect), clearOfCrop: Bool, distance: CGFloat)?
        let bar = actions.isHidden ? nil : actions.frame
        for (x, y) in quadrants {
            let offset = outside / 2 + Self.clearance
            let position = CGPoint(x: center.x + x * offset, y: center.y + y * offset)
            let outer = CGRect(x: position.x - outside / 2, y: position.y - outside / 2, width: outside, height: outside)
            let pillY = y > 0 ? outer.maxY - 4 : outer.minY + 4 - labelHeight
            let pill = selection.showsLens
                ? CGRect(x: position.x - labelWidth / 2, y: pillY, width: labelWidth, height: labelHeight)
                : CGRect(x: x > 0 ? center.x + 16 : center.x - 16 - labelWidth,
                         y: y > 0 ? center.y + 16 : center.y - 16 - labelHeight, width: labelWidth, height: labelHeight)
            let occupied = selection.showsLens ? outer.union(pill) : pill
            let clamped = selection.showsLens
                ? CGRect(x: min(max(usable.minX, pill.minX), usable.maxX - labelWidth), y: pillY, width: labelWidth, height: labelHeight)
                : pill
            if usable.contains(clamped) && (!selection.showsLens || usable.contains(outer)) {
                let placement = (outer.insetBy(dx: Self.rim, dy: Self.rim), clamped)
                let space = selection.showsLens ? outer.union(clamped) : clamped
                // The lens and its size keep clear of the selection and of the after-capture bar.
                if crop?.intersects(space) != true, bar?.intersects(space) != true { return placement }
                if clearOfBar == nil, bar?.intersects(space) != true { clearOfBar = placement }
                if firstFit == nil { firstFit = placement }
            }
            guard let bar else { continue }
            let shifts = [CGPoint(x: 0, y: bar.minY - Self.clearance - occupied.maxY),
                          CGPoint(x: 0, y: bar.maxY + Self.clearance - occupied.minY),
                          CGPoint(x: bar.minX - Self.clearance - occupied.maxX, y: 0),
                          CGPoint(x: bar.maxX + Self.clearance - occupied.minX, y: 0)]
            for shift in shifts {
                let space = occupied.offsetBy(dx: shift.x, dy: shift.y)
                guard usable.contains(space), !space.intersects(bar), !space.intersects(aim) else { continue }
                let clearOfCrop = crop?.intersects(space) != true
                let distance = hypot(shift.x, shift.y)
                if let best = moved, best.clearOfCrop && !clearOfCrop || best.clearOfCrop == clearOfCrop && best.distance <= distance {
                    continue
                }
                moved = ((outer.insetBy(dx: Self.rim, dy: Self.rim).offsetBy(dx: shift.x, dy: shift.y),
                          pill.offsetBy(dx: shift.x, dy: shift.y)), clearOfCrop, distance)
            }
        }
        if let clearOfBar { return clearOfBar }
        if let moved { return moved.placement }
        if let firstFit { return firstFit }
        let lens = CGRect(x: usable.midX - size / 2, y: usable.minY + Self.rim, width: size, height: size)
        return (lens, CGRect(x: usable.midX - labelWidth / 2, y: lens.maxY - 2, width: labelWidth, height: labelHeight))
    }

    /// Where the lens and the size readout are drawn now (for the tests).
    var lensAndReadout: (lens: CGRect, label: CGRect) { lensPlacement(around: geometry.viewPoint(selection.target)) }

    /// Round 119: centered under the target, 14 pt away; above it when there is no room below; inside
    /// it along its bottom when neither fits. For a display, bottom center where the capture bar was.
    private func actionPlacement(around box: CGRect) -> CGRect {
        let size = fitted(actions.fittingSize)
        let x = min(max(8, box.midX - size.width / 2), bounds.width - size.width - 8)
        let room = bounds.insetBy(dx: 6, dy: 6)
        let rows = mode == .display ? [bounds.maxY - 14 - size.height]
            : [box.maxY + 14, box.minY - 14 - size.height, box.maxY - 14 - size.height, (bounds.height - size.height) / 2]
        let alternatives = rows + authenticationFrames.flatMap { [$0.maxY + 14, $0.minY - 14 - size.height] }
        let y = alternatives.first { y in
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            return room.contains(frame) && !authenticationFrames.contains(where: { $0.intersects(frame) })
        } ?? rows[rows.count - 1]
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// A bar wider than the display, less 8 pt each side, is scaled down to fit; never up.
    private func fitted(_ size: CGSize) -> CGSize {
        let scale = min(1, (bounds.width - 16) / max(1, size.width))
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    private func paint(_ bitmap: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(bitmap, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private func crosshair(at point: CGPoint, context: CGContext) {
        let line = 1 / (window?.backingScaleFactor ?? 1)
        for start in stride(from: bounds.minY, to: bounds.maxY, by: 14) {
            vertical(point.x, start, min(start + 9, bounds.maxY), in: context, thickness: line)
        }
        for start in stride(from: bounds.minX, to: bounds.maxX, by: 14) {
            horizontal(point.y, start, min(start + 9, bounds.maxX), in: context, thickness: line)
        }
        vertical(point.x, point.y - 5, point.y + 5, in: context, thickness: line)
        horizontal(point.y, point.x - 5, point.x + 5, in: context, thickness: line)
        // The heavier ticks make each arm easy to find while keeping the intersection fine.
        vertical(point.x, point.y - 80, point.y - 33, in: context, thickness: 1.5)
        vertical(point.x, point.y + 33, point.y + 80, in: context, thickness: 1.5)
        horizontal(point.y, point.x - 80, point.x - 33, in: context, thickness: 1.5)
        horizontal(point.y, point.x + 33, point.x + 80, in: context, thickness: 1.5)
    }

    private func vertical(_ x: CGFloat, _ top: CGFloat, _ bottom: CGFloat, in context: CGContext, thickness: CGFloat) {
        let edge = min(thickness, 1 / (window?.backingScaleFactor ?? 1))
        context.setFillColor(Self.guideEdge.withAlphaComponent(0.8).cgColor)
        context.fill(CGRect(x: x - edge, y: top, width: edge, height: bottom - top))
        context.setFillColor(Self.guide.cgColor)
        context.fill(CGRect(x: x, y: top, width: thickness, height: bottom - top))
    }

    private func horizontal(_ y: CGFloat, _ left: CGFloat, _ right: CGFloat, in context: CGContext, thickness: CGFloat) {
        let edge = min(thickness, 1 / (window?.backingScaleFactor ?? 1))
        context.setFillColor(Self.guideEdge.withAlphaComponent(0.8).cgColor)
        context.fill(CGRect(x: left, y: y - edge, width: right - left, height: edge))
        context.setFillColor(Self.guide.cgColor)
        context.fill(CGRect(x: left, y: y, width: right - left, height: thickness))
    }

    private func drawCorners(at target: CGPoint, context: CGContext) {
        let fixed = geometry.viewPoint(selection.active == .first ? selection.second : selection.first)
        let ring = CGRect(x: fixed.x - 6, y: fixed.y - 6, width: 12, height: 12)
        context.setStrokeColor(Self.lightStroke.cgColor)
        context.setLineWidth(5)
        context.strokeEllipse(in: ring)
        context.setStrokeColor(Self.darkStroke.cgColor)
        context.setLineWidth(2.5)
        context.strokeEllipse(in: ring)

        var x: CGFloat = target.x >= fixed.x ? 1 : -1
        var y: CGFloat = target.y >= fixed.y ? 1 : -1
        if !(0...bounds.width).contains(target.x + x * 9) { x *= -1 }
        if !(0...bounds.height).contains(target.y + y * 9) { y *= -1 }
        let corners: [CGPoint] = [CGPoint(x: -18, y: 4), CGPoint(x: 4, y: 4), CGPoint(x: 4, y: -18),
                                  CGPoint(x: 9, y: -18), CGPoint(x: 9, y: 9), CGPoint(x: -18, y: 9)]
        let path = CGMutablePath()
        path.addLines(between: corners.map { CGPoint(x: target.x + $0.x * x, y: target.y + $0.y * y) })
        path.closeSubpath()
        context.addPath(path)
        context.setStrokeColor(Self.lightStroke.cgColor)
        context.setLineWidth(4)
        context.strokePath()
        context.addPath(path)
        context.setStrokeColor(Self.darkStroke.cgColor)
        context.setLineWidth(2)
        context.strokePath()
        context.addPath(path)
        context.setFillColor(Self.guide.cgColor)
        context.fillPath()
    }

    private func drawLens(in rect: CGRect, context: CGContext) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let cell = Self.cell
        let count = Int(ceil(rect.width / (2 * cell)))
        let point = selection.target
        let wanted = CGRect(x: point.x - count, y: point.y - count, width: 2 * count, height: 2 * count)
        let available = wanted.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.saveGState()
        context.addEllipse(in: rect)
        context.clip()
        context.setFillColor(lensGround.cgColor)
        context.fill(rect)
        context.setStrokeColor(border.withAlphaComponent(0.5).cgColor)
        context.setLineWidth(1)
        for offset in stride(from: -rect.width, to: rect.width, by: 7) {
            context.move(to: CGPoint(x: rect.minX + offset, y: rect.maxY))
            context.addLine(to: CGPoint(x: rect.minX + offset + rect.width, y: rect.minY))
        }
        context.strokePath()
        if !available.isEmpty, let sample = image.cropping(to: available) {
            paint(sample, in: CGRect(x: center.x + (available.minX - CGFloat(point.x)) * cell,
                                     y: center.y + (available.minY - CGFloat(point.y)) * cell,
                                     width: available.width * cell, height: available.height * cell), context: context)
            drawCellEdges(sample, sourceRect: available, at: center, context: context)
        }
        vertical(center.x, rect.minY, rect.maxY, in: context, thickness: 1.5)
        horizontal(center.y, rect.minX, rect.maxX, in: context, thickness: 1.5)
        context.restoreGState()
        context.setStrokeColor(Self.lightStroke.cgColor)
        context.setLineWidth(Self.rim)
        context.strokeEllipse(in: rect.insetBy(dx: -Self.rim / 2, dy: -Self.rim / 2))
        context.setStrokeColor(Self.readoutSurface.cgColor)
        context.setLineWidth(1)
        context.strokeEllipse(in: rect.insetBy(dx: -Self.rim, dy: -Self.rim))
    }

    private func drawCellEdges(_ sample: CGImage, sourceRect: CGRect, at center: CGPoint, context: CGContext) {
        let width = sample.width
        let height = sample.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let point = selection.target
        let cell = Self.cell
        let line = 1 / (window?.backingScaleFactor ?? 1)
        pixels.withUnsafeMutableBytes { bytes in
            guard let color = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: bytes.baseAddress, width: width, height: height,
                                         bitsPerComponent: 8, bytesPerRow: width * 4, space: color,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            bitmap.draw(sample, in: CGRect(x: 0, y: 0, width: width, height: height))
            for row in 0..<height {
                for column in 0..<width {
                    let index = (row * width + column) * 4
                    let red = Self.linear(bytes[index]), green = Self.linear(bytes[index + 1]), blue = Self.linear(bytes[index + 2])
                    let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
                    let darken = luminance >= 0.18
                    let target = darken ? (luminance + 0.05) / 3.05 - 0.05 : (luminance + 0.05) * 3.05 - 0.05
                    let fraction = darken ? target / luminance : (target - luminance) / (1 - luminance)
                    func edge(_ value: Double) -> CGFloat {
                        Self.encoded(darken ? value * fraction : value + (1 - value) * fraction)
                    }
                    let x = center.x + (sourceRect.minX + CGFloat(column - point.x)) * cell
                    let y = center.y + (sourceRect.minY + CGFloat(row - point.y)) * cell
                    context.setFillColor(NSColor(srgbRed: edge(red), green: edge(green), blue: edge(blue), alpha: 1).cgColor)
                    context.fill(CGRect(x: x, y: y + cell - line, width: cell, height: line))
                    context.fill(CGRect(x: x + cell - line, y: y, width: line, height: cell))
                }
            }
        }
    }

    private nonisolated static func linear(_ byte: UInt8) -> Double {
        let component = Double(byte) / 255
        return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
    private nonisolated static func encoded(_ value: Double) -> CGFloat {
        value <= 0.0031308 ? 12.92 * value : 1.055 * pow(value, 1 / 2.4) - 0.055
        }

    private func label(_ title: String, in rect: CGRect, size: CGFloat, compact: Bool = false) {
        let radius: CGFloat = compact ? 6 : 17
        (compact ? Self.readoutSurface : surface).setFill()
        let pill = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        pill.fill()
        (compact ? Self.guideEdge : border).setStroke()
        pill.lineWidth = 1
        pill.stroke()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let text = title as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: compact ? NSColor.white : ink, .font: font, .paragraphStyle: paragraph
        ]
        let height = text.size(withAttributes: attributes).height
        text.draw(in: CGRect(x: rect.minX + 4, y: rect.midY - height / 2, width: rect.width - 8, height: height), withAttributes: attributes)
    }
}
