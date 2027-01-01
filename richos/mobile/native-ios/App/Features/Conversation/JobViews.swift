import RichOSCore
import SwiftUI

struct JobCard: View {
    let card: OkayCard
    let preview: Data?
    let pending: Bool
    let narrow: Bool
    let send: (Intent) -> Void
    @Environment(\.palette) private var p
    @State private var editing = false
    @State private var chosenLength: Int?
    @State private var chosenUnit: String?

    var body: some View {
        VStack(alignment: .leading, spacing: narrow ? 6 : 10) {
            Text(card.title).type(Typography.Role(.serif, 22, style: .body, lineHeight: 1.28))
            if let preview, let image = UIImage(data: preview) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: narrow ? 116 : nil).clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel("Your Mac screen")
            }
            Grid(alignment: .topLeading, horizontalSpacing: narrow ? 8 : 12, verticalSpacing: narrow ? 3 : 5) {
                ForEach(card.rows.indices, id: \.self) { i in
                    let row = card.rows[i]
                    if row.count == 2 {
                        GridRow {
                            Text(row[0]).foregroundStyle(p.inkSoft)
                            Text(row[1]).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            if card.choices.count > 2 { footnote }
            if pending {
                Text("Waiting for your Mac…")
            } else if card.choices.count > 2 {
                ForEach(card.choices) { choice in
                    if choice.id == "cancel" { simple(choice) }
                    else { permission(choice) }
                }
            } else {
                FlowButtons {
                    ForEach(card.choices) { choice in simple(choice) }
                }
                footnote
            }
        }
        .type(Typography.read).fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(p.ink).padding(.horizontal, narrow ? 12 : 16).padding(.top, 10).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20).fill(p.surface).floatShadow(p))
        .overlay(alignment: .leading) { Capsule().fill(p.signal).frame(width: 3).padding(.vertical, 12) }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var footnote: some View {
        if let foot = card.foot, !foot.isEmpty { Text(foot).foregroundStyle(p.inkSoft) }
    }

    private func press(_ choice: OkayChoice, length: Int? = nil, unit: String? = nil) {
        send(.chat(.okay(id: card.id, answer: choice.id, length: length, unit: unit,
                         client: UUID().uuidString, at: VoiceClock.nowMs())))
    }

    private func simple(_ choice: OkayChoice) -> some View {
        let cancel = choice.id == "cancel"
        return Button { press(choice) } label: {
            Text(choice.label).type(Typography.read.weight(600)).padding(.horizontal, 14)
                .frame(minHeight: 44).contentShape(Capsule())
        }
            .foregroundStyle(cancel ? p.ink : p.onSignal)
            .background(Capsule().fill(cancel ? Color.clear : p.signal))
            .overlay(Capsule().stroke(cancel ? p.line : Color.clear))
            .accessibilityIdentifier("okay." + choice.id)
    }

    @ViewBuilder private func permission(_ choice: OkayChoice) -> some View {
        let timed = choice.id == "time"
        let n = chosenLength ?? choice.length ?? 2
        let unit = chosenUnit ?? choice.unit ?? "hours"
        let bounds = unit == "hours" ? choice.hours : choice.minutes
        let amount = n == 1 ? String(unit.dropLast()) : unit
        let label = timed ? "Allow all for the next \(n) \(amount)" : choice.label
        let end = Date().addingTimeInterval(TimeInterval(n * (unit == "hours" ? 3600 : 60)))
        let until = end.formatted(.dateTime.hour().minute().locale(Locale(identifier: "en_US")))
        let covers = timed ? "Every job until \(until)" : choice.covers ?? ""
        let primary = choice.id == "once"
        HStack(spacing: 0) {
            Button {
                press(choice, length: timed ? n : nil, unit: timed ? unit : nil)
            } label: {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Text(label).type(Typography.read.weight(600)).fixedSize()
                        Spacer(minLength: 0)
                        Text(covers).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label).type(Typography.read.weight(600))
                        Text(covers)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .multilineTextAlignment(.leading).padding(.horizontal, narrow ? 8 : 12).padding(.vertical, narrow ? 5 : 8)
                .frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("okay." + choice.id)
            if timed {
                Button { editing.toggle() } label: {
                    IconView(.chevR, size: 20).rotationEffect(.degrees(editing ? -90 : 90))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Change time").accessibilityIdentifier("okay.changeTime")
            }
        }
        .foregroundStyle(primary ? p.onSignal : p.ink)
        .background(RoundedRectangle(cornerRadius: 14).fill(primary ? p.signal : p.ground))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(primary ? Color.clear : p.line))
        if timed && editing, let bounds {
            let counter = HStack(spacing: 0) {
                Button { chosenLength = max(bounds.min, n - 1) } label: {
                    Text("−").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Decrease time").accessibilityIdentifier("okay.decrease")
                Text("\(n)").monospacedDigit().frame(minWidth: 30)
                Button { chosenLength = min(bounds.max, n + 1) } label: {
                    Text("+").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Increase time").accessibilityIdentifier("okay.increase")
            }
            .type(Typography.body.weight(600))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.line))
            let units = HStack(spacing: 0) {
                ForEach(["minutes", "hours"], id: \.self) { name in
                    Button {
                        guard let limits = name == "hours" ? choice.hours : choice.minutes else { return }
                        chosenLength = min(limits.max, max(limits.min, n))
                        chosenUnit = name
                    } label: {
                        Text(name).type(Typography.read.weight(600)).padding(.horizontal, 8)
                            .frame(minWidth: 44, minHeight: 44)
                            .foregroundStyle(name == unit ? p.ground : p.ink)
                            .background(name == unit ? p.ink : Color.clear)
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(name == unit ? .isSelected : [])
                    .accessibilityIdentifier("okay." + name)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.line))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { counter; units }.fixedSize()
                VStack(alignment: .leading, spacing: 8) { counter; units }
            }
        }
    }
}

struct AnswerRow: View {
    let answer: JobAnswer
    let title: String?
    @Environment(\.palette) private var p
    var body: some View {
        let approved = ["Send this email?": "You approved the email", "Place this order?": "You approved the order"]
        let words = ["once": "You allowed it once", "always": "You chose Always allow", "time": "You allowed it for a time",
                     "cancel": "You canceled this.", "yes": approved[title ?? ""] ?? "You allowed it."]
        let place = answer.by == "mac" ? "On your Mac" : "On your phone"
        let time = DayLabel.time(MacJob.milliseconds(answer.at), calendar: .current)
        VStack(alignment: .leading, spacing: 5) {
            if let title { Text(title).type(Typography.Role(.serif, 18, style: .body, lineHeight: 1.38)) }
            HStack(spacing: 8) {
                IconView(answer.answer == "cancel" ? .close : .check, size: 20).foregroundStyle(p.chatAccent)
                Text(words[answer.answer] ?? "You answered.").type(Typography.read.weight(600))
            }
            Text("\(place), \(time)").type(Typography.read).foregroundStyle(p.inkSoft)
        }
        .foregroundStyle(p.ink).padding(.vertical, 10).padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20).fill(p.surface).floatShadow(p))
        .overlay(alignment: .leading) { Capsule().fill(p.signal).frame(width: 3).padding(.vertical, 12) }
    }
}

struct JobLine: View {
    let job: MacJob
    let stopping: Bool
    let online: Bool
    let visible: Bool
    let send: (Intent) -> Void
    let show: () -> Void
    @Environment(\.palette) private var p
    @State private var rested = false

    private var words: (title: String, detail: String?, icon: Icon) {
        if stopping {
            return online ? ("Stopping…", nil, .ringc) :
                ("Stop has not reached your Mac yet", "This phone keeps trying. If you are near the Mac, press Stop there.", .ringc)
        }
        if !online && !job.ended {
            return ("No word from your Mac", "Rich was working when the connection dropped.", .alert)
        }
        switch job.state {
        case "working": return ("Rich is working on your Mac", nil, .mac)
        case "question": return ("Rich needs your answer", nil, .ask)
        case "paused": return ("Rich paused", "Someone is using your Mac. He goes on when they press Continue.", .pause)
        case "done": return ("Done on your Mac", nil, .check)
        case "stopped": return ("Stopped. Your Mac is yours again.", nil, .check)
        case "waiting", "second_okay": return ("Rich needs your okay", nil, .alert)
        default: return ("Starting on your Mac…", nil, .ringc)
        }
    }

    var body: some View {
        if !rested && (job.okay == nil || !visible || stopping || !online) {
            VStack(alignment: .leading, spacing: 2) {
                if let detail = words.detail {
                    title
                    HStack(spacing: 10) {
                        Text(detail).type(Typography.read).foregroundStyle(p.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        control
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { title.fixedSize(); Spacer(minLength: 0); control }
                        VStack(alignment: .trailing) { title.frame(maxWidth: .infinity, alignment: .leading); control }
                    }
                }
            }
            .foregroundStyle(p.ink).padding(.leading, 14).padding(.trailing, 7).padding(.vertical, 8)
            .frame(minHeight: 60).floatingSurface(p, radius: 18)
            .onChange(of: words.title, initial: true) { _, text in
                if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .announcement, argument: text) }
            }
            .task(id: job.state) {
                guard job.state == "stopped" else { return }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { rested = true }
            }
        }
    }

    private var title: some View {
        HStack(spacing: 9) {
            if job.state == "working" && online && !stopping { PulseDot() }
            else { IconView(words.icon, size: 20).foregroundStyle(p.accentGlyph) }
            Text(words.title).type(Typography.read.weight(600))
        }
    }

    @ViewBuilder private var control: some View {
        if !job.ended && !stopping {
            let reveal = online && (job.okay != nil || (job.state == "question" && !visible))
            Button {
                if reveal { show() }
                else { send(.chat(.stop(job: job.id, client: UUID().uuidString, at: VoiceClock.nowMs()))) }
            } label: {
                Text(reveal ? "Show" : "Stop").type(Typography.read.weight(600))
                    .padding(.horizontal, 14).frame(minWidth: 44, minHeight: 44).contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .overlay(Capsule().stroke(p.line)).accessibilityIdentifier(reveal ? "job.show" : "job.stop")
        }
    }
}
