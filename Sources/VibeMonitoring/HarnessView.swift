import SwiftUI
import VibeMonitoringCore

struct HarnessView: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var library: ProductLibrary
    @ObservedObject var session: HarnessSession
    @ObservedObject var control: AgentControlStore
    @ObservedObject var vpn: VPNStore
    let product: ProductBook
    @State private var folder = ""
    @State private var scope = ReviewSnapshot.Scope.staged
    @State private var goal = ""
    @State private var discard = false

    private var currentStep: ProductPipeline.Step? {
        guard let step = product.pipeline?.steps.first, step.kind == .review else { return nil }
        return step
    }
    private var busy: Bool { session.activity != nil }
    private var question: String {
        goal.isEmpty ? currentStep?.instruction ?? "Find regressions and propose one test for each finding." : goal
    }
    private var path: String { folder.isEmpty ? product.folders.first ?? "" : folder }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let other = session.owner, other != product.id {
                HStack {
                    if let book = library.products.first(where: { $0.id == other }) {
                        Text("One review is open for " + book.name).font(.headline)
                        Spacer()
                        Button("Open review") {
                            library.selected = book.id
                            library.page = "Harness"
                        }.buttonStyle(CenterButton(primary: true))
                    } else {
                        Text("This review’s product was removed.")
                        if busy { Button("Stop", action: session.stop) } else { reset }
                    }
                }.padding(16).cardBackground()
            } else {
                if let activity = session.activity {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(activity)
                        Spacer()
                        Button("Stop", action: session.stop).buttonStyle(CenterButton())
                    }
                }
                if let issue = session.issue {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(Color.attention)
                }
                if let run = session.review {
                    snapshot(run)
                    ForEach(run.replies) { reply in
                        VStack(alignment: .leading, spacing: 10) {
                            Label(reply.agent.rawValue, systemImage: "bubble.left").font(.headline)
                            Text(reply.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).cardBackground()
                    }
                    if let input = run.request { sendPanel(input, second: !run.replies.isEmpty) }
                    if !run.replies.isEmpty { decision(run) }
                } else {
                    setup
                }
            }
        }
        .confirmationDialog("Discard this review and your unsaved decision?", isPresented: $discard, titleVisibility: .visible) {
            Button("Discard review", role: .destructive, action: session.clear)
        }
        .sheet(item: $session.preview) { preview in
            VStack(alignment: .leading, spacing: 12) {
                Text("Send to \(preview.agent.rawValue)?").font(.title2.bold())
                Text("Check for tokens, keys and private data. Your CLI may send the entire patch to your provider and use plan quota.")
                Text(preview.binary).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                ScrollView {
                    Text(preview.input).font(.system(.body, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(12).cardBackground()
                HStack {
                    if !control.localChat { Text("Enable chat in Harness first.").foregroundStyle(Color.attention) }
                    else if !vpn.mayPollServices { Text("Network access paused.").foregroundStyle(Color.attention) }
                    else { Text("\(preview.input.utf8.count) bytes · 3 minute limit").foregroundStyle(.secondary) }
                    Spacer()
                    Button("Cancel") { session.preview = nil }.keyboardShortcut(.cancelAction)
                    Button("Send once") { session.send(preview, store: store) }
                        .buttonStyle(CenterButton(primary: true)).disabled(!canSend || busy)
                }
            }.padding(20).frame(width: 640, height: 500)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("READ-ONLY REVIEW", systemImage: "text.magnifyingglass").font(.caption.bold()).foregroundStyle(Color.indigo)
            Text("Review a change with a local agent").font(.title2.bold())
            HStack(spacing: 10) {
                Label("Inspect diff", systemImage: "doc.text.magnifyingglass")
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                Label("Ask an agent", systemImage: "bubble.left")
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                Label("Decide", systemImage: "checkmark.circle")
            }.font(.callout.weight(.medium)).foregroundStyle(Color.indigo)
             .padding(12).frame(maxWidth: .infinity).background(Color.indigo.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            Text("Pick a Git snapshot, inspect the request and decide what to keep. The agent runs in an empty folder. No project files are edited.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            Divider()
            if product.folders.isEmpty {
                Label("Add a Git folder above to start.", systemImage: "folder.badge.plus")
            } else {
                Picker("Repository", selection: Binding(get: { path }, set: { folder = $0 })) {
                    ForEach(product.folders, id: \.self) { path in Text(path).truncationMode(.middle).tag(path) }
                }
                Picker("Review", selection: $scope) {
                    ForEach(ReviewSnapshot.Scope.allCases, id: \.self) { value in Text(LocalizedStringKey(value.rawValue)).tag(value) }
                }.pickerStyle(.segmented)
                Text(LocalizedStringKey(scope == .staged ? "Only changes added to the Git index. Unstaged edits stay out." :
                     "Compare HEAD to its parent. Local edits stay out. Merge commits are unsupported."))
                    .font(.callout).foregroundStyle(.secondary)
                Text(LocalizedStringKey(currentStep == nil ? "Review goal" : "Review goal from Pipeline")).font(.headline)
                TextField("What could break?", text: $goal, axis: .vertical)
                    .lineLimit(2...5).textFieldStyle(.roundedBorder)
                    .onAppear { if goal.isEmpty { goal = question } }
                HStack {
                    Text(LocalizedStringKey(currentStep == nil ? "Save your decision in Notes." : "Your decision can complete this AI review."))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        session.load(product: product, folder: path, scope: scope, goal: goal, library: library)
                    } label: { Label("Inspect diff", systemImage: "arrow.right") }
                        .buttonStyle(CenterButton(primary: true))
                        .disabled(busy || store.isDemo || !product.folders.contains(path) || goal.utf8.count > 8000 ||
                                  goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (currentStep != nil && product.pipeline?.pauseReason != nil))
                }
                if currentStep != nil, product.pipeline?.pauseReason != nil { Text("Resume this pipeline first.").foregroundStyle(Color.attention) }
                if goal.utf8.count > 8000 { Text("Shorten the goal to 8 KB.").foregroundStyle(Color.attention) }
            }
        }.padding(18).cardBackground()
    }

    private var reset: some View {
        Button("Start over…") { discard = true }.disabled(busy).buttonStyle(CenterButton())
    }

    private func snapshot(_ run: ReviewHarness) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(run.snapshot.scope.rawValue, systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
                Text(String(run.snapshot.head.prefix(12))).font(.body.monospaced())
                Spacer()
                reset
            }
            Text(run.snapshot.folder).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            Text(run.goal).fontWeight(.medium)
            if run.snapshot.warnings.isEmpty {
                Label("Git whitespace check passed · Tests have not run", systemImage: "checkmark.circle").foregroundStyle(Color.good)
            } else {
                Text(run.snapshot.warnings).foregroundStyle(Color.attention).textSelection(.enabled)
            }
            DisclosureGroup("View patch · \(run.snapshot.patch.utf8.count) bytes") {
                Text(run.snapshot.patch).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(16).cardBackground()
    }

    private var canSend: Bool { control.localChat && vpn.mayPollServices && !store.isDemo }

    private func sendPanel(_ input: String, second: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedStringKey(second ? "Second opinion · Optional" : "Choose a reviewer")).font(.headline)
            Text(second ? "A separate session will see the same patch and the first reply. Choose a different agent for another perspective." :
                    "Only the goal and patch go into the review prompt. Check the full text before sending.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker("Agent", selection: $session.agent) {
                    ForEach(LocalAssistant.allCases, id: \.self) { agent in Text(agent.rawValue).tag(agent) }
                }.labelsHidden().frame(maxWidth: 180).disabled(busy)
                Spacer()
                Button("Preview request…", action: session.prepare).buttonStyle(CenterButton(primary: !second))
                    .disabled(busy || input.utf8.count > 64_000 || store.isDemo)
            }
            Toggle("Enable local agent chat until quit", isOn: $control.localChat).toggleStyle(.switch).controlSize(.small)
                .disabled(store.isDemo)
            if !vpn.mayPollServices { Text("Agent requests are paused by network settings.").foregroundStyle(.secondary) }
            if input.utf8.count > 64_000 { Text("The combined request exceeds 64 KB. Skip the second opinion.").foregroundStyle(Color.attention) }
        }.padding(16).cardBackground()
    }

    private func decision(_ run: ReviewHarness) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your decision").font(.headline)
            TextField("Summarize what you verified and what needs to change.", text: $session.decision, axis: .vertical)
                .lineLimit(2...8).textFieldStyle(.roundedBorder).disabled(busy)
            Text("Only this decision and the review reference are saved locally. The diff is checked again before saving.")
                .font(.caption).foregroundStyle(.secondary)
            Text(run.source).textSelection(.enabled)
                .font(.caption).foregroundStyle(.secondary)
            if session.decision.utf8.count > 4000 { Text("Shorten the decision to 4 KB.").foregroundStyle(Color.attention) }
            Button(LocalizedStringKey(run.stepID == nil ? "Save decision to Notes" : "Accept review & continue")) { session.save(library: library) }
                .buttonStyle(CenterButton(primary: true))
                .disabled(busy || session.decision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.decision.utf8.count > 4000)
        }.padding(16).cardBackground()
    }
}
