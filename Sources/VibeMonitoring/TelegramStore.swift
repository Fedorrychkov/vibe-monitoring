import Foundation
import Security
import LocalAuthentication
import Combine
import VibeMonitoringCore

private enum TelegramKeychain {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.vibemonitoring.personal-telegram",
         kSecAttrAccount as String: "bot"]
    }
    static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        let context = LAContext()
        context.interactionNotAllowed = true
        q[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ token: String) -> Bool {
        let changes = [kSecValueData as String: Data(token.utf8)]
        let result = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if result == errSecItemNotFound {
            return SecItemAdd(query.merging(changes) { _, rhs in rhs } as CFDictionary, nil) == errSecSuccess
        }
        return result == errSecSuccess
    }
    static func remove() -> Bool {
        let result = SecItemDelete(query as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
    }
}

@MainActor
final class TelegramStore: ObservableObject {
    struct Settings: Codable, Equatable {
        var enabled = false
        var owner: Int64 = 0
        var bot = ""
        var folders = Set<String>()
        // Missing in 0.5.19. Existing pairings keep their original visibility until opted in.
        var allStatuses: Bool?
        var showsAllStatuses: Bool { allStatuses == true }
        func canShowStatus(_ path: String) -> Bool {
            TelegramDesk.Context.isProject(path) && (showsAllStatuses || folders.contains(path))
        }
        var alerts = true
        var details = false
        var replies = false
        var manage = false
        var branch = false
        var patches = false
        var voice = false
        var language = "ru-RU"
    }
    private static let key = "personalBot.v1"
    private static let cursor = "personalBot.offset"
    private weak var store: MonitorStore?
    @Published private(set) var settings = Settings()
    @Published private(set) var status = "Not connected"
    @Published private(set) var candidate: TelegramUpdate.User?
    @Published private(set) var link: URL?
    @Published private(set) var connecting = false
    @Published private(set) var lastContact: Date?
    private var code = ""
    private var expires = Date.distantPast
    private var pendingToken: String?
    private var api: TelegramAPI?
    private var runner: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var desk = TelegramDesk()
    private var offset: Int64 = 0
    private var recent = [String: Date]()
    private var delivery: Task<Void, Never>?
    private var liveTimer: Task<Void, Never>?
    private var outbox: [TelegramPage] = []
    private var network: Bool { store?.vpn.mayPollServices == true }
    private var ui: AppLanguage { .current }
    var paired: Bool { settings.owner > 0 }

    func attach(_ store: MonitorStore) {
        guard !store.isDemo else { return }
        self.store = store
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = saved
            offset = (UserDefaults.standard.object(forKey: Self.cursor) as? NSNumber)?.int64Value ?? 0
            if saved.enabled && paired { restart() } else if paired { status = "Paused" }
        }
    }

    private func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: Self.key)
    }

    func change<T>(_ key: WritableKeyPath<Settings, T>, _ value: T) {
        guard paired else { return }
        settings[keyPath: key] = value
        if !settings.details { settings.patches = false }
        persist()
        restart()
    }

    func connect(_ value: String) {
        guard !paired, store != nil else { return }
        cancel()
        pendingToken = value.trimmingCharacters(in: .whitespacesAndNewlines)
        code = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        expires = Date().addingTimeInterval(300)
        connecting = true
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled else { return }
            self?.cancel()
            self?.status = "Pairing expired. Connect again."
        }
        restart()
    }

    func approve(allStatuses: Bool) {
        guard !paired, let candidate, connecting, let token = pendingToken, Date() < expires else { return }
        guard TelegramKeychain.write(token) else { status = "Keychain unavailable"; return }
        timer?.cancel()
        settings.allStatuses = allStatuses
        settings.owner = candidate.id
        settings.enabled = true
        pendingToken = nil
        connecting = false
        link = nil
        self.candidate = nil
        code = ""
        persist()
        if let api, current(api) { enqueue(desk.home(context()), api) } else { restart(welcome: true) }
    }

    func cancel() {
        stop()
        timer?.cancel()
        candidate = nil
        recent.removeAll()
        connecting = false
        pendingToken = nil
        link = nil
        code = ""
        if !paired { settings = Settings(); offset = 0 }
        status = "Not connected"
    }

    func unlink() {
        cancel()
        settings = Settings()
        lastContact = nil
        offset = 0
        UserDefaults.standard.removeObject(forKey: Self.cursor)
        UserDefaults.standard.removeObject(forKey: Self.key)
        if !TelegramKeychain.remove() { status = "Access removed. Delete the bot token in Keychain Access." }
    }

    func accessChanged() {
        guard settings.enabled || connecting else { return }
        if !network { stop(); status = "Waiting for network access" }
        else if api == nil && status == "Waiting for network access" { restart() }
    }

    private func stop() {
        runner?.cancel()
        liveTimer?.cancel()
        liveTimer = nil
        delivery?.cancel()
        delivery = nil
        outbox = []
        api?.cancel()
        api = nil
        desk = TelegramDesk()
    }

    func resetChoices() {
        if settings.enabled { restart() }
    }

    private func restart(welcome: Bool = false) {
        stop()
        guard connecting || (paired && settings.enabled) else { status = "Paused"; return }
        guard network else { status = "Waiting for network access"; return }
        guard let token = pendingToken ?? TelegramKeychain.read() else { status = "Keychain unavailable"; return }
        guard let client = try? TelegramAPI(token: token) else { cancel(); status = "Invalid bot token"; return }
        api = client
        status = "Connecting…"
        runner = Task { [weak self] in await self?.listen(client, welcome: welcome) }
    }

    private func current(_ client: TelegramAPI) -> Bool {
        !Task.isCancelled && api === client && network && (connecting || settings.enabled)
    }

    private func listen(_ client: TelegramAPI, welcome: Bool) async {
        var conflicts = 0
        var checked = false
        var failures = 0
        while current(client) {
            do {
                if !checked {
                    let bot = try await client.check()
                    guard current(client), let name = bot.username else { break }
                    guard !paired || settings.bot == name else { throw TelegramAPI.Failure.invalidToken }
                    settings.bot = name
                    if connecting { link = URL(string: "https://t.me/\(name)?start=\(code)") }
                    checked = true
                    if welcome { enqueue(desk.home(context()), client) }
                }
                status = paired ? "Listening" : "Waiting for Start in Telegram"
                let batch = try await client.poll(offset: offset)
                guard current(client) else { break }
                lastContact = Date()
                conflicts = 0
                failures = 0
                for update in batch where update.update_id >= offset {
                    guard current(client) else { break }
                    offset = update.update_id + 1
                    if paired {
                        UserDefaults.standard.set(offset, forKey: Self.cursor)
                        guard let input = update.input(owner: settings.owner) else { continue }
                        await handle(input, client)
                    } else if candidate == nil, let user = update.pairing(code: code, expires: expires) {
                        candidate = user
                        link = nil
                    }
                }
            } catch {
                guard current(client) else { break }
                var wait = 2 << min(5, failures)
                switch error as? TelegramAPI.Failure {
                case .conflict where conflicts == 0:
                    conflicts += 1
                case .conflict, .invalidToken:
                    let problem = error as? TelegramAPI.Failure == .conflict ? "Bot already in use. Use a dedicated bot." : "Invalid bot token"
                    if paired { change(\.enabled, false) } else { cancel() }
                    status = problem
                    return
                case .retry(let seconds): wait = seconds
                default: break
                }
                status = "Telegram unavailable. Retrying…"
                failures += 1
                try? await Task.sleep(for: .seconds(wait))
            }
        }
        if api === client {
            stop()
            status = "Waiting for network access"
            accessChanged()
        }
    }

    private func context() -> TelegramDesk.Context {
        var c = TelegramDesk.Context()
        guard let store, paired, settings.enabled else { return c }
        c.setProjects(settings.folders, allStatuses: settings.showsAllStatuses,
                      sessions: store.snapshot.sessions.filter { store.enabledAgents.contains($0.agent) },
                      tasks: store.control.tasks.tasks)
        c.replies = settings.replies && store.control.codexMessages
        c.manage = settings.manage
        c.agents = LocalAssistant.allCases.filter { store.control.tasks.isAllowed($0) }
        c.branch = settings.branch
        c.patches = settings.patches
        c.details = settings.details
        c.voice = settings.voice
        return c
    }

    private func handle(_ input: TelegramUpdate.Input, _ client: TelegramAPI) async {
        let output: TelegramDesk.Output
        switch input {
        case .button(let key, let query):
            await client.answer(query)
            guard current(client) else { return }
            output = desk.tap(key, context())
        case .text(let text, let reply):
            output = desk.input(text, reply: reply, context: context())
        case .voice(let voice, let reply):
            guard settings.voice, voice.supported else {
                enqueue(desk.notice(ui.string("Enable voice on the Mac and send up to 55 seconds.")), client)
                return
            }
            let indicator = Task { [weak self] in
                while let self, current(client) {
                    await client.typing(in: settings.owner)
                    try? await Task.sleep(for: .seconds(5))
                }
            }
            defer { indicator.cancel() }
            do {
                let audio = try await client.download(voice)
                guard current(client) else { return }
                let text = try await TelegramVoice.transcribe(audio, locale: settings.language)
                guard current(client) else { return }
                output = desk.input(text, reply: reply, dictated: true, context: context())
            } catch {
                guard current(client) else { return }
                output = .show(desk.notice(ui.string("Could not transcribe locally. Check speech settings on the Mac or send text.")))
            }
        }
        if let page = await perform(output, client) { enqueue(page, client) }
    }

    private func perform(_ output: TelegramDesk.Output, _ client: TelegramAPI) async -> TelegramPage? {
        guard current(client), let store else { return nil }
        let board = store.control.tasks
        let changed = desk.notice(ui.string("Task unavailable or changed. Check Tasks on the Mac."))
        switch output {
        case .show(let page): return page
        case .prepare(let folder, let agent, let goal):
            guard let project = await TaskProject.read(folder), current(client), board.isAllowed(agent) else { return changed }
            let check = board.command(for: folder) ?? project.checks.first ?? ""
            let plan = TelegramDesk.Plan(folder: folder, agent: agent, goal: goal, command: check, branch: project.branch, commit: project.commit)
            if case .show(let page) = desk.prepared(plan, context: context()) { return page }
        case .start(let plan):
            guard let project = await TaskProject.read(plan.folder), current(client),
                  project.commit == plan.commit, project.branch == plan.branch,
                  (board.command(for: plan.folder) ?? project.checks.first ?? "") == plan.command,
                  let task = board.enqueue(plan) else { return changed }
            return desk.started(task, context: context(), fromTelegramDraft: true)
        case .queue(let session, let text):
            let result = await store.control.queueRemote(text, session: session, home: board.codexHome())
            guard current(client) else { return nil }
            return desk.queueReceipt(ui.string(result), session: session, context: context())
        case .result(let session):
            let text = await store.telegramResult(session)
            guard current(client), settings.details else { return nil }
            return desk.result(text ?? ui.string("No recent assistant text found."), session: session, canReply: context().replies)
        case .patch(let task):
            guard !board.busy.contains(task.id) else { return changed }
            await board.load(task.id)
            guard current(client), settings.details, settings.patches, board[task.id] == task,
                  let changes = board.patches[task.id], changes.fingerprint == task.fingerprint else { return changed }
            return desk.patch(task, changes: changes)
        case .resume(let id, let feedback):
            guard !board.busy.contains(id) else { return changed }
            board.resume(id, feedback: feedback)
            if let t = board[id], t.isActive { return desk.started(t, context: context()) }
        case .stop(let id):
            board.stop(id)
            return desk.notice(ui.string("Stop requested. Refresh Tasks to check the result."))
        case .save(let id):
            guard let original = board[id], !board.busy.contains(id) else { return changed }
            await board.load(id)
            guard current(client), board[id] == original, !board.busy.contains(id),
                  board.patches[id]?.fingerprint == original.fingerprint else { return changed }
            board.saveBranch(id)
            while board.busy.contains(id), current(client) { try? await Task.sleep(for: .milliseconds(150)) }
            guard current(client), let branch = board[id]?.savedBranch else { return changed }
            return desk.notice(ui.string("Branch saved") + " · " + branch)
        }
        return changed
    }

    // Serialize outgoing cards separately so a busy chat never blocks the journal scanner.
    private func enqueue(_ page: TelegramPage, _ client: TelegramAPI) {
        guard current(client), paired else { return }
        if outbox.count >= 32 { outbox.removeFirst() }
        outbox.append(page)
        deliver(client)
    }

    // Only wake while a live card exists. Re-read the latest snapshot when the
    // outbox is idle, so several rapid phase changes collapse into one edit.
    private func scheduleEdit(_ client: TelegramAPI, delay: Int = 6) {
        guard desk.hasLiveCards, liveTimer == nil, current(client) else { return }
        liveTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, current(client) else { return }
            liveTimer = nil
            deliver(client)
        }
    }

    private func deliver(_ client: TelegramAPI) {
        guard delivery == nil, current(client), paired else { return }
        delivery = Task { [weak self] in
            guard let self else { return }
            var delay = 6
            defer {
                if api === client {
                    delivery = nil
                    scheduleEdit(client, delay: delay)
                }
            }
            // Drain one round of changed cards, retaining the per-message throttle.
            // A timer that fires during a send must not lose its turn.
            var editedIDs = Set<Int64>()
            var deferEdits = false
            while current(client) {
                let edit: TelegramEdit?
                let next: TelegramPage
                if !outbox.isEmpty {
                    edit = nil
                    next = outbox.removeFirst()
                } else if liveTimer == nil, !deferEdits, desk.hasLiveCards, editedIDs.count < 5,
                          let pending = desk.nextEdit(context(), excluding: editedIDs) {
                    edit = pending
                    next = pending.page
                    editedIDs.insert(pending.id)
                } else { break }
                do {
                    if let edit {
                        try await client.edit(edit, for: settings.owner)
                        guard current(client) else { return }
                        desk.edited(edit)
                    } else {
                        let id = try await client.send(next, to: settings.owner)
                        guard current(client) else { return }
                        desk.sent(next, id: id)
                    }
                } catch TelegramAPI.Failure.retry(let seconds) {
                    guard current(client) else { return }
                    if let edit { editedIDs.remove(edit.id) } else { outbox.insert(next, at: 0) }
                    try? await Task.sleep(for: .seconds(seconds))
                    continue
                } catch {
                    guard current(client) else { return }
                    if let edit {
                        if error as? TelegramAPI.Failure == .rejectedEdit { desk.discard(edit) }
                        else { delay = 20; deferEdits = true }
                    } else {
                        status = "Could not deliver a Telegram message. Check the bot."
                    }
                }
                try? await Task.sleep(for: .milliseconds(1050))
            }
        }
    }

    func notify(_ session: CodexSession) {
        guard settings.enabled, settings.alerts, let api, current(api),
              store?.enabledAgents.contains(session.agent) == true,
              let path = session.projectPath, settings.canShowStatus(path) else { return }
        recent = recent.filter { Date().timeIntervalSince($0.value) < 10 }
        let key = session.identity + session.phase.rawValue
        guard recent[key] == nil else { return }
        recent[key] = Date()
        let reply = settings.folders.contains(path) && settings.replies && store?.control.codexMessages == true
        enqueue(desk.alert(session: session, canReply: reply), api)
    }

    func notify(_ task: AgentTask) {
        guard settings.enabled, settings.alerts, let api, current(api), settings.canShowStatus(task.folder) else { return }
        let selected = settings.folders.contains(task.folder)
        enqueue(desk.alert(task: task, canReply: settings.manage && selected, canRead: settings.details && selected), api)
    }

    func test() {
        guard let api, current(api), paired else { return }
        enqueue(desk.home(context()), api)
    }
}
