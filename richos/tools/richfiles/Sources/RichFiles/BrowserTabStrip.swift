import AppKit
import SwiftUI

/// Round 162's tab strip (CEO 2026-12-21), drawn from `BrowserTabStripLayout`. Everything around it is the app
/// as it was, and so are the tabs' parts (folder icon, name, close button on every tab, the selected tab's pane
/// color and gold bar), laid out to the round's measurements; what is new is where the tabs are drawn, the two
/// counts and how they move.
struct BrowserTabStrip: View {
    @ObservedObject var model: BrowserModel
    let scale: CGFloat
    /// Chooses a tab (and its pane), as a press on it does.
    let choose: (UUID) -> Void

    @StateObject private var layout = BrowserTabStripLayout()
    @Environment(\.colorScheme) private var scheme
    @State private var natural: [UUID: CGFloat] = [:]
    @State private var width: CGFloat = 0
    @State private var hovered: UUID?

    static let space = "richfiles-tab-strip"
    private var palette: BrowserPalette { BrowserPalette(scheme) }
    private var height: CGFloat { 36 * scale }
    private var metrics: BrowserTabStripLayout.Metrics { .scaled(scale) }

    private struct Input: Equatable {
        let order: [UUID]
        let selected: UUID
        let natural: [UUID: CGFloat]
        let width: CGFloat
        let scale: CGFloat
    }

    private var input: Input {
        Input(order: model.tabs.map(\.id), selected: model.currentTabID, natural: natural, width: width, scale: scale)
    }

    var body: some View {
        let frame = layout.frame
        ZStack(alignment: .topLeading) {
            viewport(frame)
            CountButton(leading: true, hidden: frame.hiddenLeading, overflow: frame.overflow, bump: frame.bumpLeading,
                        width: metrics.count, height: height) { layout.page(-1) }
            CountButton(leading: false, hidden: frame.hiddenTrailing, overflow: frame.overflow, bump: frame.bumpTrailing,
                        width: metrics.count, height: height) { layout.page(1) }
                .offset(x: frame.trailingCountX)
            Button { model.newTab() } label: {
                Image(systemName: "plus").foregroundStyle(palette.muted)
            }
            .buttonStyle(BrowserButtonStyle())
            .frame(width: metrics.plus, height: height)
            .accessibilityLabel("New Tab")
            .help("New Tab")
            .offset(x: frame.plusX)
        }
        // Never wider than it is given: the scrolling part has a fixed width, which would otherwise hold the strip at
        // its last width when the window narrows, and the + and the last tab would go past the window's edge.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: TabStripWidth.self, value: geometry.size.width)
            }
        }
        .background(alignment: .topLeading) { measurement }
        .background(TabStripWheel(layout: layout))
        .onPreferenceChange(TabStripWidth.self) { width = $0 }
        .onPreferenceChange(TabNaturalWidths.self) { natural = $0 }
        .onAppear {
            layout.select = choose
            layout.move = { [weak model] id, index in model?.moveTab(id, to: index) }
            sync()
        }
        .onChange(of: input) { _ in sync() }
    }

    private func sync() {
        layout.update(order: model.tabs.map(\.id), selected: model.currentTabID, natural: natural, width: width,
                      metrics: metrics)
    }

    // MARK: - The scrolling tabs

    private func viewport(_ frame: BrowserTabStripLayout.Frame) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.tabs) { tab in
                if let place = frame.tabs[tab.id] {
                    tabView(tab, place)
                        .offset(x: place.x, y: 5)
                        .zIndex(place.lifted ? 4 : (place.held != nil || place.returning) ? 3
                                : tab.id == model.currentTabID ? 2 : 0)
                }
            }
            shade(leading: true).opacity(frame.shadeLeading ? 1 : 0)
                .animation(.linear(duration: 0.15), value: frame.shadeLeading)
                .offset(x: frame.clipLeading, y: 5).zIndex(1)
            shade(leading: false).opacity(frame.shadeTrailing ? 1 : 0)
                .animation(.linear(duration: 0.15), value: frame.shadeTrailing)
                .offset(x: frame.clipTrailing - 18, y: 5).zIndex(1)
        }
        // 5 px above the tabs belong to the viewport so a lifted tab's shadow is not cut there.
        .frame(width: max(0, frame.viewportWidth), height: height + 5, alignment: .topLeading)
        .clipped()
        .coordinateSpace(name: Self.space)
        .offset(x: frame.viewportX, y: -5)
    }

    private func shade(leading: Bool) -> some View {
        LinearGradient(colors: [palette.chrome, palette.chrome.opacity(0)],
                       startPoint: leading ? .leading : .trailing, endPoint: leading ? .trailing : .leading)
            .frame(width: 18, height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func tabView(_ tab: BrowserTab, _ place: BrowserTabStripLayout.TabFrame) -> some View {
        let current = tab.id == model.currentTabID
        let raised = current || place.lifted
        // The round's tab: rounded at the top only; lifted, it is rounded all round.
        let shape = TabShape(radius: 6, bottom: place.lifted)
        return tabContent(tab, current: current, closable: model.tabs.count > 1, live: true)
            .frame(width: place.width, height: height, alignment: .leading)
            .background {
                if let held = place.held {
                    // The held tab's shadow falls only on its inner side (round 162 `--hold-l`/`--hold-r`).
                    Rectangle().fill(palette.pane).padding(5)
                        .shadow(color: holdShadow, radius: 4.5, x: held == .leading ? 7 : -7)
                }
            }
            .background(raised ? palette.pane : hovered == tab.id ? palette.hover : .clear, in: shape)
            .overlay(alignment: .top) {
                if current {
                    Capsule().fill(palette.signal).frame(height: 3).padding(.horizontal, 7)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: place.held == .leading ? .trailing : .leading) {
                if place.held != nil {
                    Rectangle().fill(palette.controlLine).frame(width: 1).allowsHitTesting(false)
                }
            }
            .shadow(color: place.lifted ? liftShadow.0 : .clear, radius: 12, y: 10)
            .shadow(color: place.lifted ? liftShadow.1 : .clear, radius: 3, y: 2)
            // At rest a tab that is not wholly inside the strip is not drawn; while the tabs move it slides
            // under the edge. Never cut: the held tab and the dragged one.
            .mask(alignment: .topLeading) {
                let cut = place.cutLeading > 0 || place.cutTrailing > 0
                Rectangle()
                    .frame(width: cut ? place.visibleWidth : place.width + 80, height: height + 80)
                    .offset(x: cut ? place.cutLeading : -40, y: -40)
            }
            .opacity(place.hidden ? 0 : 1)
            // A tab that is not drawn takes no pointer, keyboard focus or VoiceOver either: the counts
            // say how many there are and bring them into view.
            .allowsHitTesting(!place.hidden)
            .disabled(place.hidden)
            .accessibilityHidden(place.hidden)
            .help(tab.folder.path)
            .onHover { inside in
                if inside { hovered = tab.id } else if hovered == tab.id { hovered = nil }
            }
            .transition(.opacity.animation(.easeOut(duration: 0.14)))
    }

    /// Press, drag and release anywhere on a tab but its close button: chosen on press, lifted past 4 px.
    private func press(_ id: UUID) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                layout.pointerDown(on: id, at: value.startLocation.x)
                layout.pointerMoved(to: value.location.x)
            }
            .onEnded { value in layout.pointerUp(movedBy: value.translation.width) }
    }

    /// A tab's folder icon, name and close button, laid out as round 162 measures them: 12, the 18 px icon,
    /// 6, the name, 6, the 18 px close button, 12. The name is a button, as before, so the keyboard and
    /// VoiceOver choose a tab with it; the close button sits outside the press, so pressing it never
    /// chooses the tab it closes.
    @ViewBuilder
    private func tabContent(_ tab: BrowserTab, current: Bool, closable: Bool, live: Bool = false) -> some View {
        let name = HStack(spacing: 6) {
            Image(systemName: "folder.fill").foregroundStyle(palette.folder).frame(width: 18 * scale)
            Text(tab.title).lineLimit(1).truncationMode(.tail)
                .fontWeight(current ? .semibold : .regular)
        }
        .padding(.leading, 12)
        .padding(.trailing, closable ? 6 : 12)
        let close = Image(systemName: "xmark").font(.system(size: 10)).frame(width: 18, height: 18)
        if live {
            HStack(spacing: 0) {
                Button { choose(tab.id) } label: {
                    name.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(current ? .isSelected : [])
                .simultaneousGesture(press(tab.id))
                if closable {
                    Button { model.closeTab(tab.id) } label: { close.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close \(tab.title) tab")
                    // The 12 px after the close button are the tab's too.
                    Color.clear.frame(width: 12).frame(maxHeight: .infinity).contentShape(Rectangle())
                        .gesture(press(tab.id))
                }
            }
        } else {
            HStack(spacing: 0) {
                name
                if closable { close; Color.clear.frame(width: 12) }
            }
        }
    }

    /// Each tab's natural width, measured with its name in the selected weight so choosing a tab never resizes it.
    private var measurement: some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.tabs) { tab in
                tabContent(tab, current: true, closable: model.tabs.count > 1)
                    .fixedSize()
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: TabNaturalWidths.self, value: [tab.id: geometry.size.width])
                        }
                    }
            }
        }
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var liftShadow: (Color, Color) {
        scheme == .dark
            ? (Color.black.opacity(0.6), Color.black.opacity(0.5))
            : (Self.inkShadow.opacity(0.30), Self.inkShadow.opacity(0.22))
    }

    private var holdShadow: Color { scheme == .dark ? Color.black.opacity(0.75) : Self.inkShadow.opacity(0.34) }

    private static let inkShadow = Color(red: 12 / 255, green: 19 / 255, blue: 34 / 255)
}

/// The count at one end of the strip: "‹ 4" is four tabs out of sight to the left. A press brings the next
/// screenful of them into view; it pulses when the number goes up. With nothing hidden on its side it shows
/// only a dimmed arrow and does nothing: an inactive control, which WCAG exempts (it carries no number).
private struct CountButton: View {
    let leading: Bool
    let hidden: Int
    let overflow: Bool
    let bump: Int
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hover = false
    @State private var flash = false

    var body: some View {
        let palette = BrowserPalette(scheme)
        let side = leading ? "left" : "right"
        let noun = hidden == 1 ? "tab" : "tabs"
        Button(action: action) {
            HStack(spacing: 1) {
                if leading { Chevron(leading: true) }
                if hidden > 0 { Text("\(hidden)").fontWeight(.semibold).monospacedDigit() }
                if !leading { Chevron(leading: false) }
            }
            .foregroundStyle(palette.ink)
            .frame(width: width, height: 30)
            .background(flash ? palette.selected : hover ? palette.hover : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .frame(width: width, height: height)
        .opacity(!overflow ? 0 : hidden == 0 ? 0.32 : 1)
        .animation(.linear(duration: 0.15), value: overflow)
        .animation(.linear(duration: 0.15), value: hidden == 0)
        .allowsHitTesting(overflow && hidden > 0)
        // Inactive, it takes no keyboard focus either.
        .disabled(!(overflow && hidden > 0))
        .help(hidden > 0 ? "\(hidden) more \(noun) to the \(side)" : "")
        .accessibilityLabel(hidden > 0 ? "Show the \(hidden) \(noun) to the \(side)" : "No tabs to the \(side)")
        .accessibilityHidden(!overflow)
        .onChange(of: bump) { _ in
            withAnimation(.easeOut(duration: 0.128)) { flash = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.128) {
                withAnimation(.easeOut(duration: 0.192)) { flash = false }
            }
        }
    }
}

/// The round's chevron: a 14 px arrow drawn with a 1.9 stroke on an 18-unit grid.
private struct Chevron: View {
    let leading: Bool

    var body: some View {
        Canvas { context, size in
            let k = size.width / 18
            var path = Path()
            if leading {
                path.move(to: CGPoint(x: 11 * k, y: 3.8 * k))
                path.addLine(to: CGPoint(x: 5.8 * k, y: 9 * k))
                path.addLine(to: CGPoint(x: 11 * k, y: 14.2 * k))
            } else {
                path.move(to: CGPoint(x: 7 * k, y: 3.8 * k))
                path.addLine(to: CGPoint(x: 12.2 * k, y: 9 * k))
                path.addLine(to: CGPoint(x: 7 * k, y: 14.2 * k))
            }
            context.stroke(path, with: .foreground,
                           style: StrokeStyle(lineWidth: 1.9 * k, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }
}

/// A tab's ground: rounded at the top only (round 162 `.ntab`), or all round while it is lifted (`.lift`).
private struct TabShape: Shape {
    let radius: CGFloat
    let bottom: Bool

    func path(in rect: CGRect) -> Path {
        if bottom { return RoundedRectangle(cornerRadius: radius).path(in: rect) }
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addArc(center: CGPoint(x: rect.minX + radius, y: rect.minY + radius), radius: radius,
                    startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.maxX - radius, y: rect.minY + radius), radius: radius,
                    startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

private struct TabStripWidth: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct TabNaturalWidths: PreferenceKey {
    static var defaultValue: [UUID: CGFloat] = [:]
    static func reduce(value: inout [UUID: CGFloat], nextValue: () -> [UUID: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The wheel and the trackpad over the strip. SwiftUI on macOS 13 has no wheel events, so this watches the
/// window's scroll events (as the List view's sideways wheel does) and hands the ones over the strip to it.
private struct TabStripWheel: NSViewRepresentable {
    let layout: BrowserTabStripLayout

    func makeNSView(context: Context) -> WheelView {
        let view = WheelView()
        view.layout = layout
        return view
    }

    func updateNSView(_ view: WheelView, context: Context) { view.layout = layout }

    final class WheelView: NSView {
        weak var layout: BrowserTabStripLayout?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                let wheel = Wheel(window: event.windowNumber, at: event.locationInWindow, dx: event.scrollingDeltaX,
                                  dy: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
                let taken = MainActor.assumeIsolated { self?.handle(wheel) == true }
                return taken ? nil : event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private struct Wheel: Sendable {
            let window: Int
            let at: NSPoint
            let dx: CGFloat
            let dy: CGFloat
            let precise: Bool
        }

        private func handle(_ wheel: Wheel) -> Bool {
            guard let layout, let window, wheel.window == window.windowNumber, !isHiddenOrHasHiddenAncestor,
                  window.attachedSheet == nil, bounds.contains(convert(wheel.at, from: nil)) else { return false }
            // AppKit's deltas move content; the strip's offset moves the other way, as a web page's does.
            return layout.wheel(dx: -wheel.dx, dy: -wheel.dy, precise: wheel.precise)
        }
    }
}
