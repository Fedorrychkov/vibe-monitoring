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
    @State private var kind = ProductPipeline.Kind.plan
    @State private var instruction = ""
    @State private var path: String?
    @State private var evidence = ""
    @State private var issue: String?
    @State private var linkedSession: String?
    @State private var historyVisible = false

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
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Pipeline", systemImage: "list.number").font(.headline)
                Spacer()
                Text("\(pipeline.steps.count) queued · \(pipeline.results.count) accepted").foregroundStyle(.secondary)
            }
            if let reason = pipeline.pauseReason {
                HStack {
                    Text("Paused · " + reason).foregroundStyle(Color.attention)
                    Spacer()
                    Button("Resume") { edit { $0.pause(nil) } }
                }
            }
            ForEach(pipeline.steps) { step in
                let current = pipeline.steps.first?.id == step.id
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        let number = (pipeline.steps.firstIndex(where: { $0.id == step.id }) ?? 0) + 1
                        Text(String(number)).font(.caption.bold()).monospacedDigit()
                            .frame(width: 21, height: 21).foregroundStyle(current ? Color.white : .secondary)
                            .background(current ? Color.indigo : .secondary.opacity(0.12), in: Circle())
                        Text(current ? "Next · " + step.kind.rawValue : step.kind.rawValue).fontWeight(.semibold)
                        Spacer()
                        if !current {
                            Button { edit { $0.moveUp(step.id) } } label: { Image(systemName: "arrow.up") }.help("Move up")
                        }
                        Button { edit { $0.remove(step.id) } } label: { Image(systemName: "minus.circle") }.help("Remove step")
                    }.buttonStyle(.borderless)
                    Text(step.instruction).textSelection(.enabled)
                    if let path = step.checkout { Text(path).font(.caption).foregroundStyle(.secondary) }
                    if current, pipeline.pauseReason == nil { actions(step) }
                }.padding(12).background(Color.indigo.opacity(current ? 0.08 : 0.025), in: RoundedRectangle(cornerRadius: 9))
            }
            if let issue { Text(issue).foregroundStyle(Color.attention) }
            Divider()
            HStack {
                Picker("Add step", selection: $kind) {
                    ForEach(ProductPipeline.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Spacer()
                Button("Add") {
                    let step = ProductPipeline.Step(kind: kind, instruction: instruction, checkout: path)
                    if edit({ $0.add(step) }) { instruction = ""; path = nil }
                }.disabled(!valid(instruction) || (kind == .checks && !paths.contains(path ?? "")))
            }
            if kind == .checks {
                Picker("Checkout", selection: $path) {
                    Text("Choose linked checkout").tag(String?.none)
                    ForEach(paths, id: \.self) { Text($0).tag(Optional($0)) }
                }
                if paths.isEmpty { Text("Link a Git folder and enable worktree discovery.").foregroundStyle(.secondary) }
            }
            TextField("Goal, acceptance criteria or review instructions", text: $instruction, axis: .vertical).lineLimit(2...5)
            if !pipeline.results.isEmpty {
                DisclosureGroup("Accepted steps", isExpanded: $historyVisible) {
                    ForEach(pipeline.results) { result in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(result.step.kind.rawValue + " · " + result.date.formatted()).foregroundStyle(.secondary)
                            Text(result.step.instruction).fontWeight(.medium)
                            Text(result.evidence)
                            if let usage = result.usage { usageLine(usage) }
                            if let head = result.head { Text((result.step.checkout ?? "") + " · " + head).font(.caption.monospaced()) }
                        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    }
                }
            }
        }.textFieldStyle(.roundedBorder).padding(16).cardBackground()
        .onChange(of: pipeline.steps.first?.id) { _ in evidence = ""; linkedSession = nil; issue = nil }
    }

    private var paths: [String] { projects.flatMap(\.checkouts).compactMap { $0.worktree?.path } }
    private func valid(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= 8000
    }

    private var sessions: [ProductPipeline.Usage] {
        let linked = Set(pipeline.results.compactMap { $0.usage?.identity })
        return projects.flatMap(\.rows).compactMap { ProductPipeline.Usage($0.session) }.filter { !linked.contains($0.identity) }
    }
    private func usageLine(_ usage: ProductPipeline.Usage) -> some View {
        let cost = usage.estimatedUSD.map { " · ≈ " + $0.formatted(.currency(code: "USD")) } ?? ""
        return Text(usage.source + " · " + usage.tokens.formatted() + " session tokens" + cost + (usage.partial ? " · partial" : ""))
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func actions(_ step: ProductPipeline.Step) -> some View {
        let shown = step.kind == .checks ? check(step) : nil
        let candidates = sessions
        let linked = candidates.first { $0.identity == linkedSession }
        if let prompt = step.prompt {
            Button("Prepare in Chat…") {
                guard !chat.pending, chat.draft.isEmpty,
                      chat.conversation.exchanges.isEmpty || chat.productID == product.id else {
                    issue = "Finish your current message or clear the previous product’s chat first."
                    return
                }
                chat.productID = product.id
                chat.includeNotes = false
                chat.includeHistory = false
                chat.draft = prompt
                issue = nil
                openChat()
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
        TextField("Evidence, conclusion or reason to pause", text: $evidence, axis: .vertical).lineLimit(1...5)
        HStack {
            Button("Pause") {
                if edit({ $0.pause(evidence) }) { evidence = "" }
            }.disabled(!valid(evidence))
            Spacer()
            Button("Accept step") {
                let latest = step.kind == .checks ? check(step) : nil
                guard step.kind != .checks || (latest != nil && shown == latest) else {
                    issue = "Checkout or checks changed. Refresh and review again."
                    return
                }
                edit { _ = $0.accept(step.id, evidence: evidence, check: latest, usage: linked) }
            }.disabled(!valid(evidence) || (linkedSession != nil && linked == nil) || (step.kind == .checks && (shown == nil || trees.isScanning)))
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
