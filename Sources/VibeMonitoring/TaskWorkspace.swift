import SwiftUI
import VibeMonitoringCore

struct TaskWorkspace: View {
    @Environment(\.locale) private var locale
    @ObservedObject var store: MonitorStore
    @ObservedObject var library: ProductLibrary
    @ObservedObject var session: TaskSession
    @ObservedObject var control: AgentControlStore
    @ObservedObject var vpn: VPNStore
    let product: ProductBook
    @State private var folder = ""
    @State private var goal = ""
    @State private var search = ""
    @State private var discard = false
    @State private var park = false

    private var path: String { product.folders.contains(folder) ? folder : product.folders.first ?? "" }
    private var linked: Bool { session.task.map { product.folders.contains($0.work.source) } ?? true }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let other = session.owner, other != product.id {
                HStack {
                    Label("Another task is open", systemImage: "square.stack.3d.up").font(.headline)
                    Spacer()
                    if let book = library.products.first(where: { $0.id == other }) {
                        Button("Open " + book.name) { library.selected = other; library.page = "Harness" }
                            .buttonStyle(CenterButton(primary: true))
                    }
                    Button("Park task…") { park = true }.disabled(session.busy)
                }.padding(16).cardBackground()
            } else {
                if let activity = session.activity {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(LocalizedStringKey(activity)).fontWeight(.medium)
                        Spacer()
                        if session.cancellable { Button("Stop", action: session.stop).buttonStyle(CenterButton()) }
                    }.padding(12).cardBackground()
                }
                if let issue = session.issue {
                    Label(LocalizedStringKey(issue), systemImage: "exclamationmark.triangle").foregroundStyle(Color.attention)
                    if let response = session.failedReply {
                        DisclosureGroup("See the rejected response") { TaskText(text: response) }
                    }
                }
                Group {
                    if let run = session.task {
                        header(run)
                        if session.runningPlan {
                            timeline
                        } else if !linked {
                            Label("Link this folder again to continue. You can also discard the task.", systemImage: "link.badge.plus")
                            Text(run.work.source).textSelection(.enabled)
                        } else {
                            if !session.progress.isEmpty {
                                DisclosureGroup(session.progress.last ?? "Run details") { timeline }
                                    .padding(12).cardBackground()
                            }
                            switch session.step {
                            case .edit:
                                mode
                                if session.automatic { autonomous(run) } else { implementation(run) }
                            case .test: tests(run)
                            case .review: review(run)
                            case .accept: acceptance(run)
                            }
                        }
                    } else if session.exists(product.id) {
                        resume
                    } else {
                        if let receipt = session.receipt, receipt.product == product.id {
                            Label(receipt.message, systemImage: "checkmark.circle.fill").foregroundStyle(Color.good)
                        }
                        setup
                    }
                }.disabled(session.busy || store.isDemo)
            }
        }
        .onChange(of: session.task?.work.directory) { _ in
            search = ""
            browsing = true
            if session.task != nil { goal = "" }
        }
        .confirmationDialog("Delete this private checkout, draft and results? The original folder stays as it is.",
                            isPresented: $discard, titleVisibility: .visible) {
            Button("Discard task", role: .destructive) { session.discard(product: product.id) }
        }
        .confirmationDialog("Keep the patch on disk? File selection, test results and reviews will be cleared.",
                            isPresented: $park, titleVisibility: .visible) {
            Button("Park task", action: session.park)
        }
        .sheet(item: $session.preview) { approval in
            if let run = session.task {
                TaskApproval(approval: approval, run: run, allowed: control.localChat && vpn.mayPollServices,
                             cancel: { session.preview = nil }, confirm: { session.confirm(approval, store: store) },
                             enableChat: !control.localChat && !store.isDemo ? { control.localChat = true } : nil)
            }
        }
    }

    private func title(_ text: LocalizedStringKey, _ detail: LocalizedStringKey, _ icon: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Color.indigo).font(.system(size: 17, weight: .medium))
                .frame(width: 38, height: 38).background(Color.indigo.opacity(0.1), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 4) {
                Text(text).font(.title3.bold())
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            title("What should change?", session.automatic
                  ? "Describe the result. The agent explores a private worktree, edits the code and fixes failing checks. You decide what to keep."
                  : "Choose the files for each request and run each check yourself. Local edits stay in your folder.", "point.3.connected.trianglepath.dotted")
            mode
            if path.isEmpty {
                Button("Link a Git folder…") { library.chooseFolders(in: store.workspace, for: product) }
                    .buttonStyle(CenterButton(primary: true))
            } else {
                Picker("Repository", selection: Binding(get: { path }, set: { folder = $0 })) {
                    ForEach(product.folders, id: \.self) { path in
                        Text((path as NSString).abbreviatingWithTildeInPath).truncationMode(.middle).tag(path)
                    }
                }
                TextField("Describe the change and how you’ll know it works", text: $goal, axis: .vertical)
                    .lineLimit(3...7).textFieldStyle(.roundedBorder)
                if goal.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("START WITH AN EXAMPLE").font(.caption.bold()).foregroundStyle(.secondary)
                        example("Fix a bug", "Keep all projects in the sidebar when a filter matches zero tasks. Add a regression test with two projects.", "ladybug")
                        example("Add coverage", "Add tests for empty input, repeated calls and one valid result. Keep the public API unchanged.", "checkmark.diamond")
                        if let step = product.pipeline?.steps.first {
                            example("From Pipeline", step.instruction, "list.number")
                        }
                    }
                }
                if session.automatic { provider }
                HStack {
                    Text(LocalizedStringKey(goal.utf8.count > 8000 ? "Shorten the task to 8 KB." : "Creates a private checkout from the latest commit."))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { session.open(product: product, source: path, goal: goal, previewRun: session.automatic) } label: {
                        Label(LocalizedStringKey(session.automatic ? "Preview run…" : "Create worktree"), systemImage: "arrow.right")
                    }.buttonStyle(CenterButton(primary: true))
                        .disabled(goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || goal.utf8.count > 8000)
                }
            }
        }.padding(18).cardBackground()
    }

    private var mode: some View {
        Picker("Task mode", selection: $session.automatic) {
            Text("Autonomous").tag(true)
            Text("Selected files").tag(false)
        }.labelsHidden().pickerStyle(.segmented)
    }

    private var provider: some View {
        HStack {
            Picker("Agent", selection: $session.agent) {
                ForEach(LocalAssistant.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.frame(maxWidth: 216)
            Spacer()
            Toggle("Enable chat until quit", isOn: $control.localChat).toggleStyle(.switch).controlSize(.small)
        }
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(session.progress.indices, id: \.self) { i in
                let current = session.runningPlan && i == session.progress.count - 1
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: current ? "bolt.circle.fill" : "circle.fill")
                        .font(.system(size: current ? 14 : 6)).frame(width: 14)
                        .foregroundStyle(current ? Color.indigo : Color.secondary)
                    Text(session.progress[i]).font(.callout).textSelection(.enabled)
                }
            }
            if !session.summary.isEmpty {
                Divider()
                Text("Latest agent summary").font(.headline)
                TaskText(text: session.summary, code: false)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).cardBackground()
    }

    private func autonomous(_ run: TaskHarness) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            title("One run through review", "The agent chooses files. Harness checks each revision on a clean copy. A fresh session reviews the passing diff.", "bolt.circle")
            provider
            Divider()
            HStack {
                Text("Local test").font(.headline)
                Spacer()
                let options = TaskHarness.suggestions(session.files)
                if !options.isEmpty {
                    Menu("Detected checks") {
                        ForEach(options, id: \.self) { item in Button(item) { session.command = item } }
                    }.fixedSize()
                }
            }
            TextField("Test command, e.g. sh scripts/test.sh", text: $session.command, axis: .vertical)
                .textFieldStyle(.roundedBorder).font(.body.monospaced()).lineLimit(1...4)
            if session.command.isEmpty {
                Text("No known test entry point found. Enter the project’s test command once.").foregroundStyle(Color.attention)
            }
            Stepper("Up to \(session.repairs) repair attempts", value: $session.repairs, in: 0...3)
            TextField("Optional guidance or feedback", text: $session.feedback, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...5)
            if !vpn.mayPollServices { Text("Network settings have paused agent requests.").foregroundStyle(Color.attention) }
            HStack {
                Text("Only Accept can stage changes in your project.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Preview run…", action: session.prepare).buttonStyle(CenterButton(primary: true))
                    .disabled(session.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(16).cardBackground()
    }

    private func example(_ name: String, _ content: String, _ symbol: String) -> some View {
        let text = name == "From Pipeline" ? content : locale.interfaceLanguage.string(content)
        return Button { goal = text } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 20).foregroundStyle(Color.indigo)
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalizedStringKey(name)).fontWeight(.semibold)
                    Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
            }.padding(11).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
    }

    private var resume: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Pick up your task", "The private checkout is still on this Mac. Run tests and review the patch again before accepting.", "clock.arrow.circlepath")
            HStack {
                Button("Show files") { NSWorkspace.shared.open(session.root.appendingPathComponent(product.id.uuidString)) }
                Spacer()
                Button("Discard task…", role: .destructive) { discard = true }.buttonStyle(CenterButton())
                Button("Resume task") { session.open(product: product) }.buttonStyle(CenterButton(primary: true))
            }
        }.padding(18).cardBackground()
    }

    private var rail: some View {
        HStack(spacing: 4) {
            ForEach(TaskSession.Step.allCases, id: \.rawValue) { step in
                let current = session.step == step
                let done = step.rawValue < session.available.rawValue
                Button { session.step = step } label: {
                    HStack(spacing: 5) {
                        Image(systemName: done ? "checkmark.circle.fill" : "\(step.rawValue + 1).circle.fill")
                            .foregroundStyle(done ? Color.good : current ? Color.indigo : Color.secondary)
                        Text(LocalizedStringKey(step.title)).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85)
                    }.padding(.vertical, 9).frame(maxWidth: .infinity)
                        .background(current ? Color.indigo.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(session.task == nil || step.rawValue > session.available.rawValue)
                    .accessibilityAddTraits(current ? .isSelected : [])
            }
        }.padding(3).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func header(_ run: TaskHarness) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(run.work.branch, systemImage: "arrow.triangle.branch").lineLimit(1)
                Text(String(run.work.base.prefix(10))).font(.caption.monospaced())
                Spacer()
                Button("Show worktree") { NSWorkspace.shared.open(run.work.checkout) }.buttonStyle(.borderless)
                Menu {
                    Button("Park task…") { park = true }
                    Button("Discard task…", role: .destructive) { discard = true }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }.font(.callout.weight(.medium)).foregroundStyle(Color.indigo)
            Text(run.work.goal).font(.headline).lineLimit(3).help(run.work.goal)
            rail
        }.padding(14).cardBackground()
    }

    private var matches: [String] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return Array(session.files.lazy.filter { term.isEmpty || $0.localizedCaseInsensitiveContains(term) }.prefix(60))
    }

    private func implementation(_ run: TaskHarness) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title(run.changes == nil ? "Choose files for the agent" : "Request a revision",
                  "Only the selected text and your instructions go into the prompt. Changes outside this selection are rejected.", "doc.on.doc")
            HStack {
                TextField("Search files or enter a new relative path", text: $search).textFieldStyle(.roundedBorder)
                if !search.isEmpty && !session.files.contains(search) && TaskWorktree.allowed(search) {
                    Button("Add new path") { session.selected.insert(search); search = "" }
                }
            }
            if !session.selected.isEmpty {
                ForEach(session.selected.sorted(), id: \.self) { path in fileRow(path, selected: true) }
            }
            let visible = matches.filter { !session.selected.contains($0) }
            DisclosureGroup("Repository files · \(session.selected.count) selected",
                            isExpanded: Binding(get: { browsing || !search.isEmpty }, set: { browsing = $0; if !$0 { search = "" } })) {
                if visible.isEmpty {
                    Text(LocalizedStringKey(search.isEmpty ? "Enter a new path above to create a file." : "No more matching files."))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(visible, id: \.self) { fileRow($0, selected: false) }
                            if matches.count == 60 { Text("Search to narrow down the first 60 matches.").font(.caption) }
                        }
                    }.frame(height: min(130, CGFloat(visible.count) * 30))
                }
            }
            TextField("Optional instructions, test output or review feedback", text: $session.feedback, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...6)
            agentPanel(reviewing: false)
        }.padding(16).cardBackground()
    }
    @State private var browsing = true

    private func fileRow(_ name: String, selected: Bool) -> some View {
        Button {
            if selected { session.selected.remove(name) } else { session.selected.insert(name) }
        } label: {
            HStack {
                Image(systemName: selected ? "checkmark.square.fill" : "square").foregroundStyle(selected ? Color.indigo : .secondary)
                Text(name).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                Spacer()
                if selected { Image(systemName: "xmark").font(.caption) }
            }.padding(5).background(selected ? Color.indigo.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(name)
    }

    private func agentPanel(reviewing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Toggle("Enable local agent chat until quit", isOn: $control.localChat).toggleStyle(.switch).controlSize(.small)
            HStack {
                Picker(reviewing ? "Reviewer" : "Agent", selection: $session.agent) {
                    ForEach(LocalAssistant.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.frame(maxWidth: 225)
                Spacer()
                Button(LocalizedStringKey(reviewing ? "Preview review…" : "Preview task…"), action: session.prepare)
                    .buttonStyle(CenterButton(primary: true)).disabled(!reviewing && session.selected.isEmpty)
            }
            if !control.localChat { Text("You can preview the request now. Enable chat to send it.").font(.caption).foregroundStyle(.secondary) }
            if !vpn.mayPollServices { Text("Network settings have paused agent requests.").foregroundStyle(Color.attention) }
        }
    }

    private func revise(_ feedback: String) -> some View {
        Button("Request changes") {
            session.feedback = String(feedback.suffix(6000))
            session.step = .edit
            search = ""
        }.buttonStyle(CenterButton())
    }

    private func tests(_ run: TaskHarness) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title("Test the proposed changes", "Inspect the patch first. Tests run on a fresh copy without local dependencies, Git metadata or network downloads.", "checkmark.diamond")
            if let patch = run.changes { TaskPatch(snapshot: patch).equatable() }
            HStack {
                TextField("Test command, e.g. sh scripts/test.sh", text: $session.command, axis: .vertical)
                    .textFieldStyle(.roundedBorder).font(.body.monospaced()).lineLimit(1...4)
                let suggestions = TaskHarness.suggestions(session.files)
                if !suggestions.isEmpty {
                    Menu("Presets") {
                        ForEach(suggestions, id: \.self) { command in Button(command) { session.command = command } }
                    }.fixedSize()
                }
            }
            Text("Space-separated arguments. For complex commands use a trusted script in the repository.").font(.caption).foregroundStyle(.secondary)
            HStack {
                revise(run.test?.log ?? "")
                Spacer()
                Button(LocalizedStringKey(run.test == nil ? "Run tests…" : "Run again…"), action: session.prepare)
                    .buttonStyle(CenterButton(primary: run.test?.passed != true))
                    .disabled(session.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.command.utf8.count > 1024)
            }
            if let result = run.test {
                Divider()
                Label(result.status.map { "Exit \($0) · " + result.command } ?? "Timed out after 5 minutes",
                      systemImage: result.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(result.passed ? Color.good : Color.attention).textSelection(.enabled)
                if !result.log.isEmpty { TaskText(text: result.log) }
                if result.passed {
                    Button("Choose reviewer") { session.step = .review }.buttonStyle(CenterButton(primary: true))
                } else {
                    Text("Fix the command and retry, or use Request changes to include the last part of the log in an editable draft.")
                        .foregroundStyle(.secondary)
                }
            }
        }.padding(16).cardBackground()
    }

    private func review(_ run: TaskHarness) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title("Get an independent review", "A fresh session sees the goal and diff. You decide which findings matter.", "text.magnifyingglass")
            if let patch = run.changes { TaskPatch(snapshot: patch).equatable() }
            if let review = run.review {
                ForEach(review.replies) { reply in
                    Label(reply.agent.rawValue, systemImage: "bubble.left.fill").font(.headline)
                    TaskText(text: reply.text, code: false)
                }
                if let last = review.replies.last {
                    HStack {
                        revise(last.text)
                        Spacer()
                        if run.ready {
                            Button("Continue to decision") { session.step = .accept }.buttonStyle(CenterButton(primary: true))
                        } else {
                            Text("Resolve the review findings before staging.").foregroundStyle(Color.attention)
                        }
                    }
                    if review.request != nil {
                        DisclosureGroup("Second opinion · includes the first reply") { agentPanel(reviewing: true) }
                    }
                } else { agentPanel(reviewing: true) }
            }
        }.padding(16).cardBackground()
    }

    private func acceptance(_ run: TaskHarness) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title("Stage in \(run.work.branch)", "Your destination must be clean and still on the same commit. Nothing is committed or pushed.", "arrow.down.doc")
            Text(run.work.source).font(.callout.monospaced()).textSelection(.enabled)
            Label("Exit 0 · " + (run.test?.command ?? ""), systemImage: "checkmark.circle.fill").foregroundStyle(Color.good).textSelection(.enabled)
            if let patch = run.changes { TaskPatch(snapshot: patch).equatable() }
            ForEach(run.review?.replies ?? []) { reply in
                Label("\(reply.agent.rawValue) review", systemImage: "text.magnifyingglass").font(.headline)
                TaskText(text: reply.text, code: false)
            }
            Text("Decision to save in Notes").font(.callout.weight(.medium))
            if session.decision.utf8.count > 4000 { Text("Shorten the decision to 4 KB.").foregroundStyle(Color.attention) }
            TextField("Why accept this patch? Saved to product Notes", text: $session.decision, axis: .vertical)
                .lineLimit(2...5).textFieldStyle(.roundedBorder)
            HStack {
                revise(run.review?.replies.last?.text ?? "")
                Spacer()
                Button("Preview acceptance…", action: session.prepare).buttonStyle(CenterButton(primary: true))
                    .disabled(session.decision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.decision.utf8.count > 4000)
            }
        }.padding(16).cardBackground()
    }
}
