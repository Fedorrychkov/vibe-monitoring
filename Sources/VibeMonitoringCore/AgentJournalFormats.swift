import Foundation

// JSONDecoder and ISO8601DateFormatter hold no shared mutable state during decoding; each scanner
// actor serializes its own use.
extension JournalParser: @unchecked Sendable {}

// MARK: - Claude Code

/// Claude Code session transcripts: `~/.claude/projects/<encoded cwd>/<session id>.jsonl`.
/// Subagent transcripts live in nested directories and are not separate sessions.
public struct ClaudeJournalFormat: JournalFormat, @unchecked Sendable {
    public struct State: Sendable {
        var messageID: String?
        var messageModel: String?
        var messageUsage = TokenUsage()
        var totals = TokenUsage()
        var turnStartedAt: Date?
        /// Last `<task-notification>` per background task id, seen in the main transcript.
        var notified: [String: Date] = [:]
        /// Calls without a result by id; only tools that can stop for permission.
        var openTools: [String: Date] = [:]
        var hasCustomTitle = false
    }

    /// A background subagent that has not written for this long is treated as gone (killed with its session).
    public static let backgroundAgentWindow: TimeInterval = 20 * 60

    private let decoder = JSONDecoder()
    private let fractional = ISO8601DateFormatter()
    private let plain = ISO8601DateFormatter()

    public init() { fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }

    public var agent: AgentKind { .claude }
    public var recoversTurnStart: Bool { true }
    public func root(home: URL) -> URL { home.appendingPathComponent("projects") }
    public var missingIssue: String { "No Claude Code projects directory." }
    public func includes(_ components: [String]) -> Bool { components.count == 2 }
    public func descends(into components: [String]) -> Bool { components.count < 2 }
    public func makeSession(for file: URL, components: [String]) -> CodexSession {
        CodexSession(id: file.deletingPathExtension().lastPathComponent, agent: .claude)
    }
    public func initialState() -> State { State() }

    public static func defaultHome() -> URL {
        if let home = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !home.isEmpty {
            return URL(fileURLWithPath: NSString(string: home).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }

    public func turnEvent(in line: Data) -> Bool? {
        guard let record = try? decoder.decode(ClaudeRecord.self, from: line), record.isSidechain != true else { return nil }
        switch classify(record) {
        case .prompt: return true
        case .interrupted, .finished, .needsAttention: return false
        case .activity, .ignored: return nil
        }
    }

    public func apply(_ line: Data, to session: inout CodexSession, state: inout State) {
        guard let record = try? decoder.decode(ClaudeRecord.self, from: line), record.isSidechain != true else { return }
        if record.type == "cost-state" {
            if let snapshot = try? decoder.decode(ClaudeCostState.self, from: line),
               let totals = snapshot.apply(to: &session) {
                state.totals = totals
                state.messageID = nil
                state.messageModel = nil
            }
            return
        }
        // Rewritten during the session: the last name wins, one set by the user over a generated one.
        if let title = SessionTitle.clean(record.customTitle) {
            session.title = title
            state.hasCustomTitle = true
        } else if !state.hasCustomTitle, let title = SessionTitle.clean(record.aiTitle) { session.title = title }
        if let mode = record.permissionMode { session.permissionMode = mode }
        let date = record.timestamp.flatMap { fractional.date(from: $0) ?? plain.date(from: $0) }
        if let cwd = record.cwd, !cwd.isEmpty { session.projectPath = cwd }
        if let entrypoint = record.entrypoint, !entrypoint.isEmpty { session.origin = "Claude Code · \(entrypoint)" }
        if let date, date > (session.lastActivity ?? .distantPast), record.type == "user" || record.type == "assistant" {
            session.lastActivity = date
        }
        if record.type == "assistant", let message = record.message {
            if let model = message.model, model != "<synthetic>" { session.model = model }
            if let usage = message.usage?.value {
                // Each content block of one API message is a separate line repeating the same usage.
                let replacing = message.id != nil && message.id == state.messageID
                let previous = replacing ? state.totals.subtracting(state.messageUsage) : state.totals
                if let totals = previous.adding(usage) {
                    if replacing, let model = state.messageModel {
                        session.modelUsage[model]?.add(-state.messageUsage.total)
                    }
                    state.messageModel = message.model ?? (replacing ? state.messageModel : nil)
                    if let model = state.messageModel, model != "<synthetic>" {
                        session.modelUsage[model, default: ModelUsage()].add(usage.total)
                    }
                    state.totals = totals
                    state.messageID = message.id
                    state.messageUsage = usage
                    session.usage = state.totals
                    session.usageObservedAt = date
                }
            }
        }
        if record.type == "user", let id = Self.notifiedTask(record.message?.content?.firstText) {
            state.notified[id] = max(state.notified[id] ?? .distantPast, date ?? .distantPast)
        }
        let kind = classify(record)
        if let content = record.message?.content {
            for id in content.results { state.openTools[id] = nil }
            if record.type == "assistant", let date {
                for tool in content.tools where !Self.neverAsks.contains(tool.name) { state.openTools[tool.id] = date }
            }
        }
        switch kind {
        case .prompt, .finished, .interrupted, .needsAttention: state.openTools.removeAll()
        case .activity, .ignored: break
        }
        session.openToolSince = state.openTools.values.max()
        guard (date ?? .distantPast) >= (session.stateChangedAt ?? .distantPast) else { return }
        switch kind {
        case .prompt:
            session.phase = .running
            session.activeTurnID = record.promptId ?? record.uuid
            session.stateChangedAt = date
            session.turnDuration = nil
            state.turnStartedAt = date
        case .activity:
            // A tool loop or a slash-command skill without a recorded prompt still means work is in progress.
            if session.phase != .running {
                session.phase = .running
                session.stateChangedAt = date
                session.turnDuration = nil
            }
        case .finished:
            session.phase = .completed
            session.stateChangedAt = date
            if let start = state.turnStartedAt, let date, date >= start { session.turnDuration = date.timeIntervalSince(start) }
        case .interrupted:
            session.phase = .interrupted
            session.stateChangedAt = date
        case .needsAttention(let reason):
            session.phase = .attention
            session.attention = reason
            session.stateChangedAt = date
        case .ignored:
            break
        }
    }

    /// Foreground and background subagents are shown on their parent session. Their transcripts are
    /// `<session id>/subagents/agent-<id>.jsonl`, with `agent-<id>.meta.json` gaining `finished` or
    /// `stoppedByUser` when they stop. Background shell commands are not counted: dev servers run for hours.
    public func refresh(_ session: inout CodexSession, file: URL, state: State, modified: Date, now: Date) {
        session.backgroundAgents = 0
        session.foregroundAgents = 0
        let quietSince = session.stateChangedAt ?? modified
        guard now.timeIntervalSince(quietSince) < 12 * 3600 else { return }
        let directory = file.deletingPathExtension().appendingPathComponent("subagents", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var newest: Date?
        for entry in entries where entry.pathExtension == "jsonl" {
            let name = entry.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("agent-"),
                  let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true, let written = values.contentModificationDate,
                  now.timeIntervalSince(written) < Self.backgroundAgentWindow,
                  written > state.notified[String(name.dropFirst("agent-".count))] ?? .distantPast,
                  let kind = Self.openSubagentKind(meta: entry.deletingPathExtension().appendingPathExtension("meta.json")),
                  hasOpenSubagentTurn(in: entry)
            else { continue }
            if kind == "background" { session.backgroundAgents += 1 }
            else { session.foregroundAgents += 1 }
            newest = max(newest ?? written, written)
        }
        guard let newest else { return }
        if newest > session.lastActivity ?? .distantPast { session.lastActivity = newest }
        if session.phase == .completed || session.phase == .interrupted || session.phase == .unknown {
            session.phase = .running
            session.turnDuration = nil
        }
    }

    static func openSubagentKind(meta: URL) -> String? {
        guard let data = try? Data(contentsOf: meta),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = object["requestShape"] as? String,
              kind == "background" || kind == "foreground",
              object["finished"] as? Bool != true, object["stoppedByUser"] as? Bool != true else { return nil }
        return kind
    }

    private func hasOpenSubagentTurn(in file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return false }
        let offset = size > 64 * 1024 ? size - 64 * 1024 : 0
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.readToEnd() else { return false }
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if offset > 0, !lines.isEmpty { lines.removeFirst() }
        // Missing terminal metadata is common; a final answer in the transcript still closes the agent.
        var open = true
        for line in lines {
            guard let record = try? decoder.decode(ClaudeRecord.self, from: Data(line)) else { continue }
            switch classify(record) {
            case .finished, .interrupted: open = false
            case .prompt, .activity, .needsAttention: open = true
            case .ignored: break
            }
        }
        return open
    }

    static func notifiedTask(_ text: String?) -> String? {
        guard let text, text.hasPrefix("<task-notification>"),
              let open = text.range(of: "<task-id>"),
              let close = text.range(of: "</task-id>", range: open.upperBound..<text.endIndex) else { return nil }
        let id = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
        return id.isEmpty ? nil : id
    }

    /// Reading and coordination tools: a long call is ordinary work, and most never ask.
    private static let neverAsks: Set<String> = ["Agent", "Task", "TaskOutput", "BashOutput", "Workflow", "Read", "Grep", "Glob",
                                                 "LS", "TodoWrite", "ToolSearch", "Skill", "AskUserQuestion", "ExitPlanMode"]

    private enum Kind { case prompt, activity, finished, interrupted, needsAttention(AttentionReason), ignored }

    private func classify(_ record: ClaudeRecord) -> Kind {
        switch record.type {
        case "user":
            guard record.isMeta != true, record.isCompactSummary != true, let content = record.message?.content else { return .ignored }
            if content.hasToolResult { return .activity }
            guard let text = content.firstText?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                return content.hasImage ? .prompt : .ignored
            }
            if text.hasPrefix("[Request interrupted") { return .interrupted }
            // Local slash commands (/model, /clear …) and their output do not start a model turn.
            if text.hasPrefix("<command-name>") || text.hasPrefix("<local-command") || text.hasPrefix("<command-message>") { return .ignored }
            return .prompt
        case "assistant":
            switch record.message?.stopReason {
            case "end_turn", "stop_sequence": return .finished
            case "max_tokens": return .needsAttention(.lengthLimit)
            case "refusal": return .needsAttention(.refusal)
            // These tools wait for the person until their result is recorded.
            case "tool_use" where record.message?.content?.tools.contains { $0.name == "ExitPlanMode" } == true:
                return .needsAttention(.plan)
            case "tool_use" where record.message?.content?.tools.contains { $0.name == "AskUserQuestion" } == true:
                return .needsAttention(.question)
            default: return .activity
            }
        default:
            return .ignored
        }
    }
}

private struct ClaudeRecord: Decodable {
    let type: String
    let timestamp: String?
    let cwd: String?
    let entrypoint: String?
    let uuid: String?
    let promptId: String?
    let isSidechain: Bool?
    let isMeta: Bool?
    let isCompactSummary: Bool?
    let customTitle: String?
    let aiTitle: String?
    let permissionMode: String?
    let message: ClaudeMessage?
}

private struct ClaudeMessage: Decodable {
    let id: String?
    let model: String?
    let stopReason: String?
    let usage: ClaudeUsage?
    let content: ClaudeContent?

    enum CodingKeys: String, CodingKey {
        case id, model, usage, content
        case stopReason = "stop_reason"
    }
}

private struct ClaudeContent: Decodable {
    private struct Block: Decodable { let type: String?; let text: String?; let name: String?; let id: String?; let tool_use_id: String? }
    struct Tool { let id: String; let name: String }
    let firstText: String?
    let hasToolResult: Bool
    let hasImage: Bool
    let tools: [Tool]
    /// Ids of the calls these results answer.
    let results: [String]

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            firstText = text; hasToolResult = false; hasImage = false; tools = []; results = []
            return
        }
        let blocks = (try? container.decode([Block].self)) ?? []
        firstText = blocks.first { $0.type == "text" }?.text
        hasToolResult = blocks.contains { $0.type == "tool_result" }
        hasImage = blocks.contains { $0.type == "image" }
        tools = blocks.compactMap { $0.type == "tool_use" ? Tool(id: $0.id ?? "", name: $0.name ?? "") : nil }
        results = blocks.compactMap { $0.type == "tool_result" ? $0.tool_use_id : nil }
    }
}

struct ClaudeUsage: Decodable {
    struct Creation: Decodable { let ephemeral_1h_input_tokens: Int64? }
    let creation: Creation?
    let input: Int64?
    let cacheRead: Int64?
    let cacheCreation: Int64?
    let output: Int64?

    enum CodingKeys: String, CodingKey {
        case input = "input_tokens"
        case cacheRead = "cache_read_input_tokens"
        case cacheCreation = "cache_creation_input_tokens"
        case creation = "cache_creation"
        case output = "output_tokens"
    }

    /// Matches the Codex convention: cached and cache-write input are parts of input.
    var value: TokenUsage? {
        let values = [input, cacheRead, cacheCreation, output].compactMap { $0 }
        guard !values.isEmpty, values.allSatisfy({ $0 >= 0 }) else { return nil }
        let read = cacheRead ?? 0, write = cacheCreation ?? 0
        let (cached, cacheOverflow) = read.addingReportingOverflow(write)
        let (total, inputOverflow) = (input ?? 0).addingReportingOverflow(cached)
        let (tokens, totalOverflow) = total.addingReportingOverflow(output ?? 0)
        guard !cacheOverflow, !inputOverflow, !totalOverflow else { return nil }
        return TokenUsage(input: total, cachedInput: read, cacheWriteInput: write,
                          output: output ?? 0, total: tokens)
    }
}

extension TokenUsage {
    func adding(_ other: TokenUsage) -> TokenUsage? {
        var result = self
        for key in [\Self.input, \.cachedInput, \.cacheWriteInput, \.output, \.reasoningOutput, \.total] {
            let (value, overflow) = self[keyPath: key].addingReportingOverflow(other[keyPath: key])
            guard !overflow else { return nil }
            result[keyPath: key] = value
        }
        return result
    }

    func subtracting(_ other: TokenUsage) -> TokenUsage {
        TokenUsage(input: input - other.input, cachedInput: cachedInput - other.cachedInput,
                   cacheWriteInput: cacheWriteInput - other.cacheWriteInput, output: output - other.output,
                   reasoningOutput: reasoningOutput - other.reasoningOutput, total: total - other.total)
    }
}

// MARK: - Cursor

/// Cursor agent transcripts: `~/.cursor/projects/<encoded workspace>/agent-transcripts/<id>/<id>.jsonl`.
/// Lines carry only a role and content (no timestamps, model or token counts), so activity comes from
/// the file modification time and the shape of the last record.
public struct CursorJournalFormat: JournalFormat, @unchecked Sendable {
    public struct State: Sendable {
        var last: Last = .none
        enum Last: Sendable { case none, user, toolCall, reply, ended(SessionPhase) }
    }

    /// A reply followed by this much silence counts as a finished turn.
    public let quietPeriod: TimeInterval
    /// Older transcripts have no end marker; an unanswered request this old is not shown as active.
    public let abandonedAfter: TimeInterval
    private let decoder = JSONDecoder()
    private let resolver: @Sendable (String) -> String?

    public init(quietPeriod: TimeInterval = 20, abandonedAfter: TimeInterval = 600,
                resolveWorkspace: @escaping @Sendable (String) -> String? = { CursorJournalFormat.resolveWorkspace($0) }) {
        self.quietPeriod = quietPeriod
        self.abandonedAfter = abandonedAfter
        resolver = resolveWorkspace
    }

    public var agent: AgentKind { .cursor }
    public func root(home: URL) -> URL { home.appendingPathComponent("projects") }
    public var missingIssue: String { "No Cursor projects directory." }
    public func includes(_ components: [String]) -> Bool {
        components.count >= 3 && components[1] == "agent-transcripts" && !components.contains("subagents")
    }
    public func descends(into components: [String]) -> Bool {
        switch components.count {
        case 1: return true
        case 2: return components[1] == "agent-transcripts"
        case 3: return true
        default: return false
        }
    }
    public func makeSession(for file: URL, components: [String]) -> CodexSession {
        var session = CodexSession(id: file.deletingPathExtension().lastPathComponent, agent: .cursor)
        session.origin = "Cursor agent"
        let folder = components.first ?? ""
        session.projectPath = resolver(folder)
        if session.projectPath == nil, folder.range(of: "^[0-9]+$", options: .regularExpression) == nil {
            session.cursorWorkspaceKey = folder
            session.fallbackName = folder.split(separator: "-").last.map(String.init)
        }
        return session
    }
    public func initialState() -> State { State() }

    public static func defaultHome() -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cursor")
    }

    public func apply(_ line: Data, to session: inout CodexSession, state: inout State) {
        guard let record = try? decoder.decode(CursorRecord.self, from: line) else { return }
        if record.type == "turn_ended" {
            let status = record.status?.lowercased() ?? ""
            if status.contains("abort") || status.contains("cancel") || status.contains("interrupt") {
                state.last = .ended(.interrupted)
            } else if status.contains("error") || status.contains("fail") {
                state.last = .ended(.attention)
            } else {
                state.last = .ended(.completed)
            }
            return
        }
        switch record.role {
        case "user": state.last = .user
        case "assistant":
            state.last = record.message?.content?.last?.type == "tool_use" ? .toolCall : .reply
        default: break
        }
    }

    public func refresh(_ session: inout CodexSession, state: State, modified: Date, now: Date) {
        session.lastActivity = modified
        switch state.last {
        case .none:
            session.phase = .unknown
        case .user, .toolCall:
            session.phase = now.timeIntervalSince(modified) < abandonedAfter ? .running : .unknown
            session.stateChangedAt = modified
        case .ended(let phase):
            session.phase = phase
            session.attention = phase == .attention ? .error : nil
            session.stateChangedAt = modified
        case .reply:
            if now.timeIntervalSince(modified) < quietPeriod {
                session.phase = .running
            } else {
                session.phase = .completed
            }
            session.stateChangedAt = modified
        }
    }

    public static func resolveWorkspace(_ encoded: String) -> String? {
        resolveWorkspace(encoded, home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Cursor also replaces punctuation in the account name with dashes.
    /// Search both spellings and keep only a unique existing directory.
    static func resolveWorkspace(_ encoded: String, home: URL) -> String? {
        guard !encoded.contains("/") else { return nil }
        let tokens = encoded.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard !tokens.isEmpty, tokens.count <= 40, !tokens.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let fileManager = FileManager.default
        var budget = 400
        var matches: [String] = []
        func search(_ index: Int, _ path: String) {
            if index == tokens.count { matches.append(path); return }
            var component = ""
            for end in index..<tokens.count {
                budget -= 1
                guard budget > 0, matches.count < 2 else { return }
                component += (component.isEmpty ? "" : "-") + tokens[end]
                let candidate = path + "/" + component
                var isDirectory: ObjCBool = false
                if fileManager.fileExists(atPath: candidate, isDirectory: &isDirectory), isDirectory.boolValue {
                    search(end + 1, candidate)
                }
            }
        }
        search(0, "")
        let prefix = CursorWorkspaces.key(home.path)
        if prefix != home.path.dropFirst().replacingOccurrences(of: "/", with: "-"),
           encoded == prefix || encoded.hasPrefix(prefix + "-") {
            search(prefix.split(separator: "-", omittingEmptySubsequences: false).count, home.path)
        }
        return matches.count == 1 && budget > 0 ? matches.first : nil
    }
}

private struct CursorRecord: Decodable {
    struct Message: Decodable { let content: [Block]? }
    struct Block: Decodable { let type: String? }
    let role: String?
    let type: String?
    let status: String?
    let message: Message?
}

public typealias ClaudeScanner = JournalScanner<ClaudeJournalFormat>
public typealias CursorScanner = JournalScanner<CursorJournalFormat>
