import RichOSCore
import SwiftUI

struct ChatHeader: View {
    let model: ScreenModel
    let book: ChatBook
    let send: (Intent) -> Void
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button { send(.chat(.list)) } label: {
                    HStack(spacing: 6) {
                        IconView(.chevL, size: 22, weight: 2.4).frame(width: 30)
                        let count = book.chats.filter { $0.visible && $0.id != model.chatID && $0.needsAttention }.count
                        if count > 0 {
                            Text("\(count)").type(Typography.read.weight(600)).monospacedDigit()
                                .padding(.horizontal, 7).frame(minWidth: 26, minHeight: 26)
                                .foregroundStyle(p.onSignal).background(Capsule().fill(p.signal))
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(model.chat?.name ?? "New chat").type(Typography.body.weight(600).lineHeight(1.25))
                            Text(model.needsCompany ? "Choose a company" : model.chat?.companyName ?? "No company")
                                .type(Typography.read.weight(model.needsCompany ? 600 : 400).lineHeight(1.25))
                                .foregroundStyle(model.needsCompany ? p.chatAccent : p.inkSoft)
                        }.lineLimit(1)
                    }
                    .padding(.leading, 4).padding(.trailing, 18).padding(.vertical, 4)
                    .frame(minHeight: 52).floatingSurface(p, radius: 28)
                }
                .accessibilityIdentifier("chat.back").accessibilityHint("All chats")
                Spacer(minLength: 0)
                if let company = model.chat?.company_id, book.canCreate, !model.creating {
                    RoundButton(icon: .compose, label: "New chat in this company", identifier: "chat.new") {
                        send(.chat(.new(id: UUID().uuidString, company: company)))
                    }
                }
            }
            ChatNotice(model: model, book: book)
        }
        .buttonStyle(.plain).foregroundStyle(p.ink).padding(.horizontal, 14).padding(.top, 8)
    }
}

extension Palette {
    var chatAccent: Color { appearance == .dark ? signal : Color(hex: 0x715715) }
}

struct ChatNotice: View {
    let model: ScreenModel
    let book: ChatBook
    @Environment(\.palette) private var p

    var body: some View {
        if model.connection != nil || !book.canCreate {
            Group {
                if !book.canCreate && model.online {
                    Text(ConnectionWords.words(.incompatible).lead).type(Typography.read)
                } else if let line = model.connection {
                    ConnectionText(line: line)
                } else {
                    Text(ConnectionWords.words(.incompatible).lead).type(Typography.read)
                }
            }
            .multilineTextAlignment(.center).padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity).floatingSurface(p, radius: 18)
        }
    }
}

struct ChatsView: View {
    let model: ScreenModel
    let book: ChatBook
    let now: Date
    let send: (Intent) -> Void
    @Environment(\.palette) private var p
    @State private var searching = false
    @State private var search = ""
    @FocusState private var focus: Bool
    @State private var hint: String?
    private var many: Bool { book.companies.count > 1 }
    private var term: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            top.padding(.horizontal, 14).padding(.top, 8)
            if model.connection != nil || !book.canCreate {
                ChatNotice(model: model, book: book).padding(.horizontal, 14).padding(.top, 8)
            }
            if let banner = model.banner { UpdateBannerView(banner: banner, send: send).padding(12) }
            if many && !searching {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 22) {
                        tab(nil, "All")
                        ForEach(book.companies) { company in tab(company.id, company.name) }
                    }.padding(.horizontal, 20)
                }.padding(.top, 6)
            }
            results.padding(.top, 4)
        }
        .overlay(alignment: .bottomTrailing) {
            if !searching && book.canCreate && !book.companies.isEmpty {
                Button { send(.chat(.new(id: UUID().uuidString, company: book.filter))) } label: {
                    HStack(spacing: 10) {
                        IconView(.compose, size: 22)
                        Text("New chat").type(Typography.body.weight(600))
                    }
                    .padding(.leading, 18).padding(.trailing, 22).frame(minHeight: 56)
                    .foregroundStyle(p.onSignal).background(Capsule().fill(p.signal).floatShadow(p))
                }.accessibilityIdentifier("chats.new").padding(.trailing, 14).padding(.bottom, 20)
            }
        }
        .buttonStyle(.plain).foregroundStyle(p.ink)
        .onAppear { ReadinessMarks.chatsReady() }
        .onChange(of: model.notificationsOn) { _, on in if on { hint = "Rich can reach you now." } }
        .task(id: hint) {
            guard hint != nil else { return }
            try? await Task.sleep(for: .milliseconds(2600))
            if !Task.isCancelled { hint = nil }
        }
    }

    @ViewBuilder private var top: some View {
        if searching {
            HStack(spacing: 8) {
                IconView(.find, size: 20).foregroundStyle(p.inkSoft)
                TextField(many ? "Search chats and companies" : "Search chats", text: $search)
                    .type(Typography.body).focused($focus).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .accessibilityIdentifier("chats.query")
                Button { closeSearch() } label: { IconView(.close, size: 20).frame(width: 44, height: 44) }
                    .accessibilityLabel("Close search")
            }.padding(.leading, 16).frame(minHeight: 52)
                .background(Capsule().fill(p.surface)).overlay(Capsule().stroke(p.line))
                .onAppear { focus = true }
        } else {
            HStack(spacing: 8) {
                HStack(spacing: 12) {
                    MarkView().frame(width: 24, height: 24).frame(width: 40, height: 40).background(Circle().fill(p.ground))
                    Text("Chats").type(Typography.body.weight(600)).accessibilityAddTraits(.isHeader)
                }.padding(.leading, 8).padding(.trailing, 20).frame(minHeight: 52).floatingSurface(p, radius: 28)
                Spacer(minLength: 0)
                RoundButton(icon: .find, label: "Search", identifier: "chats.search") { searching = true }
                RoundButton(icon: .settings, label: "Settings", identifier: "header.settings") { send(.openSettings) }
            }
        }
    }

    private func closeSearch() { focus = false; search = ""; searching = false }

    private func tab(_ id: String?, _ label: String) -> some View {
        let selected = book.filter == id
        return Button { send(.chat(.filter(id))) } label: {
            Text(label).type(Typography.read.weight(selected ? 600 : 500)).foregroundStyle(selected ? p.ink : p.inkSoft)
                .frame(minWidth: 44, minHeight: 44)
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(p.signal).frame(height: 3).padding(.bottom, 5) }
                }
        }.accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("company." + (id ?? "all"))
    }

    private var results: some View {
        let rows = book.list(search: term)
        let companies = many && !term.isEmpty ? book.companies.filter { $0.name.localizedCaseInsensitiveContains(term) } : []
        return ScrollView {
            LazyVStack(spacing: 0) {
                if !searching { notificationRow }
                ForEach(companies) { company in
                    Button {
                        closeSearch()
                        send(.chat(.filter(company.id)))
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(company.name).type(Typography.body.weight(600))
                                let n = book.chats.filter { $0.visible && $0.company_id == company.id }.count
                                Text("Company · \(n) \(n == 1 ? "chat" : "chats")").type(Typography.read).foregroundStyle(p.inkSoft)
                            }
                            Spacer()
                            IconView(.chevR)
                        }.frame(minHeight: 60).padding(.horizontal, 18)
                    }
                }
                ForEach(rows) { chat in
                    Button { closeSearch(); send(.chat(.open(chat.id))) } label: {
                        ChatRow(chat: chat, now: now, online: model.online, waiting: model.waitingChats.contains(chat.id),
                                showCompany: (many && (book.filter == nil || searching)) || chat.company_id == nil, term: term)
                    }.accessibilityIdentifier("chat." + chat.id)
                }
                if companies.isEmpty && rows.isEmpty {
                    VStack(spacing: 6) {
                        Text(term.isEmpty ? "No chats yet" : "Nothing found").type(Typography.emptyTitle)
                        if !term.isEmpty {
                            Text("No chat\(many ? " or company" : "") has “\(term)” in its name.")
                        } else if book.canCreate {
                            Text("Press New chat to start one.")
                        }
                    }.type(Typography.read).multilineTextAlignment(.center).padding(34)
                }
            }.padding(.bottom, 92)
        }.scrollDismissesKeyboard(.interactively).id(book.filter)
    }

    @ViewBuilder private var notificationRow: some View {
        if model.offerNotifications || hint != nil {
            HStack(spacing: 4) {
                IconView(hint == nil ? .bell : .check, size: 22)
                Text(hint ?? "Hear back when the app is closed").type(Typography.read.weight(600))
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if hint == nil {
                    Button { send(.turnOnNotifications) } label: {
                        Text("Turn on").type(Typography.read.weight(600)).padding(.horizontal, 14)
                            .frame(minHeight: 44).contentShape(Capsule())
                    }
                        .foregroundStyle(p.onSignal).background(Capsule().fill(p.signal))
                    Button {
                        send(.notificationsNotNow)
                        hint = "You can turn this on in Settings."
                    } label: { IconView(.close, size: 19).frame(width: 44, height: 44) }
                        .accessibilityLabel("Not now")
                }
            }
            .padding(.leading, 14).padding(.trailing, 2).padding(.vertical, 7)
            .floatingSurface(p, radius: 18).padding(.horizontal, 12).padding(.vertical, 6)
        }
    }
}

private struct ChatRow: View {
    let chat: Chat
    let now: Date
    let online: Bool
    let waiting: Bool
    let showCompany: Bool
    let term: String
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
                title.type(Typography.body.weight(600).lineHeight(1.3)).lineLimit(1)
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
        .overlay(alignment: .bottom) { Rectangle().fill(p.lineFaint).frame(height: 1) }
        .padding(.horizontal, 18).contentShape(Rectangle())
    }

    private var title: Text {
        let name = chat.name
        guard !term.isEmpty, let r = name.range(of: term, options: .caseInsensitive) else { return Text(name) }
        return Text(name[..<r.lowerBound]) + Text(name[r]).foregroundColor(p.chatAccent) + Text(name[r.upperBound...])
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

struct CompanyPicker: View {
    let book: ChatBook
    let focused: Bool
    let send: (Intent) -> Void
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 12) {
            Text("New chat in").type(Typography.emptyTitle)
            VStack(spacing: 0) {
                ForEach(book.companies) { company in
                    let chosen = book.entry(book.localID)?.company_id == company.id
                    Button { send(.chat(.choose(company.id))) } label: {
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
                            if company != book.companies.first { Rectangle().fill(p.lineFaint).frame(height: 1) }
                        }
                        .padding(.leading, 18).padding(.trailing, 14).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("choose." + company.id)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }.floatingSurface(p, radius: 20)
            if !focused && book.companies.count <= 5 { MicrophoneHelp().padding(.top, 10) }
        }
        .buttonStyle(.plain).foregroundStyle(p.ink).padding(.horizontal, 14)
    }
}
