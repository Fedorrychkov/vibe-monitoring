import Foundation

/// How one agent's sessions are found when each session is a whole JSON document rewritten on every
/// change (Gemini CLI chats, Cline tasks) rather than an appended JSONL journal.
public protocol DocumentFormat: Sendable {
    var agent: AgentKind { get }
    var missingIssue: String { get }
    /// Directories enumerated below `home`; several when the agent runs in more than one host app.
    func roots(home: URL) -> [URL]
    /// Path components below a root, ending with the file name.
    func includes(_ components: [String]) -> Bool
    /// Whether a directory below a root can contain session documents; pruning keeps polling cheap.
    func descends(into components: [String]) -> Bool
    /// Parses one complete document. Nil skips the file (not a session, or unreadable).
    func session(from data: Data, file: URL, root: URL, components: [String], modified: Date) -> CodexSession?
    /// Called on every scan, also for unchanged files, so time-derived state stays current.
    func refresh(_ session: inout CodexSession, modified: Date, now: Date)
}

public extension DocumentFormat {
    func descends(into components: [String]) -> Bool { true }
    func refresh(_ session: inout CodexSession, modified: Date, now: Date) {}
}

public actor DocumentScanner<Format: DocumentFormat> {
    private struct Entry {
        var session: CodexSession
        var size: UInt64
        var modified: Date
        var inode: UInt64
        var parsedAt: Date
    }

    public nonisolated let format: Format
    private var entries: [URL: Entry] = [:]
    private var currentHome: URL?
    private let maximumBytes: Int
    private let maximumFiles: Int
    /// A large document rewritten while a reply streams is parsed again at most this often.
    private let largeReparseInterval: TimeInterval
    private let fileManager = FileManager.default

    public init(format: Format, maximumBytes: Int = 32 * 1024 * 1024, maximumFiles: Int = 40,
                largeReparseInterval: TimeInterval = 5) {
        self.format = format
        self.maximumBytes = max(1024, maximumBytes)
        self.maximumFiles = max(1, maximumFiles)
        self.largeReparseInterval = largeReparseInterval
    }

    public func scan(home: URL, now: Date = Date()) -> ScanSnapshot {
        if home != currentHome {
            entries.removeAll()
            currentHome = home
        }
        let roots = format.roots(home: home).map(\.standardizedFileURL).filter {
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: $0.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        guard !roots.isEmpty else { return ScanSnapshot(issue: format.missingIssue, unavailable: [format.agent]) }

        var enumerationFailed = false
        var candidates: [(url: URL, modified: Date, root: URL, components: [String])] = []
        for root in roots {
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in enumerationFailed = true; return true }
            ) else { enumerationFailed = true; continue }
            let base = root.pathComponents.count
            for case let url as URL in enumerator {
                let components = Array(url.standardizedFileURL.pathComponents.dropFirst(base))
                guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey,
                                                                     .isSymbolicLinkKey, .isDirectoryKey]) else { continue }
                if values.isDirectory == true {
                    if !format.descends(into: components) { enumerator.skipDescendants() }
                    continue
                }
                guard values.isRegularFile == true, values.isSymbolicLink != true, format.includes(components) else { continue }
                candidates.append((url, values.contentModificationDate ?? .distantPast, root, components))
            }
        }
        candidates.sort { $0.modified > $1.modified }
        let selected = Array(candidates.prefix(maximumFiles))
        let selectedURLs = Set(selected.map(\.url))
        entries = entries.filter { selectedURLs.contains($0.key) }
        var errors = enumerationFailed ? 1 : 0
        for candidate in selected {
            do { try update(candidate.url, root: candidate.root, components: candidate.components, now: now) } catch { errors += 1 }
        }
        let sessions = selected.compactMap { candidate -> CodexSession? in
            guard let entry = entries[candidate.url] else { return nil }
            var session = entry.session
            format.refresh(&session, modified: entry.modified, now: now)
            return session
        }
        let issue = errors == 0 ? nil : "Some local \(format.agent.title) sessions could not be read. Their last known data may be stale."
        return ScanSnapshot(sessions: sessions, issue: issue)
    }

    private func update(_ url: URL, root: URL, components: [String], now: Date) throws {
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let modified = attributes[.modificationDate] as? Date ?? .distantPast
        if let previous = entries[url] {
            if previous.size == size, previous.modified == modified, previous.inode == inode { return }
            if size > 2 * 1024 * 1024, now.timeIntervalSince(previous.parsedAt) < largeReparseInterval {
                entries[url]?.session.lastActivity = max(previous.session.lastActivity ?? .distantPast, modified)
                return
            }
        }
        guard size <= UInt64(maximumBytes) else {
            // Too large to parse on a 2-second poll: still listed, with only the file time as evidence.
            var session = entries[url]?.session ?? CodexSession(id: url.deletingPathExtension().lastPathComponent, agent: format.agent)
            session.lastActivity = modified
            entries[url] = Entry(session: session, size: size, modified: modified, inode: inode, parsedAt: now)
            return
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        // A document caught mid-rewrite fails to parse. The previous result stays, with its old size and
        // time, so the next scan tries again.
        guard let session = format.session(from: data, file: url, root: root, components: components, modified: modified) else { return }
        entries[url] = Entry(session: session, size: size, modified: modified, inode: inode, parsedAt: now)
    }
}
