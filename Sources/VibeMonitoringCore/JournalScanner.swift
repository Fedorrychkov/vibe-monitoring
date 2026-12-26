import Foundation

/// How one agent's local JSONL transcripts are found and interpreted.
public protocol JournalFormat: Sendable {
    associatedtype State: Sendable
    var agent: AgentKind { get }
    /// Directory enumerated below `home`.
    func root(home: URL) -> URL
    var missingIssue: String { get }
    /// Path components below `root`, ending with the file name.
    func includes(_ components: [String]) -> Bool
    /// Whether a directory below `root` can contain session files; pruning keeps 2-second polling cheap.
    func descends(into components: [String]) -> Bool
    func makeSession(for file: URL, components: [String]) -> CodexSession
    func initialState() -> State
    /// The first line is applied before a bounded tail is read (Codex keeps session metadata there).
    var readsHeader: Bool { get }
    /// Only lifecycle formats need to look before the bounded tail for a turn start.
    var recoversTurnStart: Bool { get }
    func apply(_ line: Data, to session: inout CodexSession, state: inout State)
    /// Reverse scan used when the file is larger than the tail: nil skips a line; `true` stops at the turn start.
    func turnEvent(in line: Data) -> Bool?
    /// Called on every scan, also for unchanged files, so time-derived state stays current.
    func refresh(_ session: inout CodexSession, state: State, modified: Date, now: Date)
    /// Same as `refresh`, for formats that also look at files next to the journal.
    func refresh(_ session: inout CodexSession, file: URL, state: State, modified: Date, now: Date)
}

public extension JournalFormat {
    func descends(into components: [String]) -> Bool { true }
    var readsHeader: Bool { false }
    var recoversTurnStart: Bool { false }
    func turnEvent(in line: Data) -> Bool? { nil }
    func refresh(_ session: inout CodexSession, state: State, modified: Date, now: Date) {}
    func refresh(_ session: inout CodexSession, file: URL, state: State, modified: Date, now: Date) {
        refresh(&session, state: state, modified: modified, now: now)
    }
}

public enum JournalPolling {
    public static let interval: TimeInterval = 2
    /// How often a polling app walks the journal directories; known journals are still read on every poll.
    public static let listingInterval: TimeInterval = 10
}

public actor JournalScanner<Format: JournalFormat> {
    private struct Cursor {
        var session: CodexSession
        var state: Format.State
        var offset: UInt64
        var modified: Date
        var inode: UInt64
        var framer: LineFramer
    }

    public nonisolated let format: Format
    private var cursors: [URL: Cursor] = [:]
    private var currentHome: URL?
    private let tailBytes: Int
    private let maximumFiles: Int
    private let listingInterval: TimeInterval
    /// The files selected by the last directory walk. Walking thousands of old transcripts costs far more than
    /// checking the selected ones, so polls between walks reuse it.
    private var listing: (files: [(URL, [String])], at: Date)?
    private let fileManager = FileManager.default

    /// With a `listingInterval`, a new or resumed old transcript can appear that much later; known ones are read on
    /// every scan. Zero walks the directory every time.
    public init(format: Format, tailBytes: Int = 2 * 1024 * 1024, maximumFiles: Int = 40, listingInterval: TimeInterval = 0) {
        self.format = format
        self.listingInterval = listingInterval
        self.tailBytes = max(1024, tailBytes)
        self.maximumFiles = max(1, maximumFiles)
    }

    /// `relist` walks the directory now, for an explicit refresh.
    public func scan(home: URL, now: Date = Date(), relist: Bool = false) -> ScanSnapshot {
        if home != currentHome {
            cursors.removeAll()
            listing = nil
            currentHome = home
        }
        let directory = format.root(home: home).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return ScanSnapshot(issue: format.missingIssue, unavailable: [format.agent])
        }

        if !relist, let listing, listingInterval > 0, (0..<listingInterval).contains(now.timeIntervalSince(listing.at)),
           let snapshot = rescan(listing.files, now: now) { return snapshot }

        var enumerationFailed = false
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in enumerationFailed = true; return true }
        ) else { return ScanSnapshot(issue: "The \(format.agent.title) journal directory could not be read.") }

        let base = directory.pathComponents.count
        var candidates: [(URL, Date, [String])] = []
        for case let url as URL in enumerator {
            let components = Array(url.standardizedFileURL.pathComponents.dropFirst(base))
            if url.pathExtension != "jsonl" {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                   !format.descends(into: components) { enumerator.skipDescendants() }
                continue
            }
            guard format.includes(components),
                  let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            candidates.append((url, values.contentModificationDate ?? .distantPast, components))
        }
        candidates.sort { $0.1 > $1.1 }
        let selected = Array(candidates.prefix(maximumFiles))
        let selectedURLs = Set(selected.map(\.0))
        cursors = cursors.filter { selectedURLs.contains($0.key) }
        var errors = enumerationFailed ? 1 : 0

        for (url, _, components) in selected {
            do { try update(url, components: components) } catch { errors += 1 }
        }
        // A failed walk is repeated on the next poll, so its issue does not disappear in between.
        listing = errors == 0 ? (selected.map { ($0.0, $0.2) }, now) : nil
        let sessions = sessions(selected.map(\.0), now: now)
        let issue = errors == 0 ? nil : "Some local \(format.agent.title) journals could not be read. Their last known data may be stale."
        return ScanSnapshot(sessions: sessions, issue: issue)
    }

    /// Nil when a known file is gone or unreadable: the caller walks the directory again.
    private func rescan(_ files: [(URL, [String])], now: Date) -> ScanSnapshot? {
        for (url, components) in files {
            do { try update(url, components: components) } catch { return nil }
        }
        let newest = files.map(\.0).sorted { (cursors[$0]?.modified ?? .distantPast) > (cursors[$1]?.modified ?? .distantPast) }
        return ScanSnapshot(sessions: sessions(newest, now: now))
    }

    private func sessions(_ files: [URL], now: Date) -> [CodexSession] {
        files.compactMap { url in
            guard let cursor = cursors[url] else { return nil }
            var session = cursor.session
            format.refresh(&session, file: url, state: cursor.state, modified: cursor.modified, now: now)
            return session
        }
    }

    private func update(_ url: URL, components: [String]) throws {
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        // A journal can be replaced by a link between directory walks; links are never followed.
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadUnknown) }
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let modified = attributes[.modificationDate] as? Date ?? .distantPast
        let previous = cursors[url]
        if let previous, previous.offset == size, previous.modified == modified, previous.inode == inode { return }

        let canAppend = previous.map {
            $0.inode == inode && size > $0.offset && size - $0.offset <= UInt64(tailBytes)
        } ?? false
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var cursor: Cursor
        if canAppend, let previous {
            cursor = previous
            try handle.seek(toOffset: previous.offset)
        } else {
            var session = format.makeSession(for: url, components: components)
            var state = format.initialState()
            let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
            if format.readsHeader {
                try handle.seek(toOffset: 0)
                let header = try handle.read(upToCount: 1024 * 1024) ?? Data()
                if let newline = header.firstIndex(of: 10) {
                    format.apply(Data(header[..<newline]), to: &session, state: &state)
                }
            }
            if start > 0 {
                // Starting in a JSON line must not turn a fragment into an event.
                try handle.seek(toOffset: start)
                let prefix = try handle.read(upToCount: tailBytes) ?? Data()
                let end = try handle.offset()
                let skipped = prefix.firstIndex(of: 10).map { prefix.distance(from: prefix.startIndex, to: $0) + 1 } ?? prefix.count
                // A long active turn can begin well before the token/activity tail. The reverse scan stops
                // where the tail starts, so no line is applied twice (Claude usage is additive).
                if format.recoversTurnStart {
                    for event in try latestTurnEvents(in: handle, before: start + UInt64(skipped)) {
                        format.apply(event, to: &session, state: &state)
                    }
                }
                cursor = Cursor(session: session, state: state, offset: end, modified: modified, inode: inode,
                                framer: LineFramer())
                cursor.session.isPartialHistory = true
                cursor.framer.consume(Data(prefix.dropFirst(skipped))) { format.apply($0, to: &cursor.session, state: &cursor.state) }
                cursors[url] = cursor
                return
            }
            try handle.seek(toOffset: 0)
            cursor = Cursor(session: session, state: state, offset: 0, modified: modified, inode: inode,
                            framer: LineFramer())
            cursor.session.isPartialHistory = false
        }
        let data = try handle.read(upToCount: tailBytes) ?? Data()
        cursor.framer.consume(data) { format.apply($0, to: &cursor.session, state: &cursor.state) }
        cursor.offset = try handle.offset()
        cursor.modified = modified
        cursors[url] = cursor
    }

    /// Turn events that precede the tail, oldest first, back to the latest turn start.
    private func latestTurnEvents(in handle: FileHandle, before offset: UInt64) throws -> [Data] {
        var events: [Data] = []
        try ReverseJournalReader.read(in: handle, before: offset) { line in
            guard let isStart = format.turnEvent(in: line) else { return true }
            events.append(line)
            return !isStart
        }
        return events.reversed()
    }
}

public struct CodexJournalFormat: JournalFormat {
    private let parser = JournalParser()
    public init() {}
    public var agent: AgentKind { .codex }
    public func root(home: URL) -> URL { home.appendingPathComponent("sessions") }
    public var missingIssue: String { "No sessions directory. Choose your Codex home in Settings." }
    public func includes(_ components: [String]) -> Bool { true }
    public func makeSession(for file: URL, components: [String]) -> CodexSession {
        CodexSession(id: file.deletingPathExtension().lastPathComponent, agent: .codex)
    }
    public func initialState() {}
    public var readsHeader: Bool { true }
    public var recoversTurnStart: Bool { true }
    public func apply(_ line: Data, to session: inout CodexSession, state: inout Void) { parser.apply(line, to: &session) }
    public func turnEvent(in line: Data) -> Bool? {
        parser.turnEventType(in: line).map { $0 == "task_started" }
    }

    public static func defaultHome() -> URL {
        if let home = ProcessInfo.processInfo.environment["CODEX_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: NSString(string: home).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }
}

public typealias CodexScanner = JournalScanner<CodexJournalFormat>

public extension JournalScanner where Format == CodexJournalFormat {
    init(tailBytes: Int = 2 * 1024 * 1024, maximumFiles: Int = 40, listingInterval: TimeInterval = 0) {
        self.init(format: CodexJournalFormat(), tailBytes: tailBytes, maximumFiles: maximumFiles, listingInterval: listingInterval)
    }

    static func defaultHome() -> URL { CodexJournalFormat.defaultHome() }
}

public extension JournalScanner where Format == CodexJournalFormat {
    /// Explicit action only. Keep the normal poll incremental even for multi-GB threads.
    func loadEarlierModels(id: String) async throws {
        guard let (url, cursor) = cursors.first(where: { $0.value.session.id == id }),
              !cursor.session.readFullBreakdown else { return }
        let limit = cursor.session.firstModelBaseline ?? cursor.session.usage?.total ?? 0
        let earlier = try await Self.earlierModels(url: url, inode: cursor.inode, before: cursor.offset, limit: limit)
        guard var current = cursors[url], current.inode == cursor.inode, current.offset >= cursor.offset,
              current.session.id == id, !current.session.readFullBreakdown,
              current.session.firstModelBaseline == cursor.session.firstModelBaseline else { throw CocoaError(.fileReadUnknown) }
        for (name, row) in earlier {
            current.session.modelUsage[name, default: ModelUsage()].add(row.tokens)
        }
        current.session.readFullBreakdown = true
        cursors[url] = current
    }

    private nonisolated static func earlierModels(url: URL, inode: UInt64, before: UInt64, limit: Int64) async throws -> [String: ModelUsage] {
        guard limit > 0 else { return [:] }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_ino == inode, info.st_mode & S_IFMT == S_IFREG,
              info.st_size >= before else { throw CocoaError(.fileReadUnknown) }
        var result = [String: ModelUsage]()
        var ceiling = limit
        let marker = Data("\"token_usage_record\"".utf8)
        let parser = JournalParser()
        try ReverseJournalReader.read(in: file, before: before) { line in
            guard line.prefix(256).range(of: marker) != nil else { return true }
            var record = CodexSession(id: "")
            parser.apply(line, to: &record)
            guard let end = record.lastModelTotal, end <= ceiling, let start = record.firstModelBaseline else { return true }
            ceiling = start
            for (name, row) in record.modelUsage { result[name, default: ModelUsage()].add(row.tokens) }
            return ceiling > 0
        }
        return result
    }
}

extension JournalScanner {
    /// Explicit read only. Bind to the scanned inode & project and cap I/O even on huge transcripts.
    public func latestAssistantText(for session: CodexSession) -> String? {
        guard [.codex, .claude].contains(format.agent), session.projectPath != nil,
              let (url, cursor) = cursors.first(where: { $0.value.session.identity == session.identity }),
              cursor.session.projectPath == session.projectPath else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_ino == cursor.inode, info.st_mode & S_IFMT == S_IFREG,
              info.st_size == cursor.offset else { return nil }
        let start = cursor.offset > 2097152 ? cursor.offset - 2097152 : 0
        do {
            try file.seek(toOffset: start)
            guard let data = try file.read(upToCount: 2097152) else { return nil }
            let lines = data.split(separator: 10, omittingEmptySubsequences: false).dropFirst(start == 0 ? 0 : 1).dropLast()
            for line in lines.reversed() {
                try Task.checkCancellation()
                if let text = Self.assistantText(Data(line), agent: format.agent), !text.isEmpty { return String(text.prefix(16000)) }
            }
        } catch {}
        return nil
    }

    static func assistantText(_ line: Data, agent: AgentKind) -> String? {
        guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = entry["type"] as? String else { return nil }
        let body: [String: Any]
        if agent == .codex, let payload = entry["payload"] as? [String: Any] {
            if type == "event_msg", payload["type"] as? String == "task_complete" { return payload["last_agent_message"] as? String }
            guard type == "response_item", payload["type"] as? String == "message",
                  payload["phase"] as? String != "commentary" else { return nil }
            body = payload
        } else if agent == .claude, type == "assistant", entry["isSidechain"] as? Bool != true,
                  let message = entry["message"] as? [String: Any] { body = message }
        else { return nil }
        guard body["role"] as? String == "assistant", let parts = body["content"] as? [[String: Any]] else { return nil }
        return parts.compactMap { part in
            part["type"] as? String == (agent == .codex ? "output_text" : "text") ? part["text"] as? String : nil
        }.joined(separator: "\n")
    }
}
