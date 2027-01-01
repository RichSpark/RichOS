import SwiftUI
import RichOSCore

/// Round 175 uses the app's own company choices, chat list and type.
struct ShareSheetView: View {
    @Bindable var model: ShareModel
    @Environment(\.palette) private var palette
    @FocusState private var captionFocused: Bool
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        ZStack(alignment: .top) {
            GroundBackground()
            VStack(spacing: 0) {
                Capsule().fill(palette.ink.opacity(0.35)).frame(width: 40, height: 5).padding(.bottom, 10)
                    .accessibilityHidden(true)
                switch model.phase {
                case .loading:
                    Color.clear.frame(height: 48)
                case .unpaired:
                    unpaired
                case .failed(let reason):
                    failed(reason)
                case .compose, .sending, .done:
                    if let directory = model.context.directory, model.pane != .compose {
                        ShareChooser(model: model, directory: directory)
                            .padding(.horizontal, -18)
                    } else {
                        compose.padding(.bottom, captionFocused ? 5 : 16)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 10)
            .padding(.horizontal, 18)
        }
    }

    // MARK: compose (and the confirmation drawn over it)

    private var isSending: Bool {
        if case .compose = model.phase { return false }
        return true
    }

    private var compose: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                header
                if size.isAccessibilitySize {
                    ScrollView { content }
                } else {
                    content
                }
            }
            .allowsHitTesting(!isSending)
            .accessibilityHidden(isDone)
            // `.sx.sending`: the content fades and scales to 0.96 over 180 ms.
            .opacity(isDone ? 0 : 1)
            .scaleEffect(isDone ? 0.96 : 1)
            .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.18), value: isDone)
            if case .done(let outcome) = model.phase {
                ShareConfirmation(outcome: outcome)
                    .padding(.top, 56)
                    .padding(.horizontal, 28)
            }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if let address = model.destination {
                Button {
                    captionFocused = false
                    model.change()
                } label: {
                    ShareAddress(address: address, canChange: model.canChange)
                }
                .buttonStyle(.plain)
                .disabled(!model.canChange || isSending)
                .accessibilityIdentifier("share-change")
                .padding(.top, 6)
            }
            preview
            if let large = model.tooLarge {
                warning(large)
            } else {
                captionField
                if !captionFocused {
                    if model.destination == nil { destination }
                    else {
                        Text("The reply comes in RichConnect.")
                            .type(Typography.read).foregroundStyle(palette.inkSoft)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 14).padding(.horizontal, 4)
                    }
                }
            }
        }
    }

    private var isDone: Bool {
        if case .done = model.phase { return true }
        return false
    }

    private var header: some View {
        let layout = size >= .xxLarge ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(ZStackLayout())
        return layout {
            Text("Send to Rich")
                .type(Typography.Role(.serif, 24, style: .title2, tracking: -0.01))
                .foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
            HStack {
                Button { model.cancel() } label: { Text("Cancel") }
                    .buttonStyle(RButtonStyle(kind: .quiet))
                    .padding(.leading, -4)
                    .accessibilityIdentifier("share-cancel")
                Spacer()
                Button { captionFocused = false; model.send() } label: {
                    if model.phase == .sending {
                        ProgressView().tint(palette.onSignal).accessibilityLabel("Sending")
                    } else {
                        Text("Send")
                    }
                }
                .buttonStyle(RButtonStyle(kind: .primary, compact: true))
                .frame(minHeight: 44).contentShape(Rectangle())
                // `share-too-large`: Send is inactive at 45% (declared exemption, attachments NOTES).
                .opacity(model.tooLarge != nil ? 0.45 : 1)
                .disabled(!model.canSend)
                .accessibilityIdentifier("share-send")
            }
        }
        .frame(minHeight: 48)
    }

    @ViewBuilder private var preview: some View {
        let photos = model.previews.filter(\.isPhoto)
        if photos.isEmpty, let file = model.previews.first {
            ViewThatFits(in: .vertical) {
                FileCard(name: file.name, summary: FileCard.summary(file), bad: model.tooLarge != nil)
                    .fixedSize(horizontal: false, vertical: true).padding(.vertical, 16)
                FileCard(name: file.name, summary: FileCard.summary(file), bad: model.tooLarge != nil, compact: true)
                    .padding(.vertical, 8)
            }.layoutPriority(-1)
        } else {
            PhotoFan(photos: photos)
                .frame(minHeight: 0, idealHeight: 212, maxHeight: 212)
                .padding(.top, captionFocused ? 10 : 14)
                .padding(.bottom, captionFocused ? 12 : 16)
                .layoutPriority(-1)
        }
    }

    private var captionField: some View {
        TextField("", text: $model.caption, prompt: Text("Add a message").foregroundStyle(palette.inkSoft), axis: .vertical)
            .type(Typography.body)
            .foregroundStyle(palette.ink)
            .tint(palette.signal)
            .lineLimit(1...4)
            .focused($captionFocused)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(minHeight: 52)
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(palette.lineFaint, lineWidth: 1))
            .accessibilityLabel("Add a message")
            .accessibilityIdentifier("share-caption")
            .disabled(model.phase != .compose)
    }

    private var destination: some View {
        HStack(alignment: .center, spacing: 10) {
            IconView(.mac, size: 20).foregroundStyle(palette.ink)
            (Text("Goes to ") + Text("Rich on \(model.context.macName ?? "your Mac")").fontWeight(.semibold).foregroundColor(palette.ink)
                + Text(". The reply comes in RichConnect."))
                .type(Typography.read)
                .foregroundStyle(palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.top, 14)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }

    private func warning(_ large: (name: String, bytes: Int)) -> some View {
        HStack(alignment: .top, spacing: 10) {
            IconView(.alert, size: 20).foregroundStyle(palette.danger).padding(.top, 1)
            (Text("Too large to send.").fontWeight(.semibold).foregroundColor(palette.danger)
                + Text(" " + Self.tooLargeReason(bytes: large.bytes, limit: model.context.limits.maxFileBytes)))
                .type(Typography.read)
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.top, 12)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("share-too-large")
    }

    /// The reason under a too-large file. When the file rounds to the same size as the limit
    /// ("this one is 25 MB" beside "up to 25 MB") the numbers would contradict each other, so it
    /// says "just over that" instead.
    static func tooLargeReason(bytes: Int, limit: Int) -> String {
        let limitText = FileCard.megabytes(limit)
        let sizeText = FileCard.megabytes(bytes)
        let size = sizeText == limitText ? "just over that" : sizeText
        return "Rich can take files up to \(limitText) each; this one is \(size). Send a smaller part of it, or share it from your Mac."
    }

    // MARK: unpaired and failure

    private var unpaired: some View {
        VStack(spacing: 0) {
            MarkView().frame(width: 56, height: 56).padding(.bottom, 14)
            Text("Pair RichConnect with your Mac first")
                .type(Typography.Role(.serif, 28, style: .title1, lineHeight: 1.15))
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            // round 12 offers "Open RichOS to pair" here. A Share extension cannot open its own app
            // (no public API; UIApplication is unavailable to extensions), so the sheet says where
            // to go instead of offering a button that would do nothing (declared in the handoff).
            Text("Then anything you share here goes straight to Rich. Open RichConnect on this iPhone and scan the code on your Mac.")
                .type(Typography.read.lineHeight(1.45))
                .foregroundStyle(palette.inkSoft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 32 * 9)
                .padding(.top, 10)
                .padding(.bottom, 18)
            Button { model.cancel() } label: { Text("Close") }
                .buttonStyle(RButtonStyle(kind: .primary, tall: true, wide: true))
                .accessibilityIdentifier("share-close")
        }
        .padding(.top, 18)
        .padding(.horizontal, 10)
        .accessibilityIdentifier("share-unpaired")
    }

    private func failed(_ reason: String) -> some View {
        VStack(spacing: 0) {
            MarkView().frame(width: 56, height: 56).padding(.bottom, 14)
            Text(reason)
                .type(Typography.read.lineHeight(1.45))
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.center)
                .padding(.bottom, 18)
            Button { model.cancel() } label: { Text("Close") }
                .buttonStyle(RButtonStyle(kind: .primary, tall: true, wide: true))
                .accessibilityIdentifier("share-close")
        }
        .padding(.top, 18)
        .padding(.horizontal, 10)
        .accessibilityIdentifier("share-failed")
    }
}

private struct ShareAddress: View {
    let address: ShareDirectory.Destination
    let canChange: Bool
    @Environment(\.palette) private var p
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Group {
            if size >= .xxLarge {
                VStack(alignment: .leading, spacing: 6) {
                    label("Company")
                    company
                    label("Chat")
                    title
                }
            } else {
                Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow { label("Company"); company }
                    GridRow { label("Chat"); title }
                }
            }
        }
        .type(Typography.body.weight(600)).foregroundStyle(p.ink)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 13)
        .overlay(alignment: .top) { p.lineFaint.frame(height: 1) }
        .overlay(alignment: .bottom) { p.lineFaint.frame(height: 1) }
        .contentShape(Rectangle())
    }

    private func label(_ name: String) -> some View {
        Text(name).type(Typography.read).foregroundStyle(p.inkSoft).frame(minHeight: 23).fixedSize()
    }

    private var company: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(address.companyName).foregroundStyle(address.canSend ? p.ink : p.chatAccent)
                .overlay(alignment: .bottom) {
                    if !address.canSend { p.signal.frame(height: 1.5) }
                }
                .frame(maxWidth: .infinity, minHeight: 23, alignment: .leading)
            if canChange && address.canSend {
                Text("Change").type(Typography.read.weight(600))
                    .frame(minHeight: 23).fixedSize()
                    .overlay(alignment: .bottom) { p.signal.frame(height: 1.5) }
            }
        }
    }

    private var title: some View {
        Text(address.title).frame(maxWidth: .infinity, minHeight: 23, alignment: .leading)
    }
}

private struct ShareChooser: View {
    let model: ShareModel
    let directory: ShareDirectory
    @Environment(\.palette) private var p
    @State private var filter: String?
    @State private var searching = false
    @State private var search = ""
    @FocusState private var focused: Bool
    private var many: Bool { directory.companies.count > 1 }
    private var term: String? { searching ? search.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
    private var picking: Bool { model.pane == .companies }

    var body: some View {
        VStack(spacing: 0) {
            header
            if picking {
                ScrollView {
                    CompanyChoices(companies: directory.companies,
                                   current: model.destination?.local == true ? model.destination?.companyID : nil,
                                   choose: model.pick)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                }
            } else {
                if many && !searching {
                    CompanyTabs(companies: directory.companies, filter: filter, inset: 18, maxLabelWidth: 230) { filter = $0 }
                }
                let now = Date()
                let fresh = model.context.updatedAt.map { now.timeIntervalSince($0) < 60 } ?? false
                ChatRows(companies: directory.companies, chats: directory.chats,
                         rows: directory.list(company: filter, search: term), filter: filter,
                         now: now, online: fresh && model.context.online == true, waiting: directory.waiting,
                         search: term, canCreate: !directory.companies.isEmpty, current: model.destination?.id,
                         select: { filter = $0; closeSearch() },
                         open: { closeSearch(); model.choose($0) }) { EmptyView() }
                    .padding(.top, 4)
                    .overlay(alignment: .bottomTrailing) {
                        if !searching && !directory.companies.isEmpty {
                            NewChatButton { model.newChat(in: filter) }
                        }
                    }
            }
        }
        .buttonStyle(.plain).foregroundStyle(p.ink)
    }

    private func closeSearch() { focused = false; searching = false; search = "" }

    private var header: some View {
        HStack(spacing: 2) {
            Button { if searching { closeSearch() } else { model.back() } } label: {
                IconView(.chevL, size: 22, weight: 2.4).frame(width: 44, height: 48).contentShape(Rectangle())
            }.accessibilityLabel("Back").accessibilityIdentifier("share-back")
            if searching {
                HStack(spacing: 8) {
                    IconView(.find, size: 20)
                    TextField(many ? "Search chats and companies" : "Search chats", text: $search)
                        .type(Typography.read).focused($focused).autocorrectionDisabled()
                        .textInputAutocapitalization(.never).accessibilityLabel("Search").onAppear { focused = true }
                    Button { search = ""; focused = true } label: {
                        IconView(.close, size: 20).frame(width: 44, height: 48).contentShape(Rectangle())
                    }.accessibilityLabel("Clear")
                }.padding(.leading, 14).background(Capsule().fill(p.surface))
            } else {
                Text(picking ? "New chat in" : "Choose a chat")
                    .type(Typography.Role(.serif, 24, style: .title2, tracking: -0.01))
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                if picking { Color.clear.frame(width: 44, height: 48) }
                else {
                    Button { searching = true } label: {
                        IconView(.find, size: 22).frame(width: 44, height: 48).contentShape(Rectangle())
                    }.accessibilityLabel("Search")
                }
            }
        }.padding(.horizontal, 8)
    }
}

/// `share-sent` / `share-saved`: the disc, the title and the honest line.
struct ShareConfirmation: View {
    let outcome: ShareOutcome
    @Environment(\.palette) private var palette
    @State private var shown = false
    @State private var drawn: CGFloat = 0

    private var sent: Bool { outcome == .sent }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(sent ? palette.signal : palette.surface)
                    .overlay(Circle().strokeBorder(sent ? Color.clear : palette.line, lineWidth: 1))
                    .shadow(color: sent ? palette.orbShadow : palette.floatShadow, radius: 12, x: 0, y: 8)
                if sent {
                    // The check draws over 260 ms, starting 200 ms in (attachments NOTES "Motion").
                    SVGShape(Icon.check.stroke, box: 24)
                        .trim(from: 0, to: drawn)
                        .stroke(palette.onSignal, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                        .frame(width: 36, height: 36)
                } else {
                    IconView(.clock, size: 36).foregroundStyle(palette.ink)
                }
            }
            .frame(width: 76, height: 76)
            .scaleEffect(shown ? 1 : 0.6)
            Text(sent ? "Sent to Rich" : "Saved for Rich")
                .type(Typography.Role(.serif, 30, style: .title1, tracking: -0.01))
                .foregroundStyle(palette.ink)
                .padding(.top, 18)
                .accessibilityAddTraits(.isHeader)
            Text(line)
                .type(Typography.read.lineHeight(1.45))
                .foregroundStyle(palette.inkSoft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 30 * 9)
                .padding(.top, 8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(sent ? "share-sent" : "share-saved")
        .onAppear {
            // The disc scales 0.6 → 1 over 420 ms on the spring.
            withAnimation(.timingCurve(0.34, 1.56, 0.64, 1, duration: 0.42).delay(0.04)) { shown = true }
            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.26).delay(0.2)) { drawn = 1 }
        }
    }

    /// A timeout leaves the app to confirm the same message on its next opening.
    private var line: String {
        switch outcome {
        case .sent: return "Rich will reply in RichConnect."
        case .saved(.offline): return "Your Mac is out of reach. This waits on your iPhone and goes the next time you open RichConnect."
        case .saved(.notConfirmed): return "Your Mac hasn’t confirmed this yet. RichConnect will check the next time you open it."
        case .saved(.cannotSendHere): return "This waits on your iPhone and goes the next time you open RichConnect."
        case .saved(.refused(let reason)):
            return (reason.map { "\($0) " } ?? "Your Mac did not take it. ") + "It is kept in RichConnect."
        }
    }
}

/// `.fan`: up to three photo cards, fanned like a hand of cards, with the count in a chip.
struct PhotoFan: View {
    let photos: [ShareModel.Preview]
    @Environment(\.palette) private var palette
    @State private var entered = false

    /// round 12's transforms: three cards at −8°/−34, +7°/+34, −1°/0; otherwise −2°/0.
    private static let fanned: [(angle: Double, x: CGFloat)] = [(-8, -34), (7, 34), (-1, 0)]

    var body: some View {
        GeometryReader { proxy in
            let shown = Array(photos.suffix(3).reversed())
            let height = proxy.size.height * 0.88
            ZStack {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, photo in
                    let pose = shown.count == 3 ? Self.fanned[index] : (angle: -2, x: 0)
                    card(photo, height: height)
                        .rotationEffect(.degrees(entered ? pose.angle : 0))
                        .offset(x: entered ? pose.x : 0)
                        .scaleEffect(entered ? 1 : 0.92)
                        .opacity(entered ? 1 : 0)
                        .animation(.timingCurve(0.34, 1.56, 0.64, 1, duration: 0.5).delay(Double(shown.count - 1 - index) * 0.03), value: entered)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .overlay(alignment: .bottomTrailing) {
                if photos.count > 1 {
                    Text("\(photos.count) photos")
                        .type(Typography.read.weight(600))
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 30)
                        .floatingSurface(palette, radius: 15)
                        .padding(.trailing, 8)
                        .padding(.bottom, 6)
                }
            }
            .opacity(proxy.size.height > 55 ? 1 : 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(photos.count == 1 ? "1 photo" : "\(photos.count) photos")
        .onAppear { entered = true }
    }

    private func card(_ photo: ShareModel.Preview, height: CGFloat) -> some View {
        let portrait = (photo.thumbnail.map { $0.size.height > $0.size.width }) ?? false
        return ZStack {
            palette.surface
            if let image = photo.thumbnail {
                Image(uiImage: image).resizable().scaledToFill()
            }
        }
        .frame(width: height * (portrait ? 3.0 / 4.0 : 4.0 / 3.0), height: height)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(palette.lineFaint, lineWidth: 1))
        .floatShadow(palette)
    }
}

/// `.filecard` with its `.fi` page glyph.
struct FileCard: View {
    let name: String
    let summary: String
    let bad: Bool
    var compact = false
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 14) {
            if compact {
                FileGlyph(ext: "").scaleEffect(0.54).frame(width: 24, height: 28)
            } else {
                FileGlyph(ext: FileCard.ext(name))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(name).type(Typography.body.weight(600)).foregroundStyle(palette.ink)
                    .lineLimit(compact ? 1 : nil)
                if !compact { Text(summary).type(Typography.read).foregroundStyle(palette.inkSoft) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, compact ? 6 : 14)
        .padding(.horizontal, compact ? 14 : 16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(palette.surface).floatShadow(palette))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(bad ? palette.danger : palette.lineFaint, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    static func ext(_ name: String) -> String {
        let value = URL(fileURLWithPath: name).pathExtension.uppercased()
        return value.isEmpty ? "FILE" : String(value.prefix(4))
    }

    static func summary(_ preview: ShareModel.Preview) -> String { "\(ext(preview.name)) · \(megabytes(preview.bytes))" }

    /// Round 12's size wording ("2.4 MB", "25 MB", "180 KB").
    static func megabytes(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_048_576
        if mb >= 10 { return "\(Int(mb.rounded())) MB" }
        if mb >= 1 { return String(format: "%.1f MB", mb) }
        return "\(max(1, Int((Double(bytes) / 1024).rounded()))) KB"
    }
}

/// `.fi`: a page with a gold folded corner and the extension on it (44 × 52).
struct FileGlyph: View {
    static let page = "M4 4.5A4 4 0 0 1 8 .5h18l13.5 13.5v29.5a4 4 0 0 1-4 4H8a4 4 0 0 1-4-4z"
    static let fold = "M26 .5v9.5a4 4 0 0 0 4 4h9.5z"
    let ext: String
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack(alignment: .bottom) {
            FramedSVG(FileGlyph.page, width: 40, height: 48)
                .fill(palette.surface)
            FramedSVG(FileGlyph.page, width: 40, height: 48)
                .stroke(palette.lineFaint, lineWidth: 1)
            FramedSVG(FileGlyph.fold, width: 40, height: 48).fill(palette.signal)
            // 14 pt, declared skippable (attachments NOTES "Type": the type repeats at 16 pt beside it).
            Text(ext).type(Typography.skippable.weight(700)).foregroundStyle(palette.ink).padding(.bottom, 8)
        }
        .frame(width: 44, height: 52)
        .accessibilityHidden(true)
    }
}

/// An SVG path in a `width` × `height` box, stretched to the frame (`SVGShape` is square-only).
/// `@unchecked Sendable`: a CGPath is immutable once built.
struct FramedSVG: Shape, @unchecked Sendable {
    let cgPath: CGPath
    let width: CGFloat
    let height: CGFloat

    init(_ d: String, width: CGFloat, height: CGFloat) {
        cgPath = SVGPath.parse(d)
        self.width = width
        self.height = height
    }

    func path(in rect: CGRect) -> Path {
        var transform = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / width, y: rect.height / height)
        return Path(cgPath.copy(using: &transform) ?? cgPath)
    }
}
