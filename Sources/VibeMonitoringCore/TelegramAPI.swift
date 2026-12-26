import Foundation

public struct TelegramUpdate: Decodable, Sendable {
    public struct User: Decodable, Sendable {
        public let id: Int64
        public let is_bot: Bool
        public let username: String?
    }
    public struct Voice: Decodable, Sendable {
        public let file_id: String
        public let duration: Int
        public let file_size: Int?
        public static let maxBytes = 4 * 1024 * 1024
        public var supported: Bool {
            (1...55).contains(duration) && (1...Self.maxBytes).contains(file_size ?? 1)
        }
    }
    struct Message: Decodable, Sendable {
        struct Chat: Decodable, Sendable { let id: Int64; let type: String }
        struct Reply: Decodable, Sendable { let message_id: Int64 }
        let chat: Chat
        let date: Int64
        let from: User?
        let text: String?
        let voice: Voice?
        let reply_to_message: Reply?
        let via_bot: User?
        let forward_date: Int64?
        struct Forward: Decodable, Sendable {}
        let forward_origin: Forward?
    }
    struct Callback: Decodable, Sendable {
        let id: String
        let from: User
        let message: Message?
        let data: String?
    }
    public let update_id: Int64
    let message: Message?
    let callback_query: Callback?

    public enum Input: Sendable {
        case text(String, reply: Int64?)
        case voice(Voice, reply: Int64?)
        case button(String, query: String)
    }

    private func accepts(_ user: User, _ message: Message) -> Bool {
        !user.is_bot && user.id > 0 && message.chat.type == "private" && message.chat.id == user.id
            && message.forward_date == nil && message.forward_origin == nil && message.via_bot == nil
    }

    private func fresh(_ message: Message, now: Date) -> Bool {
        (-30...300).contains(now.timeIntervalSince1970 - Double(message.date))
    }

    public func pairing(code: String, expires: Date, now: Date = Date()) -> User? {
        guard now < expires, !code.isEmpty, let m = message, let user = m.from, accepts(user, m),
              fresh(m, now: now), m.text == "/start " + code else { return nil }
        return user
    }

    public func input(owner: Int64, now: Date = Date()) -> Input? {
        if let c = callback_query, let m = c.message, c.from.id == owner, accepts(c.from, m), let data = c.data {
            return .button(data, query: c.id)
        }
        guard let m = message, let user = m.from, user.id == owner, accepts(user, m), fresh(m, now: now) else { return nil }
        if let voice = m.voice { return .voice(voice, reply: m.reply_to_message?.message_id) }
        return .text(m.text ?? "", reply: m.reply_to_message?.message_id)
    }
}

/// One dedicated bot, no webhook changes. Never surface URL errors (the URL contains the credential).
public final class TelegramAPI: Sendable {
    public enum Failure: Error, Equatable { case invalidToken, conflict, unavailable, retry(Int), media, rejectedEdit }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    private struct Response<T: Decodable>: Decodable {
        struct Parameters: Decodable { let retry_after: Int? }
        let ok: Bool
        let result: T?
        let error_code: Int?
        let parameters: Parameters?
    }
    private let token: String
    private let session: URLSession

    public convenience init(token: String) throws {
        try self.init(token: token, configuration: .ephemeral)
    }

    init(token: String, configuration config: URLSessionConfiguration) throws {
        guard token.range(of: #"^[0-9]{4,20}:[A-Za-z0-9_-]{20,128}\z"#, options: .regularExpression) != nil
        else { throw Failure.invalidToken }
        self.token = token
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 45
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    public func cancel() { session.invalidateAndCancel() }

    private func call<T: Decodable>(_ method: String, _ payload: [String: Any] = [:]) async throws -> T {
        do {
            try Task.checkCancellation()
            var request = URLRequest(url: URL(string: "https://api.telegram.org/bot\(token)/\(method)")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, _) = try await session.data(for: request)
            let answer = try JSONDecoder().decode(Response<T>.self, from: data)
            if answer.ok, let result = answer.result { return result }
            switch answer.error_code {
            case 400 where method == "editMessageText": throw Failure.rejectedEdit
            case 401, 404: throw Failure.invalidToken
            case 409: throw Failure.conflict
            case 429: throw Failure.retry(max(1, min(3600, answer.parameters?.retry_after ?? 5)))
            default: throw Failure.unavailable
            }
        } catch let failure as Failure { throw failure }
        catch { throw Failure.unavailable }
    }

    public func check() async throws -> TelegramUpdate.User {
        struct Hook: Decodable { let url: String }
        let user: TelegramUpdate.User = try await call("getMe")
        guard user.is_bot, let name = user.username,
              name.range(of: #"^[a-zA-Z0-9_]{3,64}\z"#, options: .regularExpression) != nil else { throw Failure.invalidToken }
        let hook: Hook = try await call("getWebhookInfo")
        guard hook.url.isEmpty else { throw Failure.conflict }
        return user
    }

    public func poll(offset: Int64) async throws -> [TelegramUpdate] {
        try await call("getUpdates", ["offset": offset, "limit": 20, "timeout": 25, "allowed_updates": ["message", "callback_query"]])
    }

    public func typing(in chat: Int64) async {
        let _: Bool? = try? await call("sendChatAction", ["chat_id": chat, "action": "typing"])
    }

    public func answer(_ id: String) async {
        let _: Bool? = try? await call("answerCallbackQuery", ["callback_query_id": id])
    }

    private struct Sent: Decodable { let message_id: Int64 }
    private func payload(_ page: TelegramPage, owner: Int64) -> [String: Any] {
        var body: [String: Any] = ["chat_id": owner, "text": page.text,
                                   "link_preview_options": ["is_disabled": true]]
        if !page.rows.isEmpty {
            body["reply_markup"] = ["inline_keyboard": page.rows.map { $0.map { ["text": $0.title, "callback_data": $0.key] } }]
        }
        return body
    }

    public func edit(_ edit: TelegramEdit, for owner: Int64) async throws {
        var body = payload(edit.page, owner: owner)
        body["message_id"] = edit.id
        let sent: Sent = try await call("editMessageText", body)
        guard sent.message_id == edit.id else { throw Failure.rejectedEdit }
    }

    public func send(_ page: TelegramPage, to owner: Int64) async throws -> Int64 {
        var body = payload(page, owner: owner)
        body["protect_content"] = true
        let sent: Sent = try await call("sendMessage", body)
        return sent.message_id
    }

    public func download(_ voice: TelegramUpdate.Voice) async throws -> Data {
        struct File: Decodable { let file_size: Int?; let file_path: String? }
        guard voice.supported else { throw Failure.media }
        let file: File = try await call("getFile", ["file_id": voice.file_id])
        guard let path = file.file_path, let size = file.file_size, (1...TelegramUpdate.Voice.maxBytes).contains(size),
              path.range(of: #"^voice/[A-Za-z0-9_-]{1,160}\.(oga|ogg|opus)\z"#, options: .regularExpression) != nil,
              let url = URL(string: "https://api.telegram.org/file/bot\(token)/\(path)") else { throw Failure.media }
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(from: url)
            defer { bytes.task.cancel() }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.media }
            var data = Data()
            for try await byte in bytes {
                guard data.count < size else { throw Failure.media }
                data.append(byte)
            }
            guard data.count == size, data.starts(with: "OggS".utf8) else { throw Failure.media }
            return data
        } catch { throw Failure.media }
    }
}
