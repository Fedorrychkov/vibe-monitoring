import SwiftUI
import VibeMonitoringCore

struct PipelineView: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var library: ProductLibrary
    @ObservedObject var github: GitHubStore
    @ObservedObject var trees: WorktreeStore
    @ObservedObject var chat: ChatSession
    let product: ProductBook
    let openChat: () -> Void
    @State private var editor: PipelineEditor.Draft?
    @State private var naming = false
    @State private var templateName = ""
    @State private var pausing = false
    @State private var reason = ""
    @State private var removing = false
    @State private var includePrevious = false
    @State private var showUsage = false
    @State private var showHistory = false
    @State private var evidence = ""
    @State private var issue: String?
    @State private var linkedSession: String?


    private var pipeline: ProductPipeline { product.pipeline ?? ProductPipeline() }
    private var projects: [SessionProject] {
        let snapshot = trees.enabled && trees.hasScanned ? trees.snapshot : nil
        let roots = product.roots(in: snapshot)
        return store.sections.projects(in: snapshot, folders: product.folders).filter { roots.contains($0.path ?? "") }
    }
    private func project(for step: ProductPipeline.Step) -> SessionProject? {
        guard let path = step.checkout else { return nil }
        return projects.first { $0.checkouts.contains { $0.worktree?.path == path } }
    }
    private func check(_ step: ProductPipeline.Step) -> ProductPipeline.Check? {
        guard let project = project(for: step),
              let checkout = project.checkouts.first(where: { $0.worktree?.path == step.checkout }),
              let tree = checkout.worktree else { return nil }
        return .init(tree: tree, checks: store.checks(project, checkout), scanned: trees.snapshot.updatedAt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(Color.attention)
            }
            if let first = pipeline.steps.first {
                active(first)
                if pipeline.steps.count > 1 {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Up next").font(.headline)
                            Spacer()
                            Button("Edit order") { customize(1) }.buttonStyle(.borderless)
                        }
                        ForEach(Array(pipeline.steps.enumerated().dropFirst()), id: \.element.id) { index, step in
                            Divider()
                            Button { customize(index) } label: {
                                HStack(spacing: 12) {
                                    FlowIcon(kind: step.kind)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("\(pipeline.results.count + index + 1) · \(step.kind.rawValue)").fontWeight(.semibold)
                                        Text(step.instruction).lineLimit(2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "pencil").foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.padding(16).cardBackground()
                }
            } else if !pipeline.results.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Label("\(pipeline.results.count) accepted · No pending steps", systemImage: "checkmark.circle.fill").foregroundStyle(Color.good)
                    Text(pipeline.title).font(.title2.bold())
                    Text("Repeat these steps with a fresh result for each one, or choose another workflow below. History stays here.").foregroundStyle(.secondary)
                    HStack {
                        Button("Repeat pipeline") { present(.init(pipeline.title, pipeline.sequence)) }.buttonStyle(CenterButton(primary: true))
                        saveTemplate
                    }
                }.padding(18).cardBackground()
            }
            if !pipeline.results.isEmpty || pipeline.history?.isEmpty == false { history }
            if let saved = pipeline.templates, !saved.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Saved templates").font(.headline)
                    ForEach(saved) { template in
                        HStack {
                            Label(template.name, systemImage: "bookmark")
                            Spacer()
                            Text("\(template.steps.count) steps").foregroundStyle(.secondary)
                            Button(LocalizedStringKey(pipeline.steps.isEmpty ? "Use template" : "Append steps")) {
                                if pipeline.steps.isEmpty { present(template) }
                                else {
                                    let copies = template.steps.map { ProductPipeline.Step(kind: $0.kind, instruction: $0.instruction, checkout: $0.checkout) }
                                    present(.init(pipeline.title, pipeline.steps + copies), index: pipeline.steps.count)
                                }
                            }.buttonStyle(CenterButton())
                            Menu {
                                Button("Remove saved template", role: .destructive) { edit { $0.deleteTemplate(template.id) } }
                            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                        }
                    }
                }.padding(16).cardBackground()
            }
            if pipeline.steps.isEmpty { PipelineGallery { present($0) } }
        }
        .sheet(item: $editor) { draft in
            PipelineEditor(draft: draft, paths: paths, starting: pipeline.steps.isEmpty, writtenResults: Set(pipeline.steps.filter { library.drafts[$0.id]?.isEmpty == false }.map(\.id))) { value in
                var next = pipeline
                guard next.configure(value, starting: pipeline.steps.isEmpty) else { return false }
                guard library.update(product.id, change: { $0.pipeline = next }) else { return false }
                let pending = Set(next.steps.map(\.id))
                for step in pipeline.steps where !pending.contains(step.id) {
                    library.drafts[step.id] = nil
                }
                showHistory = false
                return true
            }
        }
        .alert("Save all steps as a template", isPresented: $naming) {
            TextField("Template name", text: $templateName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                var next = pipeline
                guard next.saveTemplate(named: templateName) else {
                    issue = "Use a unique template name of 1–100 characters."
                    return
                }
                edit { $0 = next }
            }
        } message: { Text("Includes instructions and checkout paths for this product. Results and chat messages stay out.") }
        .alert("Pause this pipeline", isPresented: $pausing) {
            TextField("What is blocking you?", text: $reason)
            Button("Cancel", role: .cancel) {}
            Button("Pause") { edit { $0.pause(valid(reason) ? reason : "Paused by you") } }
        }
        .confirmationDialog("Remove all remaining steps? Accepted results stay in history.", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove pending steps", role: .destructive) {
                edit { flow in for step in flow.steps { flow.remove(step.id) } }
            }
        }
        .onAppear { loadDraft() }
        .onChange(of: pipeline.steps.first?.id) { _ in loadDraft() }
    }

    private func loadDraft() {
        linkedSession = nil
        issue = nil
        includePrevious = false
        showUsage = false
        evidence = pipeline.steps.first.flatMap { library.drafts[$0.id] } ?? ""
    }

    private func present(_ template: ProductPipeline.Template, index: Int = 0) {
        editor = .init(template: template, index: index)
    }

    private func customize(_ index: Int) { present(.init(pipeline.title, pipeline.steps), index: index) }

    private var saveTemplate: some View {
        Button { templateName = pipeline.title; naming = true } label: {
            Label("Save template", systemImage: "bookmark")
        }.buttonStyle(CenterButton())
    }

    private func active(_ first: ProductPipeline.Step) -> some View {
        let n = pipeline.results.count + 1
        let total = pipeline.steps.count + n - 1
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(pipeline.title).font(.system(size: 18, weight: .bold)).lineLimit(2)
                Spacer()
                Button { customize(0) } label: { Label("Edit steps", systemImage: "slider.horizontal.3") }.buttonStyle(CenterButton())
                Menu {
                    Button("Add step at end") {
                        present(.init(pipeline.title, pipeline.steps + [.init(kind: .manual, instruction: "")]), index: pipeline.steps.count)
                    }
                    if pipeline.pauseReason == nil { Button("Pause…") { reason = ""; pausing = true } }
                    Divider()
                    Button("Remove pending steps…", role: .destructive) { removing = true }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            ProgressView(value: Double(n-1), total: Double(total)).tint(.good)
            HStack(spacing: 12) {
                FlowIcon(kind: first.kind)
                VStack(alignment: .leading, spacing: 2) {
                    Text("STEP \(n) OF \(total)   /   " + first.kind.owner.uppercased()).font(.caption.bold()).foregroundStyle(first.kind.color)
                    Text(LocalizedStringKey(first.kind.rawValue)).font(.headline)
                }
                Spacer()
                if pipeline.pauseReason == nil { Button("Pause…") { reason = ""; pausing = true }.buttonStyle(.borderless) }
            }
            Text(first.instruction).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let reason = pipeline.pauseReason {
                HStack {
                    Label(reason, systemImage: "pause.circle.fill").foregroundStyle(Color.attention)
                    Spacer()
                    Button("Resume") { edit { $0.pause(nil) } }.buttonStyle(CenterButton(primary: true))
                }
            } else {
                Text(LocalizedStringKey(first.kind.help)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let previous = pipeline.results.first {
                    DisclosureGroup("Previous result · " + previous.step.kind.rawValue) {
                        Text(previous.evidence).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                actions(first)
            }
            Divider()
            HStack {
                Button {
                    present(.init(pipeline.title, pipeline.steps + [.init(kind: .manual, instruction: "")]), index: pipeline.steps.count)
                } label: { Label("Add step", systemImage: "plus") }.buttonStyle(CenterButton())
                Spacer()
                saveTemplate
            }
        }.padding(18).cardBackground()
    }

    private var history: some View {
        DisclosureGroup("Results & history", isExpanded: $showHistory) {
            results(pipeline.results)
            ForEach(pipeline.history ?? []) { run in
                DisclosureGroup(run.name) { results(run.results) }
            }
        }.padding(16).cardBackground()
    }

    private func results(_ items: [ProductPipeline.Result]) -> some View {
        ForEach(items) { result in
            VStack(alignment: .leading, spacing: 5) {
                Divider()
                Text(result.step.kind.rawValue + " · " + result.date.formatted()).foregroundStyle(.secondary)
                Text(result.step.instruction).fontWeight(.medium)
                Text(result.evidence)
                if let usage = result.usage { usageLine(usage) }
                if let head = result.head { Text((result.step.checkout ?? "") + " · " + head).font(.caption.monospaced()) }
            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
        }
    }

    private var paths: [String] { projects.flatMap(\.checkouts).compactMap { $0.worktree?.path } }
    private func valid(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= 8000
    }

    private var sessions: [ProductPipeline.Usage] {
        let linked = pipeline.usedSessions
        return projects.flatMap(\.rows).compactMap { ProductPipeline.Usage($0.session) }.filter { !linked.contains($0.identity) }
    }
    private func usageLine(_ usage: ProductPipeline.Usage) -> some View {
        let cost = usage.estimatedUSD.map { " · ≈ " + $0.formatted(.currency(code: "USD")) } ?? ""
        let partial = usage.partial ? " · partial" : ""
        let label = "\(usage.source) · \(usage.tokens.formatted()) session tokens\(cost)\(partial)"
        return Text(label).font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func actions(_ step: ProductPipeline.Step) -> some View {
        let shown = step.kind == .checks ? check(step) : nil
        let candidates = sessions
        let linked = candidates.first { $0.identity == linkedSession }
        if step.kind == .review {
            Button { library.page = "Review" } label: {
                Label("Review Git changes", systemImage: "text.magnifyingglass")
            }.buttonStyle(CenterButton(primary: true))
        }
        if step.kind != .checks, let folder = step.checkout ?? product.folders.first {
            NewTaskButton(store: store, folder: folder, goal: step.instruction, title: "Give this step to an agent").buttonStyle(CenterButton())
        }
        if let prompt = step.prompt {
            HStack {
                Button {
                    if chat.stepID == step.id && chat.productID == product.id { openChat(); return }
                    guard !chat.pending, chat.draft.isEmpty,
                          chat.conversation.exchanges.isEmpty || chat.productID == product.id else {
                        issue = "Your chat has a draft or a different product. Finish it or use New chat before preparing this step."
                        return
                    }
                    chat.productID = product.id
                    chat.stepID = step.id
                    chat.includeNotes = false
                    chat.includeHistory = false
                    chat.draft = prompt
                    if includePrevious, let previous = pipeline.results.first {
                        chat.draft += "\n\nPrevious result (context only)\n" + previous.evidence
                    }
                    issue = nil
                    openChat()
                } label: {
                    Label(LocalizedStringKey(chat.stepID == step.id ? "Return to chat" : "Draft in Chat"), systemImage: "bubble.left.and.bubble.right")
                }.buttonStyle(CenterButton())
                if !pipeline.results.isEmpty && chat.stepID != step.id {
                    Toggle("Include previous result", isOn: $includePrevious)
                }
                if chat.replyStepID == step.id, chat.productID == product.id, let answer = chat.conversation.exchanges.last?.answer {
                    Button("Use reply as draft") {
                        evidence = answer
                        library.drafts[step.id] = answer
                    }.disabled(!evidence.isEmpty).buttonStyle(CenterButton())
                }
            }
        }
        if step.kind == .checks {
            if let project = project(for: step) { ProjectBranches(project: project, store: store, github: github) }
            HStack {
                Text(shown.map { "Checks passed · " + $0.head.prefix(10) } ?? "Needs a recent clean checkout and successful GitHub checks.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Refresh Git") { Task { await trees.refreshIfDue(sessions: store.snapshot.sessions, force: true) } }
                    .disabled(trees.isScanning || !trees.enabled)
            }
        }
        if !candidates.isEmpty || linkedSession != nil {
            DisclosureGroup("Link session usage (optional)", isExpanded: $showUsage) {
                Picker("Usage snapshot", selection: $linkedSession) {
                    Text("No session").tag(String?.none)
                    ForEach(candidates, id: \.identity) { item in
                        Text(item.source + " · " + item.tokens.formatted() + " tokens").tag(Optional(item.identity))
                    }
                }
                if let linked {
                    usageLine(linked)
                    Text("Includes the session’s full reported usage, possibly across tasks. No separate charge is inferred for this step.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if linkedSession != nil { Text("Session unavailable. Choose another or clear the selection.").foregroundStyle(Color.attention) }
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("Your result").font(.headline)
            TextField("What did you verify or decide?", text: Binding(get: { evidence }, set: {
                evidence = $0
                library.drafts[step.id] = $0
            }), axis: .vertical).lineLimit(2...6).textFieldStyle(.roundedBorder)
            Text(evidence.utf8.count > 8000 ? "Shorten this result to 8 KB." : "Example · " + step.kind.exampleResult)
                .font(.caption).foregroundStyle(.secondary)
        }
        HStack {
            Text("Accepted results stay in local history.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(LocalizedStringKey(pipeline.steps.count == 1 ? "Accept & finish" : "Accept & continue")) {
                let latest = step.kind == .checks ? check(step) : nil
                guard step.kind != .checks || (latest != nil && shown == latest) else {
                    issue = "Checkout or checks changed. Refresh and review again."
                    return
                }
                var next = pipeline
                guard next.accept(step.id, evidence: evidence, check: latest, usage: linked) else {
                    issue = "This step changed. Review it again."
                    return
                }
                if edit({ $0 = next }) {
                    library.drafts[step.id] = nil
                    if chat.stepID == step.id { chat.stepID = nil }
                    if next.steps.isEmpty { showHistory = true }
                }
            }.buttonStyle(CenterButton(primary: true)).disabled(!valid(evidence) || (linkedSession != nil && linked == nil) || (step.kind == .checks && (shown == nil || trees.isScanning)))
        }
    }

    @discardableResult private func edit(_ action: (inout ProductPipeline) -> Void) -> Bool {
        issue = nil
        return library.update(product.id) { item in
            var value = item.pipeline ?? ProductPipeline()
            action(&value)
            item.pipeline = value
        }
    }
}
