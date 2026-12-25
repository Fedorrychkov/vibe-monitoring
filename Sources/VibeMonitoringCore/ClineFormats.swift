import Foundation

// MARK: - Cline and Roo Code task files

/// Cline (`saoudrizwan.claude-dev`) and Roo Code (`rooveterinaryinc.roo-cline`) keep each task in
/// `<editor globalStorage>/<extension>/tasks/<id>/ui_messages.json`, a JSON array rewritten in full.
/// Pre-SDK Cline CLI and JetBrains hosts use the same layout under `~/.cline/data`.
/// Checked against Cline 4.0.12 (legacy engine) and Roo Code 3.53 sources.
///
/// Unlike most agents, these files record when a task stops to ask for approval or an answer, so
/// such tasks show as needing attention.
public struct ClineTaskFormat: DocumentFormat, @unchecked Sendable {
    /// Editors whose `globalStorage` can hold the extensions.
    public static let editors = ["Code", "Code - Insiders", "Cursor", "Windsurf", "VSCodium", "Antigravity", "Trae", "Kiro"]
    static let extensions = [("saoudrizwan.claude-dev", "Cline"), ("rooveterinaryinc.roo-cline", "Roo Code")]

    private let decoder = JSONDecoder()
    private let history = ClineHistoryCache()

    public init() {}

    public var agent: AgentKind { .cline }
    public var missingIssue: String { "No Cline or Roo Code tasks." }

    /// `home` is the user's home directory.
    public func roots(home: URL) -> [URL] {
        let support = home.appendingPathComponent("Library/Application Support")
        var roots = Self.editors.flatMap { editor in
            Self.extensions.map { support.appendingPathComponent("\(editor)/User/globalStorage/\($0.0)/tasks") }
        }
        roots.append(ClineSessionScanner.dataDirectory(home: home).appendingPathComponent("tasks"))
        return roots
    }

    public func includes(_ components: [String]) -> Bool { components.count == 2 && components[1] == "ui_messages.json" }
    public func descends(into components: [String]) -> Bool { components.count == 1 }

    public func session(from data: Data, file: URL, root: URL, components: [String], modified: Date) -> CodexSession? {
        guard let messages = try? decoder.decode([ClineMessage].self, from: data) else { return nil }
        let taskDirectory = file.deletingLastPathComponent()
        let id = taskDirectory.lastPathComponent
        var session = CodexSession(id: id, agent: .cline)
        let storage = root.deletingLastPathComponent()
        let isRoo = storage.lastPathComponent == "rooveterinaryinc.roo-cline"
        let host = storage.pathComponents.dropLast(3).last ?? "Cline CLI"
        session.origin = "\(isRoo ? "Roo Code" : "Cline") · \(storage.lastPathComponent == "data" ? "CLI" : host)"

        if isRoo, let item = try? decoder.decode(ClineHistoryItem.self,
                                                 from: Data(contentsOf: taskDirectory.appendingPathComponent("history_item.json"))) {
            session.projectPath = item.workspace
            session.model = item.apiConfigName
            session.fallbackName = item.task.map { String($0.prefix(40)) }
        } else if let item = history.item(id, stateFile: storage.appendingPathComponent("state/taskHistory.json")) {
            session.projectPath = item.cwdOnTaskInitialization ?? item.workspace
            session.model = item.modelId
            session.fallbackName = item.task.map { String($0.prefix(40)) }
        }
        if let model = messages.last(where: { $0.modelInfo?.modelId != nil })?.modelInfo?.modelId { session.model = model }

        var usage = TokenUsage()
        var counted = false
        for message in messages where message.type == "say" {
            guard ["api_req_started", "deleted_api_reqs", "subagent_usage"].contains(message.say ?? ""),
                  let info = message.requestInfo else { continue }
            let input = info.tokensIn ?? 0, output = info.tokensOut ?? 0
            let reads = info.cacheReads ?? 0, writes = info.cacheWrites ?? 0
            // Codex convention: cached and cache-write input are parts of input.
            usage.input += input + reads + writes
            usage.cachedInput += reads
            usage.cacheWriteInput += writes
            usage.output += output
            usage.total += input + reads + writes + output
            counted = true
        }
        if counted { session.usage = usage }
        if let first = messages.first?.ts { session.activeTurnID = String(first) }
        let last = messages.last(where: { !Self.ignored.contains($0.say ?? "") })
        session.phase = last.map(Self.phase) ?? .unknown
        session.stateChangedAt = last?.ts.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        session.lastActivity = max(session.stateChangedAt ?? .distantPast, modified)
        session.usageObservedAt = session.lastActivity
        session.isPartialHistory = false
        return session
    }

    public func refresh(_ session: inout CodexSession, modified: Date, now: Date) {
        session.lastActivity = max(session.lastActivity ?? .distantPast, modified)
    }

    /// Bookkeeping lines written after a state change.
    static let ignored: Set<String> = ["checkpoint_created", "deleted_api_reqs", "subagent_usage", "api_req_retried"]

    static let waiting: Set<String> = [
        "tool", "command", "followup", "use_mcp_server", "browser_action_launch", "use_subagents",
        "plan_mode_respond", "act_mode_respond", "new_task", "condense", "report_bug", "summarize_task",
        "api_req_failed", "mistake_limit_reached", "auto_approval_max_req_reached",
    ]

    static func phase(_ message: ClineMessage) -> SessionPhase {
        if message.partial == true { return .running }
        if message.type == "ask" {
            switch message.ask ?? "" {
            case "completion_result", "resume_completed_task": return .completed
            case "resume_task": return .interrupted
            case "command_output": return .running
            case let ask where waiting.contains(ask): return .attention
            default: return .running
            }
        }
        switch message.say {
        case "api_req_started":
            switch message.requestInfo?.cancelReason {
            case "user_cancelled": return .interrupted
            case .some: return .attention
            case nil: return .running
            }
        case "error": return .attention
        default: return .running
        }
    }
}

struct ClineMessage: Decodable {
    struct ModelInfo: Decodable { let modelId: String? }
    struct RequestInfo: Decodable {
        let tokensIn, tokensOut, cacheWrites, cacheReads: Int64?
        let cancelReason: String?
    }
    let ts: Int64?
    let type: String?
    let ask: String?
    let say: String?
    let text: String?
    let partial: Bool?
    let modelInfo: ModelInfo?

    var requestInfo: RequestInfo? {
        guard let data = text?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(RequestInfo.self, from: data)
    }
}

struct ClineHistoryItem: Decodable {
    let id: String?
    let task: String?
    let cwdOnTaskInitialization: String?
    let workspace: String?
    let modelId: String?
    let apiConfigName: String?
}

/// Cline's task list is one file for all tasks; it is parsed again only when it changes.
final class ClineHistoryCache: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [URL: (modified: Date, items: [String: ClineHistoryItem])] = [:]

    func item(_ id: String, stateFile: URL) -> ClineHistoryItem? {
        lock.lock()
        defer { lock.unlock() }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: stateFile.path),
              let modified = attributes[.modificationDate] as? Date,
              ((attributes[.size] as? NSNumber)?.intValue ?? 0) <= 64 * 1024 * 1024 else { return nil }
        if files[stateFile]?.modified != modified {
            let items = (try? JSONDecoder().decode([ClineHistoryItem].self, from: Data(contentsOf: stateFile))) ?? []
            files[stateFile] = (modified, Dictionary(items.compactMap { item in item.id.map { ($0, item) } },
                                                     uniquingKeysWith: { _, last in last }))
        }
        return files[stateFile]?.items[id]
    }
}

public typealias ClineTaskScanner = DocumentScanner<ClineTaskFormat>

// MARK: - Cline SDK sessions

/// Cline 4.x tasks run on its SDK engine, and the current Cline CLI, are indexed in
/// `~/.cline/data/db/sessions.db` (`$CLINE_DB_DATA_DIR`, `$CLINE_DATA_DIR`, `$CLINE_DIR`).
/// Approval prompts are not written there, so a task waiting for approval reads as active.
public actor ClineSessionScanner {
    private var fingerprint: [Date?] = []
    private var cached: [CodexSession]?
    private let maximumSessions: Int

    public init(maximumSessions: Int = 40) { self.maximumSessions = max(1, maximumSessions) }

    public static func dataDirectory(home: URL) -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let data = environment["CLINE_DATA_DIR"], !data.isEmpty { return URL(fileURLWithPath: NSString(string: data).expandingTildeInPath) }
        if let base = environment["CLINE_DIR"], !base.isEmpty {
            return URL(fileURLWithPath: NSString(string: base).expandingTildeInPath).appendingPathComponent("data")
        }
        return home.appendingPathComponent(".cline/data")
    }

    public static func database(home: URL) -> URL {
        if let db = ProcessInfo.processInfo.environment["CLINE_DB_DATA_DIR"], !db.isEmpty {
            return URL(fileURLWithPath: NSString(string: db).expandingTildeInPath).appendingPathComponent("sessions.db")
        }
        return dataDirectory(home: home).appendingPathComponent("db/sessions.db")
    }

    static let query = """
        SELECT session_id, source, status, provider, model, cwd, workspace_root, prompt, metadata_json,
               started_at, ended_at, updated_at
        FROM sessions WHERE COALESCE(is_subagent, 0) = 0
        ORDER BY updated_at DESC LIMIT ?
        """

    public func scan(home: URL) -> ScanSnapshot {
        let file = Self.database(home: home)
        let print = [file.path, file.path + "-wal"].map {
            (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date
        }
        guard print[0] != nil else { return ScanSnapshot(issue: "No Cline sessions database.", unavailable: [.cline]) }
        if print == fingerprint, let cached { return ScanSnapshot(sessions: cached) }
        do {
            let sessions = try SQLiteSnapshot.rows(file, query: Self.query, limit: maximumSessions, map: Self.session(from:))
            cached = sessions
            fingerprint = print
            return ScanSnapshot(sessions: sessions)
        } catch {
            return ScanSnapshot(sessions: cached ?? [], issue: "Cline sessions could not be read. Their last known data may be stale.")
        }
    }

    private static func session(from row: SQLiteSnapshot.Row) -> CodexSession {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        func date(_ index: Int32) -> Date? { row.text(index).flatMap { fractional.date(from: $0) ?? plain.date(from: $0) } }

        var session = CodexSession(id: row.text(0) ?? UUID().uuidString, agent: .cline)
        session.origin = "Cline · \(row.text(1) ?? "SDK")"
        session.projectPath = row.text(6) ?? row.text(5)
        let metadata = row.text(8).flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(Metadata.self, from: $0) }
        session.model = row.text(4) ?? metadata?.modelId
        session.fallbackName = (metadata?.title ?? row.text(7)).map { String($0.prefix(40)) }
        if let metadata {
            let input = metadata.tokensIn ?? 0, reads = metadata.cacheReads ?? 0, writes = metadata.cacheWrites ?? 0
            let output = metadata.tokensOut ?? 0
            if input + reads + writes + output > 0 {
                session.usage = TokenUsage(input: input + reads + writes, cachedInput: reads, cacheWriteInput: writes,
                                           output: output, total: input + reads + writes + output)
            }
        }
        session.lastActivity = [date(9), date(10), date(11)].compactMap { $0 }.max()
        session.usageObservedAt = session.lastActivity
        session.activeTurnID = row.text(0)
        switch row.text(2) {
        case "running", "pending": session.phase = .running
        case "idle", "completed": session.phase = .completed
        case "failed": session.phase = .attention; session.attention = .error
        case "cancelled": session.phase = .interrupted
        default: session.phase = .unknown
        }
        session.stateChangedAt = date(10) ?? date(11)
        session.isPartialHistory = false
        return session
    }

    private struct Metadata: Decodable {
        let title: String?
        let modelId: String?
        let tokensIn, tokensOut, cacheReads, cacheWrites: Int64?
    }
}
