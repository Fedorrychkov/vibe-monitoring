import Foundation

/// A separate, on-demand reader. Keep only dated counters and identifiers in memory.
/// The dashboard's bounded live scan and cumulative cost snapshots are independent.
public actor UsageHistoryScanner {
    private struct Journal {
        var inode: UInt64
        var size: UInt64
        var modified: Date
        var offset: UInt64 = 0
        var events: [String: UsageEvent] = [:]
        var legacy: [String: UsageEvent] = [:]
        var sessionFolder: String?
        var context: (turn: String?, model: String?, folder: String?)?
        var skipped = 0
    }

    private struct CodexLine: Decodable {
        struct Payload: Decodable {
            struct Info: Decodable { let last_token_usage, total_token_usage: Counters? }
            let model, turn_id, response_id, type: String?
            let cwd: Folder?
            let thread_token_usage, usage: Counters?
            let info: Info?
        }
        let timestamp: String?
        let type: String
        let payload: Payload
    }

    // Bad path metadata must never discard otherwise usable token counters.
    private struct Folder: Decodable {
        let value: String?
        init(from decoder: Decoder) throws {
            let raw = try? decoder.singleValueContainer().decode(String.self)
            value = raw.flatMap { $0.hasPrefix("/") && $0.utf8.count <= 4096 && !$0.contains("\0") ? $0 : nil }
        }
    }

    private struct ClaudeLine: Decodable {
        struct Message: Decodable {
            let id, model: String?
            let usage: ClaudeUsage?
        }
        let type: String
        let timestamp, requestId, sessionId: String?
        let cwd: Folder?
        let isSidechain: Bool?
        let message: Message?
    }

    private var journals = [URL: Journal]()
    private let decoder = JSONDecoder()
    private let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private let plain = Date.ISO8601FormatStyle()
    private let codexMarkers = ["\"token_usage_record\"", "\"turn_context\"", "\"token_count\"", "\"session_meta\""].map { Data($0.utf8) }
    private let claudeMarker = Data("\"assistant\"".utf8)

    public init() {}

    public func scan(codexHome: URL?, claudeHome: URL?, teamEnabled: Bool, mapping: TeamClaudeClient.Mapping?,
                     now: Date = Date(), calendar: Calendar = .current,
                     worktrees: WorktreeSnapshot? = nil,
                     progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> UsageHistory {
        var result = UsageHistory(checked: now, calendar: calendar)
        let locations = ProjectLocations(worktrees)
        var resolved: [String: UsageProject] = [:]
        let starts = Dictionary(uniqueKeysWithValues: UsagePeriod.allCases.map { ($0, $0.start(at: now, calendar: calendar)) })
        let start = UsagePeriod.month.start(at: now, calendar: calendar)
        var files: [(url: URL, agent: AgentKind, date: Date)] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        for (root, agent) in [(codexHome?.appendingPathComponent("sessions"), AgentKind.codex),
                              (claudeHome?.appendingPathComponent("projects"), .claude)] {
            guard let root, FileManager.default.fileExists(atPath: root.path) else { continue }
            var failed = false
            guard let listing = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in failed = true; return true })
            else { result.skipped += 1; continue }
            for case let file as URL in listing {
                try Task.checkCancellation()
                guard let attrs = try? file.resourceValues(forKeys: Set(keys)) else { failed = true; continue }
                if attrs.isSymbolicLink == true { continue }
                if agent == .claude && listing.level >= 2 && attrs.isDirectory == true { listing.skipDescendants(); continue }
                guard file.pathExtension == "jsonl", attrs.isRegularFile == true,
                      agent != .claude || listing.level == 2,
                      let modified = attrs.contentModificationDate, modified >= start else { continue }
                files.append((file, agent, modified))
            }
            if failed { result.skipped += 1 }
        }
        let selected = Set(files.map(\.url))
        journals = journals.filter { selected.contains($0.key) }
        var seen = Set<String>()
        for (index, entry) in files.sorted(by: { $0.date > $1.date }).enumerated() {
            try Task.checkCancellation()
            progress(index, files.count)
            let id = entry.url.deletingPathExtension().lastPathComponent

            do {
                try update(entry.url, agent: entry.agent, modified: entry.date, since: start)
                guard let journal = journals[entry.url] else { continue }
                result.files += 1
                result.skipped += journal.skipped
                // Older Codex files have only token_count. Never mix the two streams.
                let events = journal.events.isEmpty ? journal.legacy : journal.events
                for (key, event) in events where seen.insert(key).inserted {
                    let source: String
                    if entry.agent == .codex { source = "Codex" }
                    else if teamEnabled { source = mapping?.usageSource(for: event.claudeSession ?? id) ?? "Claude · provider unknown" }
                    else { source = "Claude Code" }
                    let project: UsageProject
                    if let folder = event.folder {
                        if let cached = resolved[folder] { project = cached }
                        else {
                            project = UsageProject(path: locations.match(folder)?.repository.mainPath ?? folder)
                            resolved[folder] = project
                        }
                    } else { project = .unknown }
                    result.include(event, source: source, project: project, starts: starts)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { result.skipped += 1 }
        }
        return result
    }

    private func update(_ url: URL, agent: AgentKind, modified: Date, since: Date) throws {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { throw CocoaError(.fileReadUnknown) }
        let size = UInt64(info.st_size)
        if let old = journals[url], old.inode == info.st_ino, old.size == size, old.modified == modified { return }
        var state = Journal(inode: info.st_ino, size: size, modified: modified)
        if let old = journals[url], old.inode == info.st_ino, size > old.size {
            state = old
            state.modified = modified
            state.size = size
        }
        let name = url.lastPathComponent
        try file.seek(toOffset: state.offset)
        var position = state.offset
        var pending = Data()
        var discarding = false
        while position < size {
            try Task.checkCancellation()
            // Drain Foundation's temporary data and date objects per block, even on a long-lived actor.
            try autoreleasepool {
                let count = Int(min(512 * 1024, size - position))
                guard let block = try file.read(upToCount: count), !block.isEmpty else { throw CocoaError(.fileReadUnknown) }
                // Scan newlines in bulk. Do not copy prompts or decode tool output into objects.
                block.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    guard let base = bytes.baseAddress else { return }
                    var offset = 0
                    while offset < bytes.count {
                        let hit = memchr(base.advanced(by: offset), 10, bytes.count - offset)
                        let end = hit.map { base.distance(to: UnsafeRawPointer($0)) } ?? bytes.count
                        let part = block[offset..<end]
                        if !discarding && pending.count + part.count > 8 * 1024 * 1024 {
                            // Very large tool results do not carry usage. Flag only possible usage records.
                            if candidate(pending, agent: agent) { state.skipped += 1 }
                            discarding = true
                            pending = Data()
                        }
                        if end == bytes.count {
                            if !discarding { pending.append(part) }
                            break
                        }
                        if !discarding {
                            if pending.isEmpty { consume(part, name: name, agent: agent, since: since, state: &state) }
                            else {
                                pending.append(part)
                                consume(pending, name: name, agent: agent, since: since, state: &state)
                            }
                        }
                        pending = Data()
                        discarding = false
                        offset = end + 1
                        state.offset = position + UInt64(offset)
                    }
                }
                position += UInt64(block.count)
            }
        }
        journals[url] = state
    }

    private func date(_ stamp: String?) -> Date? {
        guard let stamp else { return nil }
        // Avoid an ICU date formatter and a failed parse for every whole-second event.
        return try? (stamp.contains(".") ? fractional : plain).parse(stamp)
    }

    private func candidate(_ data: Data, agent: AgentKind) -> Bool {
        let prefix = data.prefix(512)
        if agent == .claude { return prefix.range(of: claudeMarker) != nil }
        return codexMarkers.contains(where: { prefix.range(of: $0) != nil })
    }

    private func consume(_ data: Data, name: String, agent: AgentKind, since: Date, state: inout Journal) {
        guard candidate(data, agent: agent) else { return }
        var claudeSession: String?
        let folder: String?
        let model: String?, time: Date?, tokens: TokenUsage?, key: String
        var hourWrites: Int64 = 0
        var fromTurn = false
        var legacy = false
        if agent == .codex {
            guard let line = try? decoder.decode(CodexLine.self, from: data) else { return }
            let p = line.payload
            if line.type == "session_meta" {
                state.sessionFolder = p.cwd?.value
                state.context = nil
                return
            }
            if line.type == "turn_context" {
                state.context = (p.turn_id, p.model, p.cwd?.value)
                return
            }
            if line.type == "token_usage_record" {
                tokens = p.usage?.value
                if let id = p.response_id, !id.isEmpty { key = "c:" + id }
                else if let end = p.thread_token_usage?.total { key = "c:\(name):\(end)" }
                else { state.skipped += 1; return }
            } else if line.type == "event_msg", p.type == "token_count",
                      let end = p.info?.total_token_usage?.total, state.events.isEmpty {
                tokens = p.info?.last_token_usage?.value
                key = "l:\(name):\(end)"
                legacy = true
            } else { return }
            time = date(line.timestamp)
            let context = state.context.flatMap { $0.turn != nil && $0.turn == p.turn_id ? $0.model : nil }
            let sameTurn = p.turn_id == nil || state.context?.turn == p.turn_id
            folder = p.cwd?.value ?? (sameTurn ? state.context?.folder : nil) ?? state.sessionFolder
            model = p.model ?? context
            fromTurn = p.model == nil && context != nil
        } else {
            guard let line = try? decoder.decode(ClaudeLine.self, from: data), line.type == "assistant",
                  line.isSidechain != true, let message = line.message, message.model != "<synthetic>" else { return }
            guard let id = message.id ?? line.requestId, !id.isEmpty else { state.skipped += 1; return }
            claudeSession = line.sessionId
            folder = line.cwd?.value
            key = "a:" + id
            model = message.model
            tokens = message.usage?.value
            hourWrites = message.usage?.creation?.ephemeral_1h_input_tokens ?? 0
            time = date(line.timestamp)
        }
        guard let time, let tokens else { state.skipped += 1; return }
        guard time >= since, tokens.total > 0 else { return }
        guard tokens.cachedInput <= tokens.input, tokens.cacheWriteInput <= tokens.input - tokens.cachedInput else {
            state.skipped += 1
            return
        }
        let label = model.flatMap { $0.isEmpty ? nil : $0 } ?? "Unattributed"
        let price = TokenPrices.estimate(agent: agent, model: label, usage: tokens, hourWrites: hourWrites)
        let event = UsageEvent(claudeSession: claudeSession, folder: folder, time: time, model: label, tokens: tokens, price: price, fromTurn: fromTurn)
        if legacy { state.legacy[key] = event }
        else {
            if !state.legacy.isEmpty { state.legacy.removeAll() }
            state.events[key] = event
        }
    }
}
