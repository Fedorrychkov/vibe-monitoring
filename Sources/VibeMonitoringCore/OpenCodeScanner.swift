import Foundation

/// OpenCode keeps every session in one SQLite database: `~/.local/share/opencode/opencode.db`
/// (`$XDG_DATA_HOME/opencode`, `$OPENCODE_DB`; other release channels use `opencode-<channel>.db`).
/// Read against the `session_v2` schema of opencode main (December 2026).
///
/// The database is opened read-only with a short busy timeout, so OpenCode's writes are never blocked
/// for long, and it is queried again only when the database or its WAL changes. Permission prompts are
/// kept in OpenCode's memory, not in the database, so a turn waiting for approval reads as active.
public actor OpenCodeScanner {
    private struct Fingerprint: Equatable { var size: UInt64; var modified: Date }

    private var fingerprints: [URL: [Fingerprint?]] = [:]
    private var cached: [URL: [CodexSession]] = [:]
    private let maximumSessions: Int
    private let fileManager = FileManager.default

    public init(maximumSessions: Int = 40) { self.maximumSessions = max(1, maximumSessions) }

    public static func defaultHome() -> URL {
        if let data = ProcessInfo.processInfo.environment["XDG_DATA_HOME"], !data.isEmpty {
            return URL(fileURLWithPath: NSString(string: data).expandingTildeInPath).appendingPathComponent("opencode")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/opencode")
    }

    /// `opencode.db` plus per-channel databases; `$OPENCODE_DB` replaces the list.
    public func databases(home: URL) -> [URL] {
        if let override = ProcessInfo.processInfo.environment["OPENCODE_DB"], !override.isEmpty, override != ":memory:" {
            let expanded = NSString(string: override).expandingTildeInPath
            return [expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : home.appendingPathComponent(expanded)]
        }
        let names = (try? fileManager.contentsOfDirectory(atPath: home.path)) ?? []
        return names.filter { $0.hasPrefix("opencode") && $0.hasSuffix(".db") }.sorted().map { home.appendingPathComponent($0) }
    }

    public func scan(home: URL, now: Date = Date()) -> ScanSnapshot {
        let files = databases(home: home).filter { fileManager.fileExists(atPath: $0.path) }
        guard !files.isEmpty else { return ScanSnapshot(issue: "No OpenCode database.", unavailable: [.opencode]) }
        var sessions: [CodexSession] = []
        var issue: String?
        for file in files {
            let print = [file, URL(fileURLWithPath: file.path + "-wal")].map(fingerprint)
            if fingerprints[file] != print || cached[file] == nil {
                do {
                    cached[file] = try Self.read(file, limit: maximumSessions)
                    fingerprints[file] = print
                } catch let error as ReadError {
                    issue = error.message
                } catch {
                    issue = "The OpenCode database could not be read. Its last known data may be stale."
                }
            }
            sessions += cached[file] ?? []
        }
        sessions.sort { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
        return ScanSnapshot(sessions: Array(sessions.prefix(maximumSessions)), issue: issue)
    }

    private func fingerprint(_ url: URL) -> Fingerprint? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else { return nil }
        return Fingerprint(size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
                           modified: attributes[.modificationDate] as? Date ?? .distantPast)
    }

    struct ReadError: Error { let message: String }

    static let query = """
        SELECT s.id, s.directory, p.worktree, s.title, s.model, s.version,
               s.tokens_input, s.tokens_output, s.tokens_reasoning, s.tokens_cache_read, s.tokens_cache_write,
               s.time_updated, s.time_busy, s.time_idle, s.idle_outcome,
               (SELECT MAX(m.time_updated) FROM session_message m WHERE m.session_id = s.id) AS message_time
        FROM session_v2 s LEFT JOIN project p ON p.id = s.project_id
        WHERE s.parent_id IS NULL AND s.time_archived IS NULL
        ORDER BY MAX(s.time_updated, COALESCE(s.time_busy, 0), COALESCE(s.time_idle, 0)) DESC
        LIMIT ?
        """

    static func read(_ file: URL, limit: Int) throws -> [CodexSession] {
        do {
            return try SQLiteSnapshot.rows(file, query: query, limit: limit, map: session(from:))
        } catch SQLiteSnapshot.Failure.schema {
            throw ReadError(message: "This OpenCode version stores sessions in a format VibeMonitoring does not read yet.")
        } catch {
            throw ReadError(message: "The OpenCode database is busy or unreadable. Its last known data may be stale.")
        }
    }

    private static func session(from row: SQLiteSnapshot.Row) -> CodexSession {
        let text = row.text, integer = row.integer
        func date(_ index: Int32) -> Date? { integer(index).map { Date(timeIntervalSince1970: Double($0) / 1000) } }

        var session = CodexSession(id: text(0) ?? UUID().uuidString, agent: .opencode)
        session.projectPath = text(2) ?? text(1)
        if session.projectPath == "/" { session.projectPath = text(1) }
        session.fallbackName = text(3)
        session.origin = text(5).map { "OpenCode \($0)" } ?? "OpenCode"
        if let data = text(4)?.data(using: .utf8),
           let model = try? JSONDecoder().decode(OpenCodeModel.self, from: data) {
            session.model = [model.providerID, model.id].compactMap { $0 }.joined(separator: "/")
        }
        let input = integer(6) ?? 0, output = integer(7) ?? 0, reasoning = integer(8) ?? 0
        let cacheRead = integer(9) ?? 0, cacheWrite = integer(10) ?? 0
        if input + output + reasoning + cacheRead + cacheWrite > 0 {
            // OpenCode counts cached tokens separately from input; totals follow Codex (input includes cache).
            session.usage = TokenUsage(input: input + cacheRead + cacheWrite, cachedInput: cacheRead, cacheWriteInput: cacheWrite,
                                       output: output, reasoningOutput: reasoning,
                                       total: input + cacheRead + cacheWrite + output + reasoning)
        }
        let busy = date(12), idle = date(13)
        session.lastActivity = [date(11), busy, idle, date(15)].compactMap { $0 }.max()
        session.usageObservedAt = session.lastActivity
        if let busy, idle.map({ busy > $0 }) ?? true {
            // A shutdown leaves the session busy; the usual 3-minute staleness check covers it.
            session.phase = .running
            session.stateChangedAt = busy
        } else if let idle {
            switch text(14) {
            case "succeeded": session.phase = .completed
            case "interrupted": session.phase = .interrupted
            case "failed": session.phase = .attention; session.attention = .error
            default: session.phase = .unknown
            }
            session.stateChangedAt = idle
        }
        session.isPartialHistory = false
        return session
    }
}

private struct OpenCodeModel: Decodable {
    let id: String?
    let providerID: String?
}
