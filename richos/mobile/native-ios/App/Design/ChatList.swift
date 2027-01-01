import RichOSCore
import SwiftUI

/// The same company choices and chat rows in RichConnect and Send to Rich.
extension Palette {
    var chatAccent: Color { appearance == .dark ? signal : Color(hex: 0x715715) }
}

struct ChatSearchField: View {
    let many: Bool
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var close: (() -> Void)?
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 8) {
            IconView(.find, size: 20).foregroundStyle(p.inkSoft)
            TextField(many ? "Search chats and companies" : "Search chats", text: $text)
                .type(Typography.body).tint(p.signal).focused(focus)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .accessibilityLabel("Search").accessibilityIdentifier("chats.query")
            Button {
                if let close { close() }
                else { text = ""; focus.wrappedValue = true }
            } label: {
                IconView(.close, size: 20).frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(close == nil ? "Clear" : "Close search")
        }
        .padding(.leading, 16).frame(minHeight: close == nil ? 48 : 52)
        .background(Capsule().fill(p.surface).floatShadow(p))
        .overlay(Capsule().strokeBorder(p.line, lineWidth: 1))
        .onAppear { focus.wrappedValue = true }
    }
}

struct CompanyTabs: View {
    let companies: [Company]
    let filter: String?
    var inset: CGFloat = 20
    var maxLabelWidth: CGFloat?
    let select: (String?) -> Void
    @Environment(\.palette) private var p

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                tab(nil, "All")
                ForEach(companies) { company in tab(company.id, company.name) }
            }.padding(.horizontal, inset)
        }
    }

    private func tab(_ id: String?, _ label: String) -> some View {
        let selected = filter == id
        return Button { select(id) } label: {
            Text(label).type(Typography.read.weight(selected ? 600 : 500)).foregroundStyle(selected ? p.ink : p.inkSoft)
                .lineLimit(1).frame(maxWidth: maxLabelWidth)
                .frame(minWidth: 44, minHeight: 44)
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(p.signal).frame(height: 3).padding(.bottom, 5) }
                }
        }.accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("company." + (id ?? "all"))
    }

}

struct CompanyChoices: View {
    let companies: [Company]
    let current: String?
    let choose: (String) -> Void
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 0) {
            ForEach(companies) { company in
                let chosen = current == company.id
                Button { choose(company.id) } label: {
                    HStack(spacing: 12) {
                        Text(company.name).type(Typography.body.weight(chosen ? 600 : 400))
                        Spacer(minLength: 0)
                        ZStack {
                            if chosen {
                                Circle().fill(p.signal)
                                IconView(.check, size: 16, weight: 3).foregroundStyle(p.onSignal)
                            } else { Circle().strokeBorder(p.line, lineWidth: 2) }
                        }.frame(width: 24, height: 24)
                    }
                    .padding(.vertical, 8).frame(minHeight: 50)
                    .overlay(alignment: .top) {
                        if company != companies.first { Rectangle().fill(p.lineFaint).frame(height: 1) }
                    }
                    .padding(.leading, 18).padding(.trailing, 14).contentShape(Rectangle())
                }
                .accessibilityIdentifier("choose." + company.id)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }.floatingSurface(p, radius: 20)
    }
}

struct NewChatButton: View {
    let action: () -> Void
    @Environment(\.palette) private var p

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconView(.compose, size: 22)
                Text("New chat").type(Typography.body.weight(600))
            }
            .padding(.leading, 18).padding(.trailing, 22).frame(minHeight: 56)
            .foregroundStyle(p.onSignal).background(Capsule().fill(p.signal).floatShadow(p))
        }.accessibilityIdentifier("chats.new").padding(.trailing, 14).padding(.bottom, 20)
    }
}

private func searchTitle(_ name: String, term: String, palette: Palette) -> Text {
    guard !term.isEmpty, let r = name.range(of: term, options: .caseInsensitive, locale: .current) else { return Text(name) }
    return Text(name[..<r.lowerBound]) + Text(name[r]).foregroundColor(palette.chatAccent) + Text(name[r.upperBound...])
}

struct ChatRows<Header: View>: View {
    let companies: [Company]
    let chats: [Chat]
    let rows: [Chat]
    let filter: String?
    let now: Date
    let online: Bool
    let waiting: Set<String>
    let search: String?
    let canCreate: Bool
    var current: String?
    let select: (String) -> Void
    let open: (Chat) -> Void
    @ViewBuilder let header: () -> Header
    @Environment(\.palette) private var p

    private var divider: some View {
        Rectangle().fill(p.lineFaint).frame(height: 1).padding(.horizontal, 18)
    }

    var body: some View {
        let many = companies.count > 1
        let term = search ?? ""
        let matches = many && !term.isEmpty ? companies.filter { $0.name.localizedCaseInsensitiveContains(term) } : []
        return ScrollView {
            LazyVStack(spacing: 0) {
                header()
                ForEach(matches) { company in
                    Button {
                        select(company.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                searchTitle(company.name, term: term, palette: p)
                                    .type(Typography.body.weight(600)).lineLimit(1)
                                let n = chats.filter { $0.visible && $0.company_id == company.id }.count
                                Text("Company · \(n) \(n == 1 ? "chat" : "chats")").type(Typography.read).foregroundStyle(p.inkSoft)
                            }
                            Spacer()
                            IconView(.chevR, size: 18).foregroundStyle(p.inkSoft)
                        }.frame(minHeight: 60).padding(.horizontal, 18)
                    }.overlay(alignment: .top) {
                        if company.id != matches.first?.id { divider }
                    }
                }
                ForEach(rows) { chat in
                    Button { open(chat) } label: {
                        ChatRow(chat: chat, now: now, online: online, waiting: waiting.contains(chat.id),
                                showCompany: (many && (filter == nil || search != nil)) || chat.company_id == nil, term: term,
                                selected: chat.id == current)
                    }.overlay(alignment: .top) {
                        if !matches.isEmpty || chat.id != rows.first?.id { divider }
                    }.accessibilityIdentifier("chat." + chat.id)
                }
                if matches.isEmpty && rows.isEmpty {
                    VStack(spacing: 6) {
                        Text(term.isEmpty ? "No chats yet" : "Nothing found").type(Typography.emptyTitle)
                        if !term.isEmpty {
                            Text("No chat\(many ? " or company" : "") has “\(term)” in its name.")
                        } else if canCreate {
                            Text("Press New chat to start one.")
                        }
                    }.type(Typography.read).multilineTextAlignment(.center).padding(34)
                }
            }.padding(.bottom, 92)
        }.scrollDismissesKeyboard(.interactively).id(filter)
    }

}

private struct ChatRow: View {
    let chat: Chat
    let now: Date
    let online: Bool
    let waiting: Bool
    let showCompany: Bool
    let term: String
    let selected: Bool
    @Environment(\.palette) private var p
    @Environment(\.dynamicTypeSize) private var size

    private var time: String {
        guard let iso = chat.last_at else { return "" }
        let stamp = MacJob.milliseconds(iso)
        let date = Date(timeIntervalSince1970: Double(stamp) / 1000)
        if Calendar.current.isDate(date, inSameDayAs: now) { return DayLabel.time(stamp, calendar: .current) }
        if (0..<604800).contains(now.timeIntervalSince(date)) { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if selected {
                    IconView(.check, size: 14, weight: 3).foregroundStyle(p.onSignal)
                        .frame(width: 20, height: 20).background(Circle().fill(p.signal))
                        .accessibilityLabel("It goes here now")
                }
                searchTitle(chat.name, term: term, palette: p)
                    .type(Typography.body.weight(600).lineHeight(1.3)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(time).type(Typography.skippable).monospacedDigit().foregroundStyle(p.inkSoft).fixedSize()
            }
            let layout = size >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Text(showCompany ? chat.companyName : chat.last_words ?? chat.companyName)
                    .foregroundStyle(chat.state == "new" ? p.ink : p.inkSoft).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                status.layoutPriority(1)
            }.frame(minHeight: 24)
        }
        .type(Typography.read.lineHeight(1.3))
        .padding(.top, 10).padding(.bottom, 12)
        .padding(.horizontal, 18).contentShape(Rectangle())
    }

    @ViewBuilder private var status: some View {
        if waiting {
            HStack(spacing: 7) { IconView(.clock, size: 17); Text("Waiting to send") }
        } else if chat.archived == true {
            Text("Archived").foregroundStyle(p.inkSoft)
        } else {
            switch chat.state {
            case "needs_you":
                Text("Needs you").type(Typography.read.weight(600)).foregroundStyle(p.onSignal)
                    .padding(.horizontal, 11).frame(minHeight: 26).background(Capsule().fill(p.signal))
            case "new":
                Circle().fill(p.signal).frame(width: 12, height: 12).padding(.trailing, 3).accessibilityLabel("New")
            case "working" where online:
                HStack(spacing: 7) {
                    HStack(spacing: 3) { ForEach(0..<3, id: \.self) { _ in PulseDot().scaleEffect(0.75) } }
                    Text("Working").type(Typography.read.weight(600))
                }
            case "stopped": HStack(spacing: 7) { IconView(.alert, size: 17); Text("Stopped") }
            case "paused": Text("Paused")
            case "back": Text("Back")
            default:
                if chat.pinned == true { IconView(.pin, size: 17).foregroundStyle(p.inkSoft).accessibilityLabel("Pinned") }
            }
        }
    }
}

enum DayLabel {
    /// "8:02 AM", in the phone's time zone and American English (ceo-decisions §13).
    static func time(_ ms: Int64, calendar: Calendar) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let style = Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(identifier: "en_US"),
                                     calendar: calendar, timeZone: calendar.timeZone)
        return date.formatted(style)
    }
}

/// The 8 pt gold dot that breathes beside "Reconnecting…" (1.4 s) for its first 10 seconds, then rests
/// at full opacity until the state changes (`PulseSchedule`). Resting, it is a plain circle: the
/// `TimelineView` leaves the hierarchy, so nothing asks for another frame however long the Mac sleeps.
struct PulseDot: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When this dot appeared; a new "Reconnecting…" is a new dot with its own start.
    @State private var appeared = Date()
    @State private var resting = false

    var body: some View {
        Group {
            if resting || !PulseSchedule.animates(elapsed: 0, reduceMotion: reduceMotion) {
                dot(PulseSchedule.restingOpacity)
            } else {
                TimelineView(.animation) { context in
                    dot(PulseSchedule.opacity(elapsed: context.date.timeIntervalSince(appeared)))
                }
            }
        }
        // One sleep, not a clock: after it the dot is still, and a dot that left the screen is cancelled.
        .task {
            try? await Task.sleep(nanoseconds: UInt64(PulseSchedule.restsAt * 1_000_000_000))
            if !Task.isCancelled { resting = true }
        }
        .accessibilityHidden(true)
    }

    private func dot(_ opacity: Double) -> some View {
        Circle().fill(palette.signal)
            .frame(width: 8, height: 8)
            .opacity(opacity)
    }
}
