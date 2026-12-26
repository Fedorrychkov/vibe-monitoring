import AppKit
import SwiftUI
import VibeMonitoringCore

/// One screen for the whole path: say what should change, watch, take the result.
struct TasksView: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var board: TaskBoard

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Button { board.selected = nil } label: {
                    Label("New task", systemImage: "plus").frame(maxWidth: .infinity)
                }.buttonStyle(CenterButton(primary: board.selected != nil)).keyboardShortcut("n")
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        section("Your turn", board.tasks.filter { $0.state == .ready || $0.state == .failed })
                        section("In progress", board.active)
                        section("Finished", board.tasks.filter(\.isOver))
                    }
                }
                if board.tasks.isEmpty {
                    Text("Your tasks will be listed here. You can close this window, they keep running.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }.padding(12).frame(width: 236).background(.secondary.opacity(0.05))
            Divider()
            if let id = board.selected, let task = board[id] { TaskDetail(store: store, board: board, task: task).id(id) }
            else { ScrollView { TaskForm(store: store, board: board).padding(24).frame(maxWidth: 820).frame(maxWidth: .infinity) } }
        }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ tasks: [AgentTask]) -> some View {
        if !tasks.isEmpty {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 8)
            ForEach(tasks) { task in
                Button { board.selected = task.id } label: { TaskRow(task: task).padding(8)
                    .background(Color.indigo.opacity(board.selected == task.id ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(board.selected == task.id ? .isSelected : [])
            }
        }
    }
}

extension AgentTask {
    var status: (text: String, icon: String, color: Color) {
        switch state {
        case .queued: return ("Waiting for a free slot", "clock", .secondary)
        case .running:
            switch steps.last?.phase {
            case "testing": return ("Checking", "bolt.fill", .indigo)
            case "reviewing": return ("Second look", "bolt.fill", .indigo)
            default: return ("Writing code", "bolt.fill", .indigo)
            }
        case .ready:
            if issue != nil { return ("Stopped, partly done", "exclamationmark.circle.fill", .attention) }
            if test?.outcome == .failed || test?.outcome == .timedOut { return ("Check did not pass", "exclamationmark.circle.fill", .attention) }
            if verdict == .changes { return ("Review found a problem", "exclamationmark.circle.fill", .attention) }
            return isClean ? ("Ready, checked", "checkmark.circle.fill", .good) : ("Ready, not fully checked", "circle.inset.filled", .indigo)
        case .failed: return ("No result", "xmark.circle.fill", .attention)
        case .applied: return ("In your folder", "checkmark", .secondary)
        case .branched: return ("Saved as a branch", "arrow.triangle.branch", .secondary)
        }
    }
}

struct TaskRow: View {
    let task: AgentTask
    var body: some View {
        let status = task.status
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: status.icon).font(.system(size: 11)).foregroundStyle(status.color).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: task.title).font(.system(size: 12, weight: task.needsUser ? .semibold : .regular)).lineLimit(2).multilineTextAlignment(.leading)
                (Text(verbatim: task.project + " · ") + Text(LocalizedStringKey(status.text))).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - New task

private struct TaskForm: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var board: TaskBoard
    @ObservedObject private var vpn: VPNStore
    @Environment(\.locale) private var locale
    @State private var project: TaskProject?
    @State private var reading = false
    @State private var agents: [LocalAssistant] = LocalAssistant.allCases
    @State private var asking = false
    @State private var editingCheck = false
    @FocusState private var focused: Bool

    init(store: MonitorStore, board: TaskBoard) {
        self.store = store
        self.board = board
        vpn = store.vpn
    }

    @State private var folders: [String] = []
    private var command: String { (board.draft.command ?? project?.checks.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { board.draft.goal.utf8.count > 8000 }
    private var canStart: Bool {
        project != nil && !store.isDemo && !tooLong && vpn.mayPollServices && agents.contains(board.agent)
            && !board.draft.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("What should change?").font(.system(size: 22, weight: .bold))
                Text("The agent works in a copy of the project, runs your checks and fixes what fails. You look at the result and decide whether to take it.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    folderMenu
                    if let project { Label(project.branch, systemImage: "arrow.triangle.branch").foregroundStyle(.secondary).lineLimit(1) }
                    if reading { ProgressView().controlSize(.small) }
                    Spacer()
                }
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $board.draft.goal).font(.system(size: 14)).scrollContentBackground(.hidden).focused($focused)
                        .frame(minHeight: 110, maxHeight: 260).fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Text("What should change?"))
                    if board.draft.goal.isEmpty {
                        Text("Describe it as you would to a colleague. What is wrong or missing, and how will you know it is done?")
                            .font(.system(size: 14)).foregroundStyle(.secondary).padding(.leading, 5).allowsHitTesting(false)
                    }
                }.padding(10).background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                HStack(spacing: 14) {
                    Picker("Agent", selection: $board.agent) {
                        ForEach(agents, id: \.self) { Text($0.rawValue).tag($0) }
                    }.fixedSize()
                    if project != nil { check }
                    Spacer()
                    Button { if board.isAllowed(board.agent) { board.start(command: command) } else { asking = true } } label: {
                        Label("Start", systemImage: "play.fill")
                    }.buttonStyle(CenterButton(primary: true)).disabled(!canStart).keyboardShortcut(.return, modifiers: .command).help("⌘ Return")
                }
                notes
            }.padding(16).cardBackground()
            if board.draft.goal.isEmpty { examples }
        }
        .task(id: board.draft.folder) { await read() }
        .task {
            let found = await Task.detached { LocalAssistant.allCases.filter { $0.executable() != nil } }.value
            guard !store.isDemo else { return }
            agents = found
            if !found.contains(board.agent), let first = found.first { board.agent = first }
        }
        .onAppear {
            folders = store.taskFolders
            if board.draft.folder.isEmpty { board.draft.folder = folders.first ?? "" }
            focused = true
        }
        .confirmationDialog(Text("Let \(board.agent.rawValue) work on copies of your projects?"), isPresented: $asking, titleVisibility: .visible) {
            Button("Allow and start") { board.allow(board.agent); board.start(command: command) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It reads the code of the project you chose and sends what it needs to its provider, using your plan. Checks run the project's code on this Mac without network access. This is asked once per agent; Settings → Agents takes it back.")
        }
    }

    private var folderMenu: some View {
        Menu {
            ForEach(folders, id: \.self) { path in
                Button { choose(path) } label: { Text(verbatim: (path as NSString).lastPathComponent + "  —  " + ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath) }
            }
            if !store.isDemo {
                Divider()
                Button("Choose folder…") {
                    store.workspace.pickFolders(prompt: "Choose", message: "Choose a project folder with Git.") { paths in
                        store.workspace.pin(paths)
                        if let path = paths.first { choose(path); folders = store.taskFolders }
                    }
                }
            }
        } label: {
            Label { board.draft.folder.isEmpty ? Text("Choose a project") : Text(verbatim: (board.draft.folder as NSString).lastPathComponent) } icon: { Image(systemName: "folder") }
                .font(.system(size: 13, weight: .semibold))
        }.fixedSize().help(board.draft.folder)
    }

    private func choose(_ path: String) { board.draft.folder = path; board.draft.command = nil }

    private var check: some View {
        Button { editingCheck = true } label: {
            Label { command.isEmpty ? Text("No check") : Text(verbatim: TaskCommand.short(command)) } icon: { Image(systemName: "checkmark.diamond") }
                .lineLimit(1).frame(maxWidth: 220, alignment: .leading)
        }.buttonStyle(.borderless).help("The command that shows whether the change works")
            .popover(isPresented: $editingCheck, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("How to check the result").font(.headline)
                    TextField("Command, for example npm test", text: Binding(get: { board.draft.command ?? command }, set: { board.draft.command = $0 }))
                        .textFieldStyle(.roundedBorder).font(.body.monospaced())
                    Button {
                        board.useAutomaticCheck()
                        editingCheck = false
                    } label: {
                        Label("Detect from last commit", systemImage: board.draft.command == nil ? "checkmark.circle.fill" : "arrow.clockwise")
                    }.buttonStyle(.link)
                    ForEach(project?.checks ?? [], id: \.self) { item in
                        Button(TaskCommand.short(item)) { board.draft.command = item; editingCheck = false }.buttonStyle(.link)
                    }
                    Text("Suggestions come from the last commit. A custom command is saved for this project. Clear the field to skip checks. Checks run offline using installed packages.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(16).frame(width: 360)
            }
    }

    @ViewBuilder private var notes: some View {
        VStack(alignment: .leading, spacing: 5) {
            if store.isDemo { Text("Sample data. Tasks do not start in the demo.") }
            else if agents.isEmpty { Text("Install Codex or Claude Code to give tasks from here.").foregroundStyle(Color.attention) }
            if folders.isEmpty && board.draft.folder.isEmpty { Text("Choose a folder with a Git project to begin.") }
            else if !board.draft.folder.isEmpty, project == nil, !reading {
                Text("This folder is not a Git project with a commit on a branch, so a copy cannot be made.").foregroundStyle(Color.attention)
            }
            if let project, project.uncommitted > 0 {
                Text("Git reports \(project.uncommitted) pending entries. The agent starts from the last commit and cannot see these edits.")
            }
            if project != nil, command.isEmpty {
                if board.draft.command == nil { Text("No test command was found. Without one the result is only reviewed, not run.") }
                else { Text("Checks are turned off for this project. The agent will only review the changes.") }
            }
            if tooLong { Text("Shorten the task to 8 KB.").foregroundStyle(Color.attention) }
            if !store.isDemo, !vpn.mayPollServices { Text("Network settings have paused agent requests.").foregroundStyle(Color.attention) }
        }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var examples: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Examples").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach([("ladybug", "Find why the list becomes empty after a filter with no matches. Fix it and add a test for that case."),
                     ("checkmark.diamond", "Add tests for the main module: empty input, a repeated call and one normal case. Do not change its behaviour."),
                     ("text.book.closed", "Read the project and update the README so a new person can run it. Remove steps that no longer work.")], id: \.0) { icon, text in
                Button { board.draft.goal = locale.interfaceLanguage.string(text); focused = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: icon).foregroundStyle(Color.indigo).frame(width: 18)
                        Text(LocalizedStringKey(text)).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }.padding(10).background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    private func read() async {
        let folder = board.draft.folder
        if store.isDemo { project = TaskProject(branch: "main", uncommitted: 3, checks: ["npm test"]); return }
        project = nil
        guard !folder.isEmpty else { return }
        reading = true
        let found = await TaskProject.read(folder)
        guard !Task.isCancelled else { return }
        reading = false
        project = found
        if board.draft.command == nil { board.draft.command = board.command(for: folder) }
    }
}

enum TaskCommand {
    /// The Swift command carries flags for the sandbox that say nothing to a reader.
    static func short(_ command: String) -> String { command == TaskTests.swift ? "swift test" : command }
}

// MARK: - One task

private struct TaskDetail: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var board: TaskBoard
    let task: AgentTask
    @Environment(\.locale) private var locale
    @State private var feedback = ""
    @State private var removing = false
    @State private var applying = false
    @State private var expandedGoal = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView { content.padding(24).frame(maxWidth: 820).frame(maxWidth: .infinity) }
            // The decision stays in view however long the change is.
            if !task.isActive && !task.isOver {
                Divider()
                decide.padding(.horizontal, 24).padding(.vertical, 14).frame(maxWidth: 820).frame(maxWidth: .infinity).background(.background)
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if task.isActive { progress }
            else {
                if let issue = task.issue { note(issue, task.state == .failed ? "xmark.circle" : "exclamationmark.triangle") }
                if let problem = board.problem[task.id] { note(problem, "exclamationmark.triangle") }
                if task.isOver { taken }
                if !task.summary.isEmpty { block("What the agent did") { rich(task.summary) } }
                if task.fingerprint != nil { results }
                if let patch = board.patches[task.id], !task.isOver { TaskPatch(snapshot: patch).padding(14).cardBackground() }
            }
        }
        .task(id: task.state) { await board.load(task.id); if !store.isDemo { board.markSeen(task.id) } }
        .confirmationDialog("Remove this task?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { board.remove(task.id) }
        } message: {
            Text(LocalizedStringKey(task.isOver ? "Only this record goes away. The changes stay in your project." : "The agent's copy and its changes are deleted. Your project stays as it is."))
        }
        .confirmationDialog("Take changes that did not pass?", isPresented: $applying, titleVisibility: .visible) {
            Button("Put into my folder") { board.apply(task.id) }
        } message: { Text("The check failed or the review found a problem. The files change in your folder; nothing is committed.") }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: task.goal).font(.system(size: 18, weight: .semibold))
                    .lineLimit(expandedGoal ? nil : 3).textSelection(.enabled)
                if task.goal.count > 90 || task.goal.contains("\n") {
                    Button { expandedGoal.toggle() } label: {
                        if expandedGoal { Text("Collapse task") } else { Text("Read full task") }
                    }.buttonStyle(.link).font(.callout)
                }
                Text(verbatim: [task.project, task.sourceBranch, task.agent.rawValue].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Show project in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: task.folder) }
                if !task.isOver, task.sourceBranch != nil { Button("Show the agent's copy") { NSWorkspace.shared.open(board.copyFolder(task.id)) } }
                Button("Use this text for a new task") { board.propose(folder: task.folder, goal: task.goal) }
                Divider()
                Button("Remove…", role: .destructive) { removing = true }.disabled(task.isActive)
            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Task actions")
        }
    }

    // MARK: Running

    private var progress: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                stage("Code", "coding", 0); line; stage("Check", "testing", 1); line; stage("Second look", "reviewing", 2)
            }
            Divider()
            if task.state == .queued {
                Text("Starts when one of the two running tasks finishes.").foregroundStyle(.secondary)
            }
            ForEach(Array(task.steps.suffix(6).enumerated()), id: \.offset) { offset, step in
                let current = offset == min(task.steps.count, 6) - 1
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: current ? "bolt.fill" : step.isProblem ? "xmark" : "checkmark").font(.system(size: 10)).frame(width: 14)
                        .foregroundStyle(current ? Color.indigo : step.isProblem ? Color.attention : .secondary)
                    Text(verbatim: step.description(in: locale.interfaceLanguage).replacingOccurrences(of: TaskTests.swift, with: "swift test"))
                        .foregroundStyle(current ? .primary : .secondary)
                    Spacer()
                    if current {
                        TimelineView(.periodic(from: step.date, by: 1)) { Text(verbatim: Self.elapsed($0.date.timeIntervalSince(step.date))).monospacedDigit().foregroundStyle(.secondary) }
                    }
                }
            }
            HStack {
                Text("You can close this window. The result will show up in the panel.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Stop") { board.stop(task.id) }.buttonStyle(CenterButton()).disabled(board.isStopping(task.id) || store.isDemo)
            }
        }.padding(16).cardBackground()
    }

    private var line: some View { Rectangle().fill(.secondary.opacity(0.25)).frame(height: 1).frame(maxWidth: 60) }

    private func stage(_ title: LocalizedStringKey, _ phase: String, _ index: Int) -> some View {
        let now = ["coding", "testing", "reviewing"].firstIndex(of: task.steps.last?.phase ?? "") ?? -1
        return HStack(spacing: 5) {
            Image(systemName: index < now ? "checkmark.circle.fill" : index == now ? "circle.inset.filled" : "circle")
                .foregroundStyle(index < now ? Color.good : index == now ? Color.indigo : .secondary)
            Text(title).fontWeight(index == now ? .semibold : .regular).foregroundStyle(index > now ? .secondary : .primary)
        }.fixedSize()
    }

    static func elapsed(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds))
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    // MARK: Result

    private func note(_ text: String, _ icon: String) -> some View {
        Label { Text(verbatim: locale.interfaceLanguage.string(text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon) }
            .foregroundStyle(Color.attention).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func block(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(title).font(.headline); content() }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).cardBackground()
    }

    /// Agents answer in Markdown. Links stay inert text: the reply is not a place to click from.
    private func rich(_ text: String) -> some View {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var value = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        value.link = nil
        return Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 10) {
            let test = checkResult
            line(test.icon, test.color, test.text, detail: task.test.map { TaskCommand.short($0.command) }, log: task.test?.log)
            Divider()
            let review = reviewResult
            line(review.icon, review.color, review.text, detail: nil, log: task.review, code: false)
        }.padding(14).cardBackground()
    }

    private var checkResult: (icon: String, color: Color, text: LocalizedStringKey) {
        switch task.test?.outcome {
        case nil: return ("minus.circle", .secondary, "Not run: there was no check command")
        case .passed: return ("checkmark.circle.fill", .good, "The project's check passed")
        case .failed: return ("xmark.circle.fill", .attention, "The project's check fails after this change")
        case .timedOut: return ("clock.badge.exclamationmark", .attention, "The check did not finish in 10 minutes")
        case .blocked: return ("minus.circle", .secondary, "The check cannot run here: a tool is missing, or it needs network or other folders")
        case .failedBefore: return ("minus.circle", .secondary, "The check already failed before this change, so it proves nothing")
        }
    }

    private var reviewResult: (icon: String, color: Color, text: LocalizedStringKey) {
        switch task.verdict {
        case nil: return ("minus.circle", .secondary, "No second look yet")
        case .clear: return ("checkmark.circle.fill", .good, "A second session found no blocking problem")
        case .changes: return ("exclamationmark.circle.fill", .attention, "A second session found a problem")
        case .unclear: return ("questionmark.circle", .attention, "The second look gave no clear answer. Read it")
        }
    }

    private func line(_ icon: String, _ color: Color, _ text: LocalizedStringKey, detail: String?, log: String?, code: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon).foregroundStyle(color).frame(width: 16)
                Text(text).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(verbatim: detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled) }
                Spacer(minLength: 0)
            }
            if let log, !log.isEmpty {
                DisclosureGroup(code ? "Show output" : "Read the review") { if code { TaskText(text: log) } else { rich(log).padding(.top, 4) } }
                    .font(.callout).padding(.leading, 24)
            }
        }
    }

    private var taken: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let branch = task.savedBranch {
                Label("Saved as a branch with one commit", systemImage: "arrow.triangle.branch").font(.headline).foregroundStyle(Color.good)
                Text("Inspect the commit from your project folder without switching branches.").foregroundStyle(.secondary)
                HStack {
                    let command = "git show " + branch + " --"
                    Text(verbatim: command).font(.callout.monospaced()).textSelection(.enabled)
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(command, forType: .string) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless).accessibilityLabel("Copy command")
                }
            } else {
                Label("The changes are in your folder", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(Color.good)
                Text("They are ordinary uncommitted edits. Look at them in your editor and commit when you are happy.").foregroundStyle(.secondary)
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).cardBackground()
    }

    private var bad: Bool { task.verdict == .changes || task.test?.outcome == .failed || task.test?.outcome == .timedOut }

    private var decide: some View {
        let working = board.busy.contains(task.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom) {
                TextField("Not quite right? Say what to change", text: $feedback, axis: .vertical).lineLimit(1...6)
                    .textFieldStyle(.plain).padding(9).background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                let empty = feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button(LocalizedStringKey(empty && task.issue != nil ? "Try again" : "Send back")) { board.resume(task.id, feedback: feedback); feedback = "" }
                    .buttonStyle(CenterButton(primary: !empty || task.state == .failed)).disabled(empty && task.issue == nil || feedback.utf8.count > 8000 || working || store.isDemo)
            }
            if task.state == .ready {
                HStack {
                    Button("Put into my folder") { if bad { applying = true } else { board.apply(task.id) } }
                        .buttonStyle(CenterButton(primary: feedback.isEmpty && !bad)).help("Ordinary uncommitted edits in the project folder")
                    Button("Save as a branch") { board.saveBranch(task.id) }
                        .buttonStyle(CenterButton()).help("One commit on a new branch. Your folder does not change.")
                    if working { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Remove…") { removing = true }.buttonStyle(.borderless).foregroundStyle(.secondary)
                }.disabled(working || board.patches[task.id] == nil || store.isDemo)
                Text("Nothing is pushed. Your other uncommitted files stay as they are.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Elsewhere in the app

/// Tasks in the panel and the dashboard: what runs, what waits, and the way in.
struct TaskStrip: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var board: TaskBoard
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let shown = Array((board.waiting + board.active).prefix(3))
        ForEach(shown) { task in
            Button { open(task.id) } label: { TaskRow(task: task).padding(8).background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle()) }
                .buttonStyle(.plain)
        }
        let more = board.waiting.count + board.active.count - shown.count
        if more > 0 { Button("\(more) more tasks") { open(nil) } }
    }

    private func open(_ id: UUID?) {
        if let id { board.selected = id }
        store.workspace.developmentPage = .tasks
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "development")
    }
}

struct NewTaskButton: View {
    @ObservedObject var store: MonitorStore
    var folder: String?
    var goal = ""
    var title: LocalizedStringKey = "New task"
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            store.control.tasks.propose(folder: folder, goal: goal)
            store.workspace.developmentPage = .tasks
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "development")
        } label: { Label(title, systemImage: "wand.and.stars") }
            .help("Describe a change and let an agent make it in a copy of the project")
    }
}

extension MonitorStore {
    /// Projects a task can start in: Git roots known from agent history, pinned folders and products.
    var taskFolders: [String] {
        var seen = Set<String>()
        let known = projects(sections).compactMap(\.path) + workspace.home.folders + workspace.library.products.flatMap(\.folders)
        return known.filter { $0.hasPrefix("/") && seen.insert($0).inserted && (isDemo || FileManager.default.fileExists(atPath: $0 + "/.git")) }
    }
}
