import Foundation

/// A chat session: messages over REST, events over server-sent events.
/// The event stream reconnects with the last cursor until `close()`.
public final class VolaiChatSession {
    public let info: ChatSessionInfo
    private let client: VolaiClient
    private var task: Task<Void, Never>?
    private var cursor: String?
    private(set) public var isClosed = false
    private var continuation: AsyncStream<JSONObject>.Continuation?

    /// Every event the server sends (`chat`, `chunk`, `chat_complete`, `human_chat`, `typing`,
    /// `system`, `LIVE_AGENT_CONNECTED`, `LIVE_AGENT_DISCONNECTED`, `SESSION_ENDED`, `error`, ...).
    ///
    /// With `SessionRequest.capabilities` set, also `interactive` (its `interactive` object is a
    /// question with options, a form or a card, by `kind`), `interactive_answered` (lock what
    /// was drawn) and `client_action` (a step the app carries out: `id`, `action`, `params`,
    /// `token`, `content`).
    ///
    /// A picture on a question or a card (`image`) may carry `alt`, what it shows in the
    /// conversation language: set it as the image's `accessibilityLabel`. Without it, mark the
    /// image decorative (`accessibilityHidden(true)`): it repeats the text beside it.
    public let events: AsyncStream<JSONObject>

    init(client: VolaiClient, info: ChatSessionInfo) {
        self.client = client
        self.info = info
        var cont: AsyncStream<JSONObject>.Continuation?
        self.events = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    /// Opens the event stream. Idempotent.
    public func start() {
        guard task == nil, !isClosed else { return }
        task = Task { [weak self] in
            guard let self else { return }
            while !self.isClosed, !Task.isCancelled {
                do {
                    try await self.pumpOnce()
                } catch {
                    if self.isClosed || Task.isCancelled { return }
                    self.continuation?.yield(JSONObject(["type": "stream_error", "message": error.localizedDescription]))
                }
                if !self.isClosed { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            }
        }
    }

    private func pumpOnce() async throws {
        var components = URLComponents(url: info.eventsURL, resolvingAgainstBaseURL: false)!
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "chat_token", value: info.chatToken))
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        components.queryItems = items
        var req = URLRequest(url: components.url!)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 3600
        VolaiClient.debug("chat events: connecting (cursor=\(cursor ?? "none"))")
        let (bytes, response) = try await client.session.bytes(for: req)
        VolaiClient.debug("chat events: status \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        if let http = response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 404 {
            isClosed = true
            continuation?.yield(JSONObject(["type": "SESSION_ENDED", "reason": "token_rejected"]))
            continuation?.finish()
            return
        }
        // AsyncLineSequence drops empty lines, so the SSE event separator is
        // never seen. Volai sends one JSON object per event: dispatch as soon
        // as the accumulated data parses, and also when a new event starts.
        var data = ""
        func dispatch() -> Bool {
            guard !data.isEmpty, let obj = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] else { return false }
            data = ""
            let event = JSONObject(obj)
            continuation?.yield(event)
            if event.string("type") == "SESSION_ENDED" {
                isClosed = true
                continuation?.finish()
                return true
            }
            return false
        }
        for try await line in bytes.lines {
            if line.hasPrefix("id:") {
                if dispatch() { return }
                cursor = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("event:") || line.hasPrefix(":") {
                if dispatch() { return }
            } else if line.hasPrefix("data:") {
                data += line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if dispatch() { return }
            }
        }
        _ = dispatch()
    }

    /// Sends a user message. Returns the message id (generated when not given).
    @discardableResult
    public func send(_ content: String, messageId: String = UUID().uuidString, attachment: [String: Any]? = nil) async throws -> String {
        var body: [String: Any] = ["message_id": messageId, "content": content]
        if let attachment { body["attachment"] = attachment }
        try await client.request("/sessions/\(info.sessionId)/messages", method: "POST", key: info.chatToken, body: body)
        return messageId
    }

    /// Answers an `interactive` event with the options the customer tapped: a question's
    /// options, or a card's action. The server records the chosen titles as the customer's
    /// message and the reply arrives on `events`. 409 `interactive_not_found` when it can
    /// no longer be answered.
    @discardableResult
    public func reply(interactiveId: String, optionIds: [String], messageId: String = UUID().uuidString) async throws -> String {
        try await interactionReply(["interactive_id": interactiveId, "option_ids": optionIds], messageId: messageId)
    }

    /// Sends a form's answers by field key (leave out fields hidden by `visible_when`).
    /// Throws `VolaiError.invalidForm` with one message per field when the server refuses
    /// them: show the messages and keep the form open.
    @discardableResult
    public func submitForm(interactiveId: String, values: [String: Any], messageId: String = UUID().uuidString) async throws -> String {
        try await interactionReply(["interactive_id": interactiveId, "values": values], messageId: messageId)
    }

    /// Closes a form without sending it.
    @discardableResult
    public func cancelForm(interactiveId: String, messageId: String = UUID().uuidString) async throws -> String {
        try await interactionReply(["interactive_id": interactiveId, "cancelled": true], messageId: messageId)
    }

    /// Sends a raw `interaction_reply` object (docs/openapi.yaml); `reply`, `submitForm`
    /// and `cancelForm` build it for you.
    @discardableResult
    public func interactionReply(_ reply: [String: Any], messageId: String = UUID().uuidString) async throws -> String {
        try await client.request("/sessions/\(info.sessionId)/messages", method: "POST", key: info.chatToken,
                                 body: ["message_id": messageId, "interaction_reply": reply])
        return messageId
    }

    /// Tells a guided flow that a `client_action` was cancelled by the customer or failed
    /// in the app (`outcome` is `cancelled` or `failed`). Success cannot be reported from
    /// the app: hand the event's `token` to your backend, which reports the result with
    /// the secret key. The flow's next message arrives on `events`. 409 when the action
    /// no longer waits.
    public func reportClientAction(actionId: String, outcome: String) async throws {
        let safe = actionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? actionId
        try await client.request("/sessions/\(info.sessionId)/client-actions/\(safe)", method: "POST", key: info.chatToken,
                                 body: ["outcome": outcome == "cancelled" ? "cancelled" : "failed"])
    }

    /// Sends a text message carrying an already uploaded attachment.
    @discardableResult
    public func send(_ content: String, messageId: String = UUID().uuidString, attachment: ChatAttachment) async throws -> String {
        try await send(content, messageId: messageId, attachment: attachment.dictionary)
    }

    /// Uploads a file for this conversation (`POST /sessions/{id}/attachments`).
    ///
    /// Files are accepted at any point of the chat. With a human agent on the chat the file
    /// reaches the agent; while the AI owns it the AI agent's Attachments setting answers (an
    /// automatic reply, optionally a transfer to a human agent). Servers older than 1.3.104
    /// answer 409 with `reason: attachments_unavailable` before a transfer. One file of up to
    /// 10 MB: images, audio, mp4/webm/ogg, PDF, Office documents, text and CSV.
    public func uploadAttachment(_ data: Data, filename: String, mimeType: String) async throws -> ChatAttachment {
        let json = try await client.upload("/sessions/\(info.sessionId)/attachments", key: info.chatToken,
                                           fileData: data, filename: filename, mimeType: mimeType)
        guard let stored = ChatAttachment(json: json.object("attachment")) else {
            throw VolaiError.invalidResponse("attachment upload returned no attachment")
        }
        let download = json.string("download_url").flatMap(URL.init(string:))
        return ChatAttachment(url: stored.url, filename: stored.filename, mimeType: stored.mimeType, size: stored.size, downloadURL: download)
    }

    /// Uploads a file and sends it as a message in one step. `content` defaults to
    /// "Sent a file: <name>", which the agent desktop renders as a bare attachment.
    @discardableResult
    public func sendAttachment(_ data: Data, filename: String, mimeType: String, content: String? = nil,
                               messageId: String = UUID().uuidString) async throws -> (messageId: String, attachment: ChatAttachment) {
        let attachment = try await uploadAttachment(data, filename: filename, mimeType: mimeType)
        try await send(content ?? "Sent a file: \(attachment.filename)", messageId: messageId, attachment: attachment)
        return (messageId, attachment)
    }

    /// Absolute URL of an attachment, including one received on the event stream.
    public func attachmentURL(_ attachment: ChatAttachment) -> URL? {
        if let download = attachment.downloadURL { return download }
        if attachment.url.hasPrefix("http://") || attachment.url.hasPrefix("https://") { return URL(string: attachment.url) }
        return URL(string: client.baseURL.absoluteString + attachment.url)
    }

    public func acknowledge(messageId: String, status: String) async throws {
        try await client.request("/sessions/\(info.sessionId)/acks", method: "POST", key: info.chatToken,
                                 body: ["message_id": messageId, "status": status])
    }

    public func typing() async throws {
        try await client.request("/sessions/\(info.sessionId)/typing", method: "POST", key: info.chatToken)
    }

    /// When the chat ends if nobody acts; does not count as activity. Warn the customer about
    /// two minutes before `idleExpiresAt` and offer to stay with `keepAlive()` (WCAG 2.1 SC
    /// 2.2.1). Throws `VolaiError.api` with status 401 once the chat has ended.
    public func status() async throws -> ChatSessionTimeouts {
        ChatSessionTimeouts(json: try await client.request("/sessions/\(info.sessionId)/status", key: info.chatToken))
    }

    /// The customer chose to stay: the idle limit starts again. `expiresAt` never moves.
    @discardableResult
    public func keepAlive() async throws -> ChatSessionTimeouts {
        ChatSessionTimeouts(json: try await client.request("/sessions/\(info.sessionId)/keepalive", method: "POST", key: info.chatToken))
    }

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        task?.cancel()
        task = nil
        _ = try? await client.request("/sessions/\(info.sessionId)/close", method: "POST", key: info.chatToken)
        continuation?.finish()
    }
}
