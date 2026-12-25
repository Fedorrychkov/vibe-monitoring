import Darwin
import Foundation

/// One permission prompt of a Claude Code session, as passed to a PermissionRequest hook. Kept in memory only.
public struct ClaudePermissionRequest: Identifiable, Sendable, Equatable {
    public struct Field: Sendable, Equatable {
        public var name: String
        public var value: String

        public init(name: String, value: String) { self.name = name; self.value = value }
    }

    public var id: UUID
    public var sessionID: String
    public var directory: String?
    public var tool: String
    /// The complete tool input. Nothing is cut: a decision on a shortened command would be a blind one.
    public var fields: [Field]
    public var receivedAt: Date

    public static let maximumBytes = 256 * 1024
    /// Longer input is answered in the agent, where it can be read properly.
    public static let maximumShown = 6_000
    /// These tools need an actual answer, not a yes or no.
    static let needsAnswer: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    public init(id: UUID = UUID(), sessionID: String, directory: String? = nil, tool: String, fields: [Field], receivedAt: Date = Date()) {
        self.id = id
        self.sessionID = sessionID
        self.directory = directory
        self.tool = tool
        self.fields = fields
        self.receivedAt = receivedAt
    }

    public init?(hookInput data: Data, now: Date = Date()) {
        guard data.count <= Self.maximumBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["hook_event_name"] as? String == "PermissionRequest",
              let session = object["session_id"] as? String, !session.isEmpty,
              let tool = object["tool_name"] as? String, !tool.isEmpty else { return nil }
        let input = object["tool_input"] as? [String: Any] ?? [:]
        // The command first; the agent's own description of it last.
        func rank(_ key: String) -> Int { key == "command" ? 0 : key == "file_path" ? 1 : key == "description" ? 3 : 2 }
        let fields = input.keys.sorted { (rank($0), $0) < (rank($1), $1) }.map {
            Field(name: Self.visible($0), value: Self.visible(Self.text(input[$0]!)))
        }
        self.init(sessionID: session, directory: object["cwd"] as? String, tool: Self.visible(tool), fields: fields, receivedAt: now)
    }

    public var identity: String { "\(AgentKind.claude.rawValue):\(sessionID)" }
    public var projectName: String { directory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Claude Code" }
    /// Whether a yes or no from outside the agent is possible and informed.
    public var isDecidable: Bool {
        !Self.needsAnswer.contains(tool) && !fields.isEmpty
            && fields.reduce(0) { $0 + $1.name.count + $1.value.count } <= Self.maximumShown
    }

    private static func text(_ value: Any) -> String {
        if let text = value as? String { return text }
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? String(describing: value)
    }

    /// Control and formatting characters (bidirectional overrides, zero-width, escapes) can make a command look like
    /// another one, so they are spelled out.
    static func visible(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar == "\n" || scalar == "\t": result.unicodeScalars.append(scalar)
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned:
                result += "\\u{\(String(scalar.value, radix: 16))}"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

public enum ClaudePermissionDecision: Sendable, Equatable {
    case allowOnce, deny
    /// No decision: Claude Code continues with its own prompt.
    case answerInAgent

    var hookOutput: Data {
        let decision: String
        switch self {
        case .allowOnce: decision = #"{"behavior":"allow"}"#
        case .deny: decision = #"{"behavior":"deny","message":"The user denied this request in VibeMonitoring."}"#
        case .answerInAgent: return Data()
        }
        return Data(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":\#(decision)}}"#.utf8 + [0x0A])
    }
}

/// Listens on a Unix socket in the app's support directory for the permission hook. Only processes of the same user
/// can connect. Every path without an explicit answer (timeout, app quit, malformed input) replies with nothing,
/// which leaves the prompt to Claude Code.
public final class ClaudePermissionServer: @unchecked Sendable {
    public enum Event: Sendable {
        case received(ClaudePermissionRequest)
        /// No longer waiting here: timed out, or answered in the agent first.
        case ended(UUID)
    }

    public enum ServerError: LocalizedError {
        case unavailable(String)
        public var errorDescription: String? {
            switch self { case .unavailable(let reason): return "Claude Code permission bridge is unavailable: \(reason)" }
        }
    }

    private struct Client { let descriptor: Int32; let deadline: Date; var data = Data(); var request: UUID?; var source: DispatchSourceRead? }

    public let socketURL: URL
    private let answerWindow: TimeInterval
    private let queue = DispatchQueue(label: "dev.vibemonitoring.permissions")
    private let handler: @Sendable (Event) -> Void
    private var listener: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var clients: [Int32: Client] = [:]
    private static let maximumClients = 32

    public init(socketURL: URL, answerWindow: TimeInterval = 60, handler: @escaping @Sendable (Event) -> Void) {
        self.socketURL = socketURL
        self.answerWindow = answerWindow
        self.handler = handler
    }

    deinit {
        listener?.cancel()
        timer?.cancel()
        for client in clients.values {
            client.source?.cancel()
            if client.request != nil { client.source?.resume() }
        }
    }

    public func start() throws {
        try queue.sync {
            guard listener == nil else { return }
            try? FileManager.default.createDirectory(at: socketURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if Self.isListening(socketURL.path) { throw ServerError.unavailable("another VibeMonitoring is already listening.") }
            var info = stat()
            if lstat(socketURL.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFSOCK else { throw ServerError.unavailable("its socket path is taken by a file.") }
                unlink(socketURL.path)
            }
            let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
            guard descriptor >= 0 else { throw ServerError.unavailable("no socket.") }
            let previousMask = umask(0o177)
            let bound = Self.withAddress(socketURL.path) { bind(descriptor, $0, $1) }
            umask(previousMask)
            guard bound == 0, listen(descriptor, 16) == 0 else { close(descriptor); throw ServerError.unavailable("the socket could not be opened.") }
            Self.prepare(descriptor)
            let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            source.setEventHandler { [weak self] in self?.accept(descriptor) }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            listener = source
        }
    }

    public func stop() {
        queue.sync {
            guard listener != nil else { return }
            listener?.cancel()
            listener = nil
            unlink(socketURL.path)
            for descriptor in Array(clients.keys) { finish(descriptor, .answerInAgent) }
        }
    }

    /// False when the prompt was already answered elsewhere or timed out.
    public func answer(_ id: UUID, _ decision: ClaudePermissionDecision) -> Bool {
        queue.sync {
            guard let client = clients.values.first(where: { $0.request == id }) else { return false }
            // The cleanup timer may not have fired yet when a late click arrives.
            guard Date() < client.deadline, Self.isConnected(client.descriptor) else {
                finish(client.descriptor, .answerInAgent)
                return false
            }
            finish(client.descriptor, decision)
            return true
        }
    }

    // MARK: - On `queue`

    private func accept(_ listening: Int32) {
        let descriptor = Darwin.accept(listening, nil, nil)
        guard descriptor >= 0 else { return }
        var user = uid_t(), group = gid_t()
        guard getpeereid(descriptor, &user, &group) == 0, user == getuid(), clients.count < Self.maximumClients else { close(descriptor); return }
        Self.prepare(descriptor)
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.read(descriptor) }
        source.setCancelHandler { close(descriptor) }
        clients[descriptor] = Client(descriptor: descriptor, deadline: Date().addingTimeInterval(answerWindow), source: source)
        source.resume()
        startTimer()
    }

    private func read(_ descriptor: Int32) {
        guard clients[descriptor] != nil, clients[descriptor]?.request == nil else { return }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count > 0 {
                clients[descriptor]?.data.append(contentsOf: buffer[..<count])
                if (clients[descriptor]?.data.count ?? 0) > ClaudePermissionRequest.maximumBytes { finish(descriptor, .answerInAgent); return }
                continue
            }
            if count < 0, errno == EAGAIN || errno == EINTR { return }
            break
        }
        // End of input: the hook sent everything and now waits for the reply.
        guard let data = clients[descriptor]?.data, let request = ClaudePermissionRequest(hookInput: data) else {
            finish(descriptor, .answerInAgent)
            return
        }
        clients[descriptor]?.data = Data()
        clients[descriptor]?.request = request.id
        // The source would fire continuously at end of input; the timer watches for a closed peer instead.
        clients[descriptor]?.source?.suspend()
        handler(.received(request))
        if !request.isDecidable { finish(descriptor, .answerInAgent) }
    }

    private func finish(_ descriptor: Int32, _ decision: ClaudePermissionDecision) {
        guard let client = clients.removeValue(forKey: descriptor) else { return }
        let output = [UInt8](decision.hookOutput)
        if !output.isEmpty { _ = Darwin.write(descriptor, output, output.count) }
        // A suspended source must be resumed before it is released.
        client.source?.cancel()
        if client.request != nil { client.source?.resume() }
        if let id = client.request { handler(.ended(id)) }
        if clients.isEmpty { timer?.cancel(); timer = nil }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + 0.5, repeating: 0.5)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Date()
            for client in Array(clients.values) where now >= client.deadline || !Self.isConnected(client.descriptor) {
                finish(client.descriptor, .answerInAgent)
            }
        }
        source.resume()
        timer = source
    }

    // MARK: - Sockets

    private static func prepare(_ descriptor: Int32) {
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// The hook closes its sending side after the request, so end of input is normal; a fully closed peer has no name.
    private static func isConnected(_ descriptor: Int32) -> Bool {
        var address = sockaddr_un()
        var length = socklen_t(MemoryLayout<sockaddr_un>.size)
        return withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(descriptor, $0, &length) }
        } == 0
    }

    private static func isListening(_ path: String) -> Bool {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return withAddress(path) { connect(descriptor, $0, $1) } == 0
    }

    private static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { errno = ENAMETOOLONG; return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}

/// Claude Code's user settings file, changed only when the user connects or disconnects something.
struct ClaudeSettingsFile {
    /// Resolved so a symlinked settings.json (dotfiles) is updated in place rather than replaced.
    let url: URL

    init(claudeHome: URL) { url = claudeHome.appendingPathComponent("settings.json").resolvingSymlinksInPath() }

    func load() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClaudeStatusLineBridge.BridgeError.unreadableSettings
        }
        return object
    }

    /// Keeps the file's permissions: settings can hold secrets in `env`.
    func save(_ settings: [String: Any]) throws {
        let permissions = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions]
        var data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        try data.write(to: url, options: .atomic)
        if let permissions { try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path) }
    }

    func backUp(to backup: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: backup)
            try FileManager.default.copyItem(at: url, to: backup)
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
    }
}

/// Adds one PermissionRequest hook to Claude Code that asks the running app. Other hooks are left as they are.
public struct ClaudePermissionHook: Sendable {
    public enum HookError: LocalizedError {
        case unexpectedHooks
        public var errorDescription: String? { "The hooks section of settings.json has an unexpected format. It was not changed." }
    }

    public let claudeHome: URL
    public let supportDirectory: URL
    /// Backstop in seconds; the app itself lets go after a minute.
    static let timeout = 75

    public init(claudeHome: URL = ClaudeJournalFormat.defaultHome(), supportDirectory: URL = ClaudeStatusLineBridge.defaultSupportDirectory()) {
        self.claudeHome = claudeHome
        self.supportDirectory = supportDirectory
    }

    private var settings: ClaudeSettingsFile { ClaudeSettingsFile(claudeHome: claudeHome) }
    public var settingsURL: URL { settings.url }
    public var socketURL: URL { supportDirectory.appendingPathComponent("claude.sock") }
    public var scriptURL: URL { supportDirectory.appendingPathComponent("claude-permission.sh") }
    public var backupURL: URL { claudeHome.appendingPathComponent("settings.json.vibemonitoring-hooks-backup") }
    /// A missing script (the support folder was deleted) must not break Claude Code.
    public var command: String { "[ ! -f \(quoted(scriptURL)) ] || sh \(quoted(scriptURL))" }

    private func quoted(_ url: URL) -> String { ClaudeStatusLineBridge.shellQuoted(url.path) }

    /// Without a running app the hook ends at once with no decision, so Claude Code shows its own prompt.
    var script: String {
        """
        #!/bin/sh
        # VibeMonitoring: offers Claude Code permission prompts to the menu bar app. No answer means no decision.
        # Remove from VibeMonitoring Settings › Agents.
        socket=\(quoted(socketURL))
        # Also covers a socket left behind by a crash.
        /usr/bin/nc -U -w 1 "$socket" </dev/null >/dev/null 2>&1 || exit 0
        exec /usr/bin/nc -U -w \(Self.timeout - 5) "$socket" 2>/dev/null

        """
    }

    public var isInstalled: Bool {
        guard let settings = try? settings.load(), let entries = try? entries(in: settings) else { return false }
        return entries.contains { commands($0).contains(command) }
    }

    public func install() throws {
        var values = try settings.load()
        var entries = try entries(in: values)
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        guard !entries.contains(where: { commands($0).contains(command) }) else { return }
        try settings.backUp(to: backupURL)
        entries.append(["hooks": [["type": "command", "command": command, "timeout": Self.timeout] as [String: Any]]])
        var hooks = values["hooks"] as? [String: Any] ?? [:]
        hooks["PermissionRequest"] = entries
        values["hooks"] = hooks
        try settings.save(values)
    }

    public func updateScriptIfInstalled() {
        guard isInstalled, (try? String(contentsOf: scriptURL, encoding: .utf8)) != script else { return }
        try? script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
    }

    /// Removes only this hook; an entry or section that becomes empty goes with it.
    public func uninstall() throws {
        var values = try settings.load()
        let current = try entries(in: values)
        if current.contains(where: { commands($0).contains(command) }) {
            let kept = current.compactMap { entry -> [String: Any]? in
                guard let list = entry["hooks"] as? [[String: Any]] else { return entry }
                let others = list.filter { $0["command"] as? String != command }
                if others.count == list.count { return entry }
                if others.isEmpty { return nil }
                var changed = entry
                changed["hooks"] = others
                return changed
            }
            var hooks = values["hooks"] as? [String: Any] ?? [:]
            hooks["PermissionRequest"] = kept.isEmpty ? nil : kept
            values["hooks"] = hooks.isEmpty ? nil : hooks
            try settings.save(values)
        }
        try? FileManager.default.removeItem(at: scriptURL)
    }

    private func entries(in settings: [String: Any]) throws -> [[String: Any]] {
        guard let hooks = settings["hooks"] else { return [] }
        guard let hooks = hooks as? [String: Any] else { throw HookError.unexpectedHooks }
        guard let value = hooks["PermissionRequest"] else { return [] }
        guard let entries = value as? [[String: Any]] else { throw HookError.unexpectedHooks }
        return entries
    }

    private func commands(_ entry: [String: Any]) -> [String] {
        (entry["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
    }
}

public extension ClaudePermissionRequest {
    var reason: AttentionReason {
        switch tool {
        case "AskUserQuestion": return .question
        case "ExitPlanMode": return .plan
        default: return .command
        }
    }
}
