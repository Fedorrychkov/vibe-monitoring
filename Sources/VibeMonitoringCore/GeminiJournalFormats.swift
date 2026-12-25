import Foundation

// MARK: - Gemini CLI

/// Gemini CLI chats: `~/.gemini/tmp/<project slug>/chats/session-<time>-<short id>.jsonl`
/// (`$GEMINI_CLI_HOME/.gemini` when set). Format checked against gemini-cli 0.73 sources.
///
/// The file is append-only, but a message is appended again in full whenever its tool calls change,
/// so the last copy of an id wins. `$rewindTo` drops a message and everything after it; `$patch` can
/// remove and reorder messages. Tool approval and execution are not written, so a scheduled tool call
/// reads as an active turn.
public struct GeminiJournalFormat: JournalFormat, @unchecked Sendable {
    public struct State: Sendable {
        struct Message: Sendable {
            var kind: Kind
            var timestamp: Date?
            var usage: TokenUsage?
        }
        enum Kind: Sendable, Equatable { case prompt, toolResults, reply, toolCalls, cancelled, error, other }
        var order: [String] = []
        var messages: [String: Message] = [:]
    }

    private let decoder = JSONDecoder()
    private let fractional = ISO8601DateFormatter()
    private let plain = ISO8601DateFormatter()

    public init() { fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }

    public var agent: AgentKind { .gemini }
    public func root(home: URL) -> URL { home.appendingPathComponent("tmp") }
    public var missingIssue: String { "No Gemini CLI chats directory." }
    public var readsHeader: Bool { true }
    public func includes(_ components: [String]) -> Bool {
        components.count == 3 && components[1] == "chats" && components[2].hasPrefix("session-")
    }
    public func descends(into components: [String]) -> Bool {
        components.count == 1 || (components.count == 2 && components[1] == "chats")
    }
    public func makeSession(for file: URL, components: [String]) -> CodexSession {
        var session = CodexSession(id: file.deletingPathExtension().lastPathComponent, agent: .gemini)
        session.origin = "Gemini CLI"
        // `.project_root` holds the absolute project path next to the chats folder.
        let marker = file.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".project_root")
        if let data = try? Data(contentsOf: marker), data.count < 4096,
           let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), path.hasPrefix("/") {
            session.projectPath = path
        } else {
            session.fallbackName = components.first
        }
        return session
    }
    public func initialState() -> State { State() }

    public static func defaultHome() -> URL {
        if let home = ProcessInfo.processInfo.environment["GEMINI_CLI_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: NSString(string: home).expandingTildeInPath).appendingPathComponent(".gemini")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
    }

    public func apply(_ line: Data, to session: inout CodexSession, state: inout State) {
        guard let record = try? decoder.decode(GeminiRecord.self, from: line) else { return }
        if let rewind = record.rewindTo {
            if let index = state.order.firstIndex(of: rewind) {
                for id in state.order[index...] { state.messages[id] = nil }
                state.order.removeSubrange(index...)
            } else {
                state.order.removeAll()
                state.messages.removeAll()
            }
        } else if let patch = record.patch {
            for id in patch.removeIds ?? [] {
                state.messages[id] = nil
                state.order.removeAll { $0 == id }
            }
            if let ids = patch.orderIds {
                let moved = ids.filter { state.messages[$0] != nil }
                let set = Set(moved)
                state.order = state.order.filter { !set.contains($0) } + moved
            }
        } else if let id = record.id, let type = record.type {
            let date = record.timestamp.flatMap { fractional.date(from: $0) ?? plain.date(from: $0) }
            let kind: State.Kind
            switch type {
            case "user": kind = record.content?.hasFunctionResponse == true ? .toolResults : .prompt
            case "gemini":
                // Finished tool calls are followed by a tool-results message, so any call keeps the turn open.
                kind = record.toolCalls?.isEmpty == false ? .toolCalls : .reply
                if let model = record.model, !model.isEmpty { session.model = model }
            case "info": kind = record.content?.text == "Request cancelled." ? .cancelled : .other
            case "error": kind = .error
            default: kind = .other
            }
            let usage = record.tokens.map {
                TokenUsage(input: $0.input ?? 0, cachedInput: $0.cached ?? 0, output: $0.output ?? 0,
                           reasoningOutput: $0.thoughts ?? 0, total: $0.total ?? 0)
            }
            if state.messages[id] == nil { state.order.append(id) }
            state.messages[id] = State.Message(kind: kind, timestamp: date, usage: usage)
            if let date, date > (session.lastActivity ?? .distantPast) { session.lastActivity = date }
            if kind == .prompt { session.activeTurnID = id }
        } else {
            return
        }
        summarize(&session, state: state)
    }

    public func refresh(_ session: inout CodexSession, state: State, modified: Date, now: Date) {
        // Tool-call updates re-append a message with its original timestamp.
        if !state.order.isEmpty, modified > (session.lastActivity ?? .distantPast) { session.lastActivity = modified }
    }

    private func summarize(_ session: inout CodexSession, state: State) {
        let usages = state.order.compactMap { state.messages[$0]?.usage }
        if !usages.isEmpty {
            session.usage = usages.reduce(TokenUsage()) { total, next in
                TokenUsage(input: total.input + next.input, cachedInput: total.cachedInput + next.cachedInput,
                           output: total.output + next.output, reasoningOutput: total.reasoningOutput + next.reasoningOutput,
                           total: total.total + next.total)
            }
            session.usageObservedAt = session.lastActivity
        } else {
            session.usage = nil
            session.usageObservedAt = nil
        }
        session.activeTurnID = state.order.last { state.messages[$0]?.kind == .prompt }
        // Info and warning lines (other than a cancellation) do not change the turn state.
        guard let last = state.order.reversed().compactMap({ state.messages[$0] }).first(where: { $0.kind != .other }) else {
            session.phase = .unknown
            return
        }
        switch last.kind {
        case .prompt, .toolResults, .toolCalls: session.phase = .running
        case .reply: session.phase = .completed
        case .cancelled: session.phase = .interrupted
        case .error: session.phase = .attention; session.attention = .error
        case .other: session.phase = .unknown
        }
        session.stateChangedAt = last.timestamp
    }
}

private struct GeminiRecord: Decodable {
    struct Tokens: Decodable { let input, output, cached, thoughts, total: Int64? }
    struct ToolCall: Decodable { let id: String? }
    struct Patch: Decodable { let removeIds: [String]?; let orderIds: [String]? }
    let id: String?
    let type: String?
    let timestamp: String?
    let model: String?
    let tokens: Tokens?
    let toolCalls: [ToolCall]?
    let content: GeminiContent?
    let rewindTo: String?
    let patch: Patch?

    enum CodingKeys: String, CodingKey {
        case id, type, timestamp, model, tokens, toolCalls, content
        case rewindTo = "$rewindTo", patch = "$patch"
    }
}

/// Gemini `content`: a string or a list of parts. Only what status needs is kept.
struct GeminiContent: Decodable {
    var text: String?
    var hasFunctionResponse = false
    var hasFunctionCall = false

    private struct Part: Decodable {
        let text: String?
        let functionResponse: Empty?
        let functionCall: Empty?
    }
    private struct Empty: Decodable {}

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) { text = string; return }
        let parts = (try? container.decode([Part].self)) ?? []
        text = parts.compactMap(\.text).joined()
        hasFunctionResponse = parts.contains { $0.functionResponse != nil }
        hasFunctionCall = parts.contains { $0.functionCall != nil }
    }
}

// MARK: - Qwen Code

/// Qwen Code chats: `~/.qwen/projects/<cwd with non-alphanumerics as "-">/chats/<session id>.jsonl`
/// (`$QWEN_RUNTIME_DIR` or `$QWEN_HOME` when set). Format checked against qwen-code 0.29 sources.
/// Records are immutable and carry `cwd`. Tool approval is not written, so a tool call without a
/// result reads as an active turn.
public struct QwenJournalFormat: JournalFormat, @unchecked Sendable {
    public struct State: Sendable {
        var totals = TokenUsage()
    }

    private let decoder = JSONDecoder()
    private let fractional = ISO8601DateFormatter()
    private let plain = ISO8601DateFormatter()

    public init() { fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }

    public var agent: AgentKind { .qwen }
    public func root(home: URL) -> URL { home.appendingPathComponent("projects") }
    public var missingIssue: String { "No Qwen Code projects directory." }
    public func includes(_ components: [String]) -> Bool { components.count == 3 && components[1] == "chats" }
    public func descends(into components: [String]) -> Bool {
        components.count == 1 || (components.count == 2 && components[1] == "chats")
    }
    public func makeSession(for file: URL, components: [String]) -> CodexSession {
        var session = CodexSession(id: file.deletingPathExtension().lastPathComponent, agent: .qwen)
        session.origin = "Qwen Code"
        session.fallbackName = components.first?.split(separator: "-").last.map(String.init)
        return session
    }
    public func initialState() -> State { State() }

    public static func defaultHome() -> URL {
        let environment = ProcessInfo.processInfo.environment
        for key in ["QWEN_RUNTIME_DIR", "QWEN_HOME"] {
            if let value = environment[key], !value.isEmpty {
                return URL(fileURLWithPath: NSString(string: value).expandingTildeInPath)
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".qwen")
    }

    public func apply(_ line: Data, to session: inout CodexSession, state: inout State) {
        guard let record = try? decoder.decode(QwenRecord.self, from: line) else { return }
        let date = record.timestamp.flatMap { fractional.date(from: $0) ?? plain.date(from: $0) }
        if let cwd = record.cwd, !cwd.isEmpty { session.projectPath = cwd }
        if let version = record.version, !version.isEmpty { session.origin = "Qwen Code \(version)" }
        if let model = record.model ?? record.executionContext?.modelId, !model.isEmpty { session.model = model }
        if let date, date > (session.lastActivity ?? .distantPast) { session.lastActivity = date }

        if record.type == "assistant", let usage = record.usageMetadata {
            state.totals.input += usage.promptTokenCount ?? 0
            state.totals.cachedInput += usage.cachedContentTokenCount ?? 0
            state.totals.output += usage.candidatesTokenCount ?? 0
            state.totals.reasoningOutput += usage.thoughtsTokenCount ?? 0
            state.totals.total += usage.totalTokenCount ?? 0
            session.usage = state.totals
            session.usageObservedAt = date
        }

        let phase: SessionPhase?
        switch record.type {
        case "user":
            phase = .running
            session.activeTurnID = record.promptId ?? record.uuid
        case "tool_result":
            phase = .running
        case "assistant":
            phase = record.message?.parts?.hasFunctionCall == true ? .running : .completed
        case "system":
            phase = systemPhase(record)
        default:
            phase = nil
        }
        guard let phase else { return }
        // A lifecycle "ended: success" follows the reply that already decided the state.
        session.phase = phase
        session.stateChangedAt = date ?? session.stateChangedAt
    }

    private func systemPhase(_ record: QwenRecord) -> SessionPhase? {
        let payload = record.systemPayload
        if record.subtype == "turn_result" {
            switch payload?.state {
            case "completed": return .completed
            case "cancelled": return .interrupted
            case "error": return .attention
            default: return nil
            }
        }
        guard record.subtype == "ui_telemetry", let event = payload?.uiEvent, event.name == "request_lifecycle" else { return nil }
        if event.phase == "started" { return .running }
        switch event.outcome {
        case "cancelled", "interrupted": return .interrupted
        case "error": return .attention
        default: return nil
        }
    }
}

private struct QwenRecord: Decodable {
    struct Usage: Decodable {
        let promptTokenCount, candidatesTokenCount, cachedContentTokenCount, thoughtsTokenCount, totalTokenCount: Int64?
    }
    struct Context: Decodable { let modelId: String? }
    struct Message: Decodable { let parts: GeminiContent? }
    struct Payload: Decodable {
        struct Event: Decodable {
            let name: String?
            let phase: String?
            let outcome: String?
            enum CodingKeys: String, CodingKey { case name = "event.name", phase, outcome }
        }
        let state: String?
        let uiEvent: Event?
    }
    let uuid: String?
    let type: String?
    let subtype: String?
    let timestamp: String?
    let cwd: String?
    let version: String?
    let promptId: String?
    let model: String?
    let executionContext: Context?
    let message: Message?
    let usageMetadata: Usage?
    let systemPayload: Payload?
}

public typealias GeminiScanner = JournalScanner<GeminiJournalFormat>
public typealias QwenScanner = JournalScanner<QwenJournalFormat>
