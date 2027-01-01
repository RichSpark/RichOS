import Foundation

/// How an outbox item goes on the wire (contract §5.2 text, §5.3 voice), and the courier that sends
/// it and turns the Mac's answer into the reducer's next action. Checked against
/// `conformance/vectors/retry.json` (every attempt carries the same bytes) and `voice.json`.
public enum Delivery {
    /// The Mac reads thread_id directly from the signed events query. The
    /// colon in a held call ID is literal on every version of the route.
    static func eventsThread(_ id: String) -> String {
        "thread_id=" + formEncode(id).replacingOccurrences(of: "%3A", with: ":")
    }

    /// `application/x-www-form-urlencoded` as `URLSearchParams` writes it — the reference builds the
    /// voice query that way (a space is `+`; everything but `*-._` and ASCII alphanumerics is encoded).
    public static func formEncode(_ value: String) -> String {
        var out = ""
        for byte in Array(value.utf8) {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "*"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"):
                out.append(Character(Unicode.Scalar(byte)))
            case UInt8(ascii: " "):
                out.append("+")
            default:
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    /// A number as JavaScript's `String(n)` writes it for these values: `12`, `3.5`, `0.005`.
    public static func jsNumber(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return "\(value)"
    }

    /// `POST /api/messages?client_id&thread_id&kind=voice&codec&sample_rate[&seconds]&sent_at`, in
    /// that order (contract §5.3). Fixed when the message is queued and resent unchanged.
    public static func voiceTarget(clientID: String, threadID: String?, seconds: Double?, sentAtISO: String,
                                   codec: String = "wav16k", sampleRate: Int = 16000, companyID: String? = nil) -> String {
        var fields = [("client_id", clientID)]
        if let companyID { fields.append(("company_id", companyID)) }
        else if let threadID { fields.append(("thread_id", threadID)) }
        fields += [("kind", "voice"), ("codec", codec), ("sample_rate", String(sampleRate))]
        if let seconds { fields.append(("seconds", jsNumber(seconds))) }
        fields.append(("sent_at", sentAtISO))
        return "/api/messages?" + fields.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&")
    }
}

/// Recorded audio by recording id (the kept or sent WAV files). The app keeps them as protected
/// files; tests hold bytes in memory.
public protocol RecordingStore: Sendable {
    func wavBytes(id: String) async throws -> Data
}

/// Sends one outbox item and returns the action its answer means.
public struct Courier: Sendable {
    public let api: APIClient
    public let recordings: (any RecordingStore)?
    public let attachments: (any AttachmentStore)?

    public init(api: APIClient, recordings: (any RecordingStore)? = nil, attachments: (any AttachmentStore)? = nil) {
        self.api = api
        self.recordings = recordings
        self.attachments = attachments
    }

    public struct Result: Sendable {
        public var action: Action
        /// The Mac answered `duplicate: true` (a retry it had already accepted).
        public var duplicate: Bool
    }

    /// The reason a refused or failed answer carries into the outbox. A 429 is named for what it is,
    /// the Mac's own wait (`Retry-After`), so a return to the screen keeps it
    /// (`ConversationReducer.resumeAfterReturn`); every other answer keeps the reference's word.
    static func reason(for response: HTTPResponse) -> String {
        response.status == 429 ? ConversationReducer.rateLimitedReason : APIClient.classify(response).reason.rawValue
    }

    public func deliver(_ item: OutboxItem, at: Int64) async -> Result {
        let attempt = item.attempts + 1
        if let files = item.files, !files.isEmpty { return await deliverAttachments(item, attempt: attempt, at: at) }
        let target = item.target ?? "/api/messages"
        let body: Data?
        let contentType: String
        switch item.kind {
        case .text:
            body = item.body.map { Data($0.utf8) }
            contentType = "application/json"
        case .voice:
            guard let id = item.recordingID, let store = recordings, let bytes = try? await store.wavBytes(id: id) else {
                return Result(action: .deliveryFailed(clientID: item.clientID, failure: .refused(reason: "the recording is missing on this phone"), at: at), duplicate: false)
            }
            body = bytes
            contentType = "audio/wav"
        }
        let clientAction: ClientAction
        var duplicate = false
        var transcriptHash: String?
        var reason: String?
        do {
            let response = try await api.signed("POST", target, body: body, contentType: contentType)
            if item.jobID != nil, [200, 409, 422, 404].contains(response.status) {
                var result = (try? CoreJSON.decode(JobReceipt.self, from: response.body)) ?? JobReceipt()
                result.status = response.status
                return Result(action: .chat(.receipt(client: item.clientID, result: result, at: at)), duplicate: false)
            }
            if item.creatingCompany != nil, response.status == 422 {
                let reason = (try? JSONSerialization.jsonObject(with: response.body) as? [String: Any])?["reason"] as? String
                return Result(action: .deliveryFailed(clientID: item.clientID, failure: .refused(reason: reason), at: at), duplicate: false)
            }
            clientAction = ClientAction.classify(response, attempt: attempt)
            if (200..<300).contains(response.status) {
                let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
                duplicate = json?["duplicate"] as? Bool == true
                if item.questionID != nil {
                    if json?["outcome"] as? String == "conversation_deleted" {
                        return Result(action: .deliveryFailed(clientID: item.clientID, failure: .refused(reason: "This conversation was deleted. Your answer is saved on this phone."), at: at), duplicate: false)
                    }
                    if let value = json?["question"], let bytes = try? JSONSerialization.data(withJSONObject: value),
                       let question = try? JSONDecoder().decode(QuestionCard.self, from: bytes) {
                        return Result(action: .questionAnswered(clientID: item.clientID, question: question, at: at), duplicate: duplicate)
                    }
                    return Result(action: .deliveryFailed(clientID: item.clientID, failure: .retryable(reason: "The Mac has not confirmed your answer.", afterMs: nil), at: at), duplicate: false)
                }
                if item.kind == .voice, let hash = json?["text_sha256"] as? String,
                   hash.utf8.count == 64, hash.allSatisfy({ $0.isHexDigit && $0.isASCII }) {
                    transcriptHash = hash.lowercased()
                }
                if item.creatingCompany != nil { return Self.creation(item, json: json, hash: transcriptHash, at: at) }
            } else {
                reason = Self.reason(for: response)
            }
        } catch {
            clientAction = ClientAction.transportFailed(attempt: attempt)
            reason = (error as? APIError)?.reason.rawValue ?? APIError.Reason.unreachable.rawValue
        }
        var action = Self.action(for: clientAction, clientID: item.clientID, reason: reason, at: at)
        if case .deliveryAccepted = action, let transcriptHash {
            action = .deliveryAccepted(clientID: item.clientID, at: at, textSHA256: transcriptHash)
        }
        return Result(action: action, duplicate: duplicate)
    }

    /// The reducer's action for a classified answer.
    static func action(for clientAction: ClientAction, clientID: String, reason: String?, at: Int64) -> Action {
        switch clientAction {
        case .delivered:
            return .deliveryAccepted(clientID: clientID, at: at)
        case .retrySameBytes(let afterMs):
            return .deliveryFailed(clientID: clientID, failure: .retryable(reason: reason, afterMs: afterMs), at: at)
        case .finalForThisItem(let why):
            return .deliveryFailed(clientID: clientID, failure: .refused(reason: why ?? reason), at: at)
        case .finalStopQueue(let why):
            return .deliveryFailed(clientID: clientID, failure: .refusedStopQueue(reason: why ?? reason), at: at)
        case .phoneForgotten:
            return .deliveryFailed(clientID: clientID, failure: .revoked, at: at)
        }
    }
}
