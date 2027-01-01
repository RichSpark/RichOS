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
                CompanyTabs(companies: book.companies, filter: book.filter) { send(.chat(.filter($0))) }
                    .padding(.top, 6)
            }
            results.padding(.top, 4)
        }
        .overlay(alignment: .bottomTrailing) {
            if !searching && book.canCreate && !book.companies.isEmpty {
                NewChatButton { send(.chat(.new(id: UUID().uuidString, company: book.filter))) }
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

    private var results: some View {
        ChatRows(companies: book.companies, chats: book.chats, rows: book.list(search: term), filter: book.filter,
                 now: now, online: model.online, waiting: model.waitingChats,
                 search: searching ? term : nil, canCreate: book.canCreate,
                 select: { closeSearch(); send(.chat(.filter($0))) },
                 open: { closeSearch(); send(.chat(.open($0.id))) }) {
            if !searching { notificationRow }
        }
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

struct CompanyPicker: View {
    let book: ChatBook
    let focused: Bool
    let send: (Intent) -> Void
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 12) {
            Text("New chat in").type(Typography.emptyTitle)
            CompanyChoices(companies: book.companies, current: book.entry(book.localID)?.company_id) {
                send(.chat(.choose($0)))
            }
            if !focused && book.companies.count <= 5 { MicrophoneHelp().padding(.top, 10) }
        }
        .buttonStyle(.plain).foregroundStyle(p.ink).padding(.horizontal, 14)
    }
}
