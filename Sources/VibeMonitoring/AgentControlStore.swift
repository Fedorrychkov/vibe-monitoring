import AppKit
import SwiftUI
import UserNotifications
import VibeMonitoringCore

/// Everything that acts on an agent. Opening a session is always available; sending and answering are off until the
/// user turns them on, and nothing is sent or decided without a click.
@MainActor
final class AgentControlStore: ObservableObject {
    enum Target {
        case app(NSRunningApplication)
        case codex(URL)
        case terminal
        case teamTerminal

        var title: String {
            switch self {
            case .app(let app): return "Open \(app.localizedName ?? "app")"
            case .codex: return "Open in Codex"
            case .teamTerminal: return "Resume with TeamClaude"
            case .terminal: return "Resume in Terminal"
            }
        }
    }

    /// Permission prompts waiting for a click here.
    @Published private(set) var pending: [ClaudePermissionRequest] = []
    @Published private(set) var claudeConnected = false
    @Published private(set) var issue: String?
    /// Result of the last action per session.
    @Published private(set) var notes: [String: String] = [:]
    @Published private(set) var busy: Set<String> = []
    /// Unsent text, kept while a session moves between sections. Memory only.
    @Published var drafts: [String: String] = [:]
    @Published var localChat = false {
        didSet {
            if !localChat {
                chat.stop()
                harness.stop()
                harness.preview = nil
            }
        }
    }
    let chat = ChatSession()
    let harness = HarnessSession()
    let tasks: TaskBoard
    @Published var codexMessages: Bool {
        didSet { if !demo { UserDefaults.standard.set(codexMessages, forKey: "codexMessages") } }
    }

    /// Prompts left to the agent; the session waits until its journal moves on.
    private var asked: [String: (at: Date, reason: AttentionReason)] = [:]
    private var answered: Set<UUID> = []
    private var server: ClaudePermissionServer?
    private var quitObserver: NSObjectProtocol?
    private let demo: Bool
    var onRequest: (ClaudePermissionRequest) -> Void = { _ in }

    init(demo: Bool) {
        self.demo = demo
        tasks = TaskBoard(demo: demo)
        codexMessages = !demo && UserDefaults.standard.bool(forKey: "codexMessages")
    }

    var isActive: Bool { claudeConnected || codexMessages || localChat }

    /// Listens only when the user connected the hook before.
    func start() {
        guard !demo else { return }
        let hook = ClaudePermissionHook()
        claudeConnected = hook.isInstalled
        guard claudeConnected, server == nil else { return }
        hook.updateScriptIfInstalled()
        let server = ClaudePermissionServer(socketURL: hook.socketURL) { [weak self] event in
            Task { @MainActor [weak self] in self?.handle(event) }
        }
        do {
            try server.start()
            self.server = server
            issue = nil
        } catch { issue = error.localizedDescription }
        // Quitting hands waiting prompts back to Claude Code and removes the socket.
        if quitObserver == nil {
            quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.server?.stop() }
            }
        }
    }

    // MARK: - Claude Code permissions

    private func handle(_ event: ClaudePermissionServer.Event) {
        switch event {
        case .received(let request):
            if request.isDecidable { pending.append(request) } else { asked[request.identity] = (request.receivedAt, request.reason); objectWillChange.send() }
            onRequest(request)
        case .ended(let id):
            guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
            let request = pending.remove(at: index)
            if answered.remove(id) == nil { asked[request.identity] = (request.receivedAt, request.reason) }
        }
    }

    func answer(_ request: ClaudePermissionRequest, _ decision: ClaudePermissionDecision) {
        if decision != .answerInAgent { answered.insert(request.id) }
        if server?.answer(request.id, decision) != true, !demo {
            answered.remove(request.id)
            notes[request.identity] = "That prompt was already answered or timed out."
        }
        if demo { pending.removeAll { $0.id == request.id } }
    }

    func isWaiting(_ session: CodexSession, now: Date = Date()) -> Bool {
        waitingSince(session, now: now) != nil
    }

    func waitingSince(_ session: CodexSession, now: Date = Date()) -> Date? {
        if let request = pending.last(where: { $0.identity == session.identity }) { return request.receivedAt }
        guard let date = asked[session.identity]?.at, now.timeIntervalSince(date) < SessionSections.waitingWindow,
              (session.lastActivity ?? .distantPast) <= date.addingTimeInterval(1) else { return nil }
        return date
    }

    func reason(for session: CodexSession) -> AttentionReason? {
        if let request = pending.last(where: { $0.identity == session.identity }) { return request.reason }
        return isWaiting(session) ? asked[session.identity]?.reason : nil
    }

    func connectClaude() {
        let hook = ClaudePermissionHook()
        let alert = NSAlert()
        alert.messageText = "Answer Claude Code permission prompts here?"
        alert.informativeText = """
        VibeMonitoring will add one PermissionRequest hook to \(hook.settingsURL.path). Claude Code then offers each \
        permission prompt to this app, which shows the whole command with Allow once and Deny.

        Nothing is approved without your click, and there is no "always allow". With no answer in a minute, or when \
        VibeMonitoring is not running, Claude Code asks as usual. In a terminal its own prompt may appear only after that \
        minute; "Answer in Claude Code" hands it over at once.

        Commands are shown but never saved or sent. Other hooks stay; a backup is written to \
        \(hook.backupURL.lastPathComponent), and settings.json is rewritten with sorted keys.
        """
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard !demo, alert.runModal() == .alertFirstButtonReturn else { return }
        do { try hook.install(); issue = nil } catch { issue = error.localizedDescription }
        start()
    }

    func disconnectClaude() {
        guard !demo else { return }
        do { try ClaudePermissionHook().uninstall(); issue = nil } catch { issue = error.localizedDescription; return }
        server?.stop()
        server = nil
        claudeConnected = false
    }

    // MARK: - Opening

    /// The app that already shows the session, then Codex by link, then a terminal.
    func target(for session: CodexSession, load: ProcessLoadReport?) -> Target? {
        let roots = load?.snapshot.agentRoots(for: session) ?? []
        let hosts = roots.map(Self.host)
        // Several processes in one project: only a common host is certain.
        let host = hosts.isEmpty || hosts.contains { $0 == nil } || Set(hosts.compactMap { $0?.processIdentifier }).count != 1 ? nil : hosts[0]
        if let link = AgentActions.codexLink(for: session), let handler = NSWorkspace.shared.urlForApplication(toOpen: link),
           host == nil || host?.bundleURL?.standardizedFileURL == handler.standardizedFileURL { return .codex(link) }
        if let host { return .app(host) }
        guard !isWaiting(session), AgentActions.canResumeInTerminal(session, load: load),
              let name = AgentActions.executable(for: session.agent), AgentActions.find(name) != nil,
              AgentActions.resumeArguments(for: session) != nil, session.projectPath?.isEmpty == false else { return nil }
        if session.agent == .claude {
            if session.claudeRoute == .unavailable { return nil }
            if session.claudeRoute == .team { return .teamTerminal }
        }
        return .terminal
    }

    private static func host(of root: Int32) -> NSRunningApplication? {
        var pid = root
        for _ in 0..<32 {
            guard let parent = ProcessLoadSnapshot.parent(of: pid), parent > 1 else { return nil }
            if let app = NSRunningApplication(processIdentifier: parent), app.activationPolicy == .regular { return app }
            pid = parent
        }
        return nil
    }

    func open(_ session: CodexSession, load: ProcessLoadReport?, codexHome: String) {
        notes[session.identity] = nil
        guard !demo else { return }
        switch target(for: session, load: load) {
        case .app(let app): app.activate()
        case .codex(let link): NSWorkspace.shared.open(link)
        case .terminal, .teamTerminal: Task { await resume(session, codexHome: codexHome) }
        case nil: notes[session.identity] = "No app or CLI was found that can open this session."
        }
    }

    /// Two processes in one session write to the same transcript and can lose messages, so an open one is refused.
    private func resume(_ session: CodexSession, codexHome: String) async {
        let key = session.identity
        guard !busy.contains(key), let name = AgentActions.executable(for: session.agent), var executable = AgentActions.find(name) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        if isWaiting(session) || !AgentActions.canResumeInTerminal(session, load: nil) {
            notes[key] = "This session is active in another window. Continue it there."
            return
        }
        if session.agent == .claude {
            let listed = await CommandRunner.run(executable, ["agents", "--json"], timeout: 15)
            guard listed.status == 0, let open = AgentActions.openClaudeSessions(listed.output) else {
                notes[key] = "Could not check whether this session is open elsewhere, so it was not resumed."
                return
            }
            guard !open.contains(session.id) else { notes[key] = "This session is open in another window. Continue it there."; return }
            if UserDefaults.standard.bool(forKey: "teamClaudeEnabled") || session.claudeRoute != .standard {
                // Check again after the asynchronous open-session check. Never silently switch accounts.
                let client = TeamClaudeClient.detect()
                let ids = await Task.detached(priority: .userInitiated) { try? client?.sessionIDs() }.value
                guard let client, let ids, UserDefaults.standard.bool(forKey: "teamClaudeEnabled"),
                      session.claudeRoute != .unavailable, ids.contains(session.id) == (session.claudeRoute == .team) else {
                    notes[key] = "Could not confirm the T3 Code provider. Refresh before resuming."
                    return
                }
                if session.claudeRoute == .team { executable = client.executable }
            }
        }
        let home = codexHome == CodexJournalFormat.defaultHome().path ? nil : codexHome
        guard let script = AgentActions.resumeScript(for: session, executable: executable, codexHome: home) else { return }
        let file = ClaudeStatusLineBridge.defaultSupportDirectory().appendingPathComponent("resume-\(UUID().uuidString.prefix(8)).command")
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            if !NSWorkspace.shared.open(file) { try? FileManager.default.removeItem(at: file); notes[key] = "The terminal could not be opened." }
        } catch { notes[key] = error.localizedDescription }
    }

    // MARK: - Codex messages

    func send(to session: CodexSession, codexHome: String) {
        let key = session.identity, text = drafts[key] ?? ""
        guard codexMessages, !demo, !busy.contains(key) else { return }
        let running = session.phase == .running
        guard let arguments = AgentActions.codexQueueArguments(for: session, message: text, resume: !running) else {
            notes[key] = "This message or session cannot be sent through the Codex queue."
            return
        }
        guard let executable = AgentActions.find("codex") else { notes[key] = "The codex command was not found."; return }
        busy.insert(key)
        notes[key] = nil
        Task {
            defer { busy.remove(key) }
            let result = await CommandRunner.run(executable, arguments, environment: ["CODEX_HOME": codexHome], timeout: 30)
            let detail = String(decoding: result.error, as: UTF8.self).split(separator: "\n").first.map { String($0.prefix(200)) }
            if result.status == 0 {
                // Text typed meanwhile is a new message.
                if drafts[key] == text { drafts[key] = nil }
                notes[key] = detail.map { "Queued. Codex says: \($0)" }
                    ?? (running ? "Queued for this session." : "Queued; Codex was asked to continue.")
            } else {
                notes[key] = result.status == nil ? "Codex did not answer in time. Check the session before sending again."
                    : "Not sent. \(detail ?? "Codex reported an error.")"
            }
        }
    }

    /// Reuse the queue and per-thread exclusion without reading or erasing an unsent local draft.
    func queueRemote(_ message: String, session: CodexSession, home: String) async -> String {
        let key = session.identity
        guard codexMessages, !demo, !busy.contains(key), let executable = AgentActions.find("codex"),
              let arguments = AgentActions.codexQueueArguments(for: session, message: message, resume: session.phase != .running)
        else { return "Check Codex and message permissions on the Mac." }
        busy.insert(key)
        defer { busy.remove(key) }
        let result = await CommandRunner.run(executable, arguments, environment: ["CODEX_HOME": home], timeout: 30)
        guard result.status == 0 else { return "Delivery unconfirmed. Check Codex before retrying." }
        let warning = !result.error.isEmpty || String(decoding: result.output, as: UTF8.self).localizedCaseInsensitiveContains("failed")
        return warning ? "Queued with a warning. Check Codex on the Mac." : "Queued in Codex. Execution is not confirmed yet."
    }

    // MARK: - Demo

    func showDemoRequest() {
        guard demo else { return }
        pending = [ClaudePermissionRequest(sessionID: "demo-waiting", directory: "/demo/projects/docs-site", tool: "Bash", fields: [
            .init(name: "command", value: "npm run build && npm publish --dry-run"),
            .init(name: "description", value: "Build the site and check the package"),
        ])]
    }
}

enum CommandRunner {
    struct Result: Sendable { var status: Int32?; var output = Data(); var error = Data() }

    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        /// Keeps reading past the limit so the child never blocks on a full pipe.
        func append(_ next: Data) { lock.withLock { if data.count < 1_000_000 { data.append(next) } } }
        var value: Data { lock.withLock { data } }
    }

    /// For explicit, cancellable chat requests. Cancellation never touches existing sessions.
    final class Request: @unchecked Sendable {
        let input: Data
        private let lock = NSLock()
        private var stopped = false
        private var child: Process?
        init(_ text: String) { input = Data(text.utf8) }
        func start(_ process: Process) throws {
            try lock.withLock {
                if stopped { throw CancellationError() }
                try process.run()
                child = process
            }
        }
        func cancel() {
            lock.withLock {
                stopped = true
                if let child, child.isRunning {
                    let pid = child.processIdentifier
                    if getpgid(pid) == pid { kill(-pid, SIGTERM) } else { child.terminate() }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                        if child.isRunning { kill(getpgid(pid) == pid ? -pid : pid, SIGKILL) }
                    }
                }
            }
        }
    }

    /// `status` is nil when the command did not start or did not finish in time.
    static func run(_ executable: String, _ arguments: [String], environment: [String: String] = [:], timeout: TimeInterval, request: Request? = nil, workspace: URL? = nil) async -> Result {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process(), output = Pipe(), error = Pipe(), done = DispatchSemaphore(value: 0)
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                var inherited = ProcessInfo.processInfo.environment
                if workspace != nil {
                    inherited = inherited.filter { ["HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "SHELL", "TERM", "CLAUDE_CONFIG_DIR"].contains($0.key) }
                    inherited["SWIFTPM_MAXIMUM_CONCURRENT_OPERATIONS"] = "2"
                    inherited["GOMAXPROCS"] = "2"
                }
                var values = inherited.merging(environment) { _, new in new }
                let folder = (executable as NSString).deletingLastPathComponent
                values["PATH"] = "\(folder):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                process.environment = values
                let input = request.map { _ in Pipe() }
                var temporary: URL?
                defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
                if let input {
                    let directory = workspace ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    if workspace == nil {
                        do {
                            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                        } catch { continuation.resume(returning: Result(status: nil)); return }
                        temporary = directory
                    }
                    process.currentDirectoryURL = directory
                    process.environment?["PWD"] = directory.path
                    process.environment?["PATH"] = folder + ":" + FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                    process.standardInput = input
                    process.qualityOfService = .utility
                } else { process.standardInput = FileHandle.nullDevice }
                process.standardOutput = output
                process.standardError = error
                process.terminationHandler = { _ in done.signal() }
                let buffers = [(output, Buffer()), (error, Buffer())], readers = DispatchGroup()
                do {
                    if let request { try request.start(process) } else { try process.run() }
                } catch {
                    continuation.resume(returning: Result(status: nil, error: Data(error.localizedDescription.utf8)))
                    return
                }
                if let input, let request {
                    DispatchQueue.global(qos: .utility).async {
                        let writer = input.fileHandleForWriting
                        defer { try? writer.close() }
                        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { request.cancel(); return }
                        do { try writer.write(contentsOf: request.input) } catch { request.cancel() }
                    }
                }
                for (pipe, buffer) in buffers {
                    readers.enter()
                    pipe.fileHandleForReading.readabilityHandler = { handle in
                        let data = handle.availableData
                        if data.isEmpty { handle.readabilityHandler = nil; readers.leave() } else { buffer.append(data) }
                    }
                }
                let finished = done.wait(timeout: .now() + timeout) == .success
                if !finished && process.isRunning {
                    if let request { request.cancel() } else { process.terminate() }
                }
                // A daemon started by the command may keep the pipes open.
                _ = readers.wait(timeout: .now() + 1)
                continuation.resume(returning: Result(status: finished ? process.terminationStatus : nil,
                                                      output: buffers[0].1.value, error: buffers[1].1.value))
            }
        }
    }
}

/// The complete request; the buttons are the only way to answer it.
struct PermissionCard: View {
    let request: ClaudePermissionRequest
    @ObservedObject var control: AgentControlStore
    var title: String?
    /// Another request can slide under the pointer when one ends; a click meant for the old one must not count.
    @State private var armed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Color.attention)
                VStack(alignment: .leading, spacing: 1) {
                    if let title { Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1) }
                    Text("\(request.projectName) asks to use \(request.tool)")
                        .font(.system(size: title == nil ? 12 : 11, weight: title == nil ? .semibold : .regular)).lineLimit(2)
                }
            }
            if let directory = request.directory {
                Text(directory).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(directory)
            }
            let long = request.fields.reduce(0) { $0 + $1.value.count } > 400
            if long { ScrollView { fields }.frame(height: 170) } else { fields }
            if long { Text("Scroll to read the whole request.").font(.caption2).foregroundStyle(.secondary) }
            HStack {
                Button("Allow once") { control.answer(request, .allowOnce) }.disabled(!armed)
                Button("Deny") { control.answer(request, .deny) }.disabled(!armed)
                Spacer()
                Button("Answer in Claude Code") { control.answer(request, .answerInAgent) }.buttonStyle(.borderless)
            }.controlSize(.small)
        }
        .task(id: control.pending.map(\.id)) {
            armed = false
            try? await Task.sleep(nanoseconds: 700_000_000)
            if !Task.isCancelled { armed = true }
        }
        .font(.caption).padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.orange.opacity(0.35)))
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(request.fields.enumerated()), id: \.offset) { _, field in
                VStack(alignment: .leading, spacing: 2) {
                    Text(field.name).font(.system(size: 9)).foregroundStyle(.secondary)
                    Text(field.value).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Clicking a notification opens the dashboard; an accessory app has no window of its own to bring forward.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    @MainActor static let shared = NotificationRouter()
    static let sessionKey = "vibeSession"
    static let taskKey = "vibeTask"
    @MainActor static var openDashboard: () -> Void = {}
    @MainActor static var openTasks: () -> Void = {}
    @MainActor static var selectTask: (UUID) -> Void = { _ in }
    @MainActor static var selectSession: (String?) -> Void = { _ in }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let identity = response.notification.request.content.userInfo[Self.sessionKey] as? String
        let task = (response.notification.request.content.userInfo[Self.taskKey] as? String).flatMap(UUID.init)
        await MainActor.run {
            if let task {
                Self.selectTask(task)
                NSApp.activate(ignoringOtherApps: true)
                Self.openTasks()
                return
            }
            Self.selectSession(identity)
            NSApp.activate(ignoringOtherApps: true)
            Self.openDashboard()
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

extension TeamClaudeClient {
    func readStatus() async -> TeamClaudeReport? {
        let result = await CommandRunner.run(executable, ["--status"], timeout: 15)
        guard result.status == 0 else { return nil }
        return TeamClaudeReport(output: result.output)
    }
}
