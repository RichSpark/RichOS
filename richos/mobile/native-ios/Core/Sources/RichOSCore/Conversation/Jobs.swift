import Foundation

public struct JobReceipt: Codable, Equatable, Sendable {
    var status: Int?
    var stopped: Bool?
    var job: MacJob?
    var answered: JobAnswer?
}

extension ConversationReducer {
    static func updateJob(_ s: inout AppState, _ proposed: MacJob?, _ effects: inout [Effect]) {
        let job = s.book?.hasJobs == true ? proposed : nil
        let previous = s.book?.job
        if let answer = job?.answered, previous?.okay?.id == answer.okay_id {
            s.book?.answerTitle = previous?.okay?.title
        } else if previous?.answered?.okay_id != job?.answered?.okay_id {
            s.book?.answerTitle = nil
        }
        if let id = previous?.okay?.id, id != job?.okay?.id {
            s.previews["okay_" + id] = nil
            s.outbox.removeAll { $0.okayID == id && $0.state != .sending }
        }
        if job?.ended != false || job?.id != s.book?.stopping { s.book?.stopping = nil }
        s.book?.job = job
        if job != previous { requestPreviews(&s, &effects) }
    }

    static func requestPreviews(_ s: inout AppState, _ effects: inout [Effect]) {
        guard let book = s.book, let thread = s.mac?.threadID, s.linkOpen, !book.showingList, book.localID == nil else { return }
        var ids: [String] = []
        if let card = s.currentJob?.okay, card.preview == true { ids.append("okay_" + card.id) }
        if book.capabilities.contains("file-previews") {
            ids += s.messages.reversed().compactMap { $0.richFile?.preview == true ? $0.richFile?.id : nil }.prefix(20)
        }
        for id in ids where s.previews[id] == nil && !s.requestedPreviews.contains(id) {
            s.requestedPreviews.insert(id)
            effects.append(.preview(thread, id))
        }
    }

    static func handleJob(_ s: inout AppState, _ action: ChatAction, _ effects: inout [Effect]) {
        switch action {
        case .preview(let id, let thread, let bytes):
            guard s.chatID == thread, s.requestedPreviews.contains(id) else { return }
            if s.previews.count >= 24, let oldest = s.previews.keys.first { s.previews[oldest] = nil }
            s.previews[id] = bytes
        case .job(let job):
            updateJob(&s, job, &effects)
        case .stop(let id, let client, let at):
            guard let job = s.currentJob, job.id == id, !job.ended, s.book?.stopping != id else { return }
            s.outbox.removeAll { $0.jobID == id && $0.state != .sending }
            press(&s, job, client, at, ["kind": "job_stop", "job_id": id], &effects)
        case .okay(let id, let answer, let length, let unit, let client, let at):
            guard let job = s.currentJob, !job.ended, let card = job.okay, card.id == id,
                  let choice = card.choices.first(where: { $0.id == answer }), choice.accepts(length: length, unit: unit),
                  s.book?.stopping != job.id, !s.outbox.contains(where: { $0.okayID == id }) else { return }
            var fields: [String: Any] = ["kind": "okay", "okay_id": id, "answer": answer]
            if let length, let unit { fields["length"] = length; fields["unit"] = unit }
            press(&s, job, client, at, fields, &effects)
        case .receipt(let client, let result, let at):
            guard let item = s.outbox.first(where: { $0.clientID == client }),
                  let id = item.jobID else { return }
            // A stream frame for the next card or job may beat the HTTP answer.
            if var job = s.book?.job, job.id == id, !job.ended {
                if let card = item.okayID {
                    if job.okay?.id == card {
                        job.okay = nil
                        job.answered = result.answered
                        updateJob(&s, result.job ?? job, &effects)
                    }
                } else {
                    if result.stopped == true { job.state = "stopped"; job.okay = nil }
                    if result.status != 200 { s.book?.stopping = nil }
                    updateJob(&s, result.stopped == true ? job : result.job ?? job, &effects)
                }
            }
            reduce(&s, .deliveryAccepted(clientID: client, at: at), &effects)
        default: break
        }
    }

    private static func press(_ s: inout AppState, _ job: MacJob, _ client: String, _ at: Int64,
                              _ fields: [String: Any], _ effects: inout [Effect]) {
        guard s.pairing == .paired, s.consentGiven, s.book?.showingList == false,
              !s.outbox.contains(where: { $0.clientID == client }) else { return }
        var payload = fields
        payload["client_id"] = client
        payload["thread_id"] = job.thread_id
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else { return }
        var item = OutboxItem(clientID: client, kind: .text, body: String(decoding: data, as: UTF8.self), queuedAt: at)
        item.jobID = job.id
        item.okayID = fields["okay_id"] as? String
        if item.okayID == nil {
            s.book?.stopping = job.id
            s.outbox.insert(item, at: 0)
        } else {
            s.outbox.append(item)
        }
        pump(&s, at: at, &effects)
    }
}
