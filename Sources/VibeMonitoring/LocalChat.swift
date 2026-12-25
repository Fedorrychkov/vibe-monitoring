import AppKit
import SwiftUI
import VibeMonitoringCore

@MainActor
final class ChatSession: ObservableObject {
    @Published var agent = LocalAssistant.codex
    @Published var productID: UUID?
    @Published var stepID: UUID?
    @Published private(set) var replyStepID: UUID?
    @Published var draft = ""
    @Published var includeNotes = false
    @Published var includeHistory = true
    @Published private(set) var issue: String?
    @Published private(set) var conversation = LocalConversation()
    @Published private(set) var pending = false
    private var running: CommandRunner.Request?
    private var cancelled = false

    var hasContent: Bool { pending || !conversation.exchanges.isEmpty || !draft.isEmpty }

    func clear() {
        guard !pending else { return }
        issue = nil
        stepID = nil
        replyStepID = nil
        conversation = LocalConversation()
        draft = ""
        includeNotes = false
        includeHistory = true
    }

    func stop() {
        guard pending else { return }
        cancelled = true
        running?.cancel()
    }

    func send(_ preview: Preview, store: MonitorStore) {
        guard !pending, !store.isDemo, store.control.localChat, store.vpn.mayPollServices,
              agent == preview.agent, agent.executable() == preview.binary, preview.input.utf8.count <= 64_000 else {
            issue = "Agent or network state changed. Check settings and review again."
            return
        }
        let origin = stepID
        let request = CommandRunner.Request(preview.input)
        let environment = agent == .codex ? ["CODEX_HOME": NSString(string: store.codexHome).expandingTildeInPath] : [:]
        running = request
        pending = true
        cancelled = false
        issue = nil
        Task {
            let result = await CommandRunner.run(preview.binary, preview.agent.arguments, environment: environment,
                                                 timeout: 180, request: request)
            defer { running = nil; pending = false }
            guard !cancelled else { issue = "Stopped. The provider may already have received the request."; return }
            let answer = String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard result.status == 0, !answer.isEmpty, result.output.count < 1_000_000 else {
                issue = result.status == nil ? "CLI unavailable or timed out. Check the agent before retrying." :
                    "No complete answer. Check the CLI version and login in Terminal. Nothing was retried."
                return
            }
            replyStepID = origin
            conversation.record(question: preview.question, answer: answer)
            draft = ""
            includeNotes = false
        }
    }

    struct Preview: Identifiable {
        let id = UUID()
        let agent: LocalAssistant
        let binary: String
        let question: String
        let input: String
    }
}

struct ProductChatButton: View {
    @ObservedObject var chat: ChatSession
    let product: ProductBook
    let openChat: () -> Void
    @State private var confirm = false

    var body: some View {
        Button {
            if chat.productID == product.id { openChat() }
            else if chat.hasContent { confirm = true }
            else { start() }
        } label: { Label("Chat", systemImage: "bubble.left.and.bubble.right") }
        .help("Open chat for this product. Notes are optional.")
        .confirmationDialog("Another conversation is open. Starting a new one clears its messages and draft.",
                            isPresented: $confirm, titleVisibility: .visible) {
            Button("View current chat", action: openChat)
            if !chat.pending { Button("Clear and start with \(product.name)", role: .destructive, action: start) }
        }
    }

    private func start() {
        guard !chat.pending else { return }
        chat.clear()
        chat.productID = product.id
        openChat()
    }
}

struct LocalChat: View {
    @Environment(\.locale) private var locale
    @ObservedObject var store: MonitorStore
    @ObservedObject var control: AgentControlStore
    @ObservedObject var chat: ChatSession
    @ObservedObject var library: ProductLibrary
    @ObservedObject var vpn: VPNStore
    @State private var preview: ChatSession.Preview?
    @State private var binaries: [LocalAssistant: String]?
    @State private var confirmingClear = false
    @State private var discovery = UUID()
    private var binary: String? { binaries?[chat.agent] }
    @FocusState private var typing: Bool
    private var selected: ProductBook? { library.products.first { $0.id == chat.productID } }

    private var choices: some View {
        HStack {
            Picker("Agent", selection: $chat.agent) {
                ForEach(LocalAssistant.allCases, id: \.self) { assistant in
                    let missing = binaries != nil && binaries?[assistant] == nil
                    Text(assistant.rawValue + (missing ? " · missing" : "")).tag(assistant)
                }
            }.frame(maxWidth: 216).disabled(!chat.conversation.exchanges.isEmpty)
            Picker("Product", selection: $chat.productID) {
                Text("No product").tag(UUID?.none)
                if selected == nil, let id = chat.productID { Text("Deleted product").tag(Optional(id)) }
                ForEach(library.products) { Text($0.name).tag(Optional($0.id)) }
            }.frame(maxWidth: 300).disabled(chat.hasContent || origin != nil)
                .onChange(of: chat.productID) { _ in chat.includeNotes = false }
            Spacer()
            Button("New chat…") { confirmingClear = true }
                .disabled(!chat.hasContent && chat.stepID == nil)
                .confirmationDialog("Clear this conversation and draft?", isPresented: $confirmingClear, titleVisibility: .visible) {
                    Button("Clear and start over", role: .destructive) { chat.clear(); chat.productID = nil; typing = true }
                }
        }.disabled(chat.pending)
    }

    private var origin: ProductPipeline.Step? {
        guard let id = chat.stepID, let step = selected?.pipeline?.steps.first, step.id == id else { return nil }
        return step
    }

    private func suggestion(_ title: String, kind: ProductPipeline.Kind, text: String) -> some View {
        Button {
            chat.draft = locale.interfaceLanguage.string(text) + "\n"
            typing = true
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                FlowIcon(kind: kind)
                Text(LocalizedStringKey(title)).font(.headline)
                Text(LocalizedStringKey(text)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Label("Use prompt", systemImage: "arrow.down.right").font(.caption.weight(.medium)).foregroundStyle(.indigo)
            }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).cardBackground().contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 12) {
            (selected.map { Text("Ask about \($0.name)") } ?? Text("Ask a local agent")).font(.system(size: 22, weight: .bold)).lineLimit(1)
            Text("This chat starts in an empty folder. Paste code or attach notes for context. Your existing sessions stay in Work.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if chat.draft.isEmpty && !chat.pending {
                HStack(alignment: .top, spacing: 12) {
                    suggestion("Plan a feature", kind: .plan, text: "Break this goal into small changes with testable acceptance criteria.")
                    suggestion("Review a diff", kind: .review, text: "Review this diff for regressions. Rank findings by impact and cite the affected lines.")
                    suggestion("Design a test", kind: .manual, text: "Turn this bug report into reproduction steps and a regression test.")
                }.fixedSize(horizontal: false, vertical: true)
            } else if let origin {
                Label(LocalizedStringKey(origin.kind.help), systemImage: "lightbulb").foregroundStyle(.indigo)
            }
        }.frame(maxWidth: 820, alignment: .leading).padding(.vertical, 16)
    }

    @ViewBuilder private var connection: some View {
        if store.isDemo {
            Text("Preview only · Sending is disabled.").foregroundStyle(.secondary)
        } else if binaries == nil {
            Text("Looking for local agents…").foregroundStyle(.secondary)
        } else if binary == nil {
            HStack {
                Text(LocalizedStringKey(chat.agent == .team ? "TeamClaude needs Claude Code and a recognized T3 wrapper." : "Agent not found. Choose another or check its path in Dev Doctor."))
                    .foregroundStyle(Color.attention)
                Button("Check again") { binaries = nil; discovery = UUID() }
                Button("Dev Doctor") { store.workspace.developmentPage = .doctor }
            }
        } else if !vpn.mayPollServices {
            HStack {
                Text("Sending paused until network access is confirmed.").foregroundStyle(Color.attention)
                if control.localChat { Button("Disable chat") { control.localChat = false } }
            }
        } else {
            HStack {
                Toggle("Enable chat until quit", isOn: $control.localChat).toggleStyle(.switch).controlSize(.small)
                Text(LocalizedStringKey(control.localChat ? "Review each message before sending. Your provider may use your plan." : "Enable to review and send a message using your CLI. You can draft while it’s off."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            choices
            if let origin, let selected {
                HStack {
                    FlowIcon(kind: origin.kind)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Pipeline · " + origin.kind.rawValue).fontWeight(.semibold)
                        Text(origin.instruction).lineLimit(2).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(LocalizedStringKey(chat.replyStepID == origin.id ? "Review result in Pipeline" : "Back to Pipeline")) {
                        library.selected = selected.id
                        library.page = "Pipeline"
                        store.workspace.developmentPage = .products
                    }.buttonStyle(CenterButton(primary: chat.replyStepID == origin.id))
                }.padding(12).cardBackground()
            }
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if chat.conversation.exchanges.isEmpty { introduction }
                        ForEach(chat.conversation.exchanges) { turn in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(turn.question).fontWeight(.medium).foregroundStyle(.indigo)
                                Text(turn.answer)
                            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                .padding().cardBackground().id(turn.id)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.onChange(of: chat.conversation.exchanges.last?.id) { id in
                    if let id { reader.scrollTo(id, anchor: .bottom) }
                }
            }
            connection
            if let issue = chat.issue { Text(issue).foregroundStyle(Color.attention) }
            HStack {
                if let selected {
                    Toggle("Attach product name & notes (\(selected.notes.count))", isOn: $chat.includeNotes)
                }
                if !chat.conversation.exchanges.isEmpty { Toggle("Include up to 4 previous turns", isOn: $chat.includeHistory) }
                Spacer()
                Text("Chat stays in memory until cleared or quit").foregroundStyle(.secondary)
            }.font(.caption).disabled(chat.pending)
            TextEditor(text: $chat.draft).focused($typing).font(.body).frame(height: 76)
                .overlay(alignment: .topLeading) {
                    if chat.draft.isEmpty {
                        Text("Message \(chat.agent.rawValue)…").foregroundStyle(.secondary)
                            .padding(.horizontal, 5).padding(.top, 1).allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("Message").padding(6).background(.background, in: RoundedRectangle(cornerRadius: 8))
                .disabled(chat.pending)
            HStack {
                if let binary {
                    Label("CLI found · Login unverified", systemImage: "terminal").font(.caption).foregroundStyle(.secondary).help(binary)
                }
                if chat.hasContent && !chat.pending && origin == nil {
                    Text("Use New chat to switch products.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if chat.pending {
                    ProgressView().controlSize(.small)
                    Button("Stop", action: chat.stop)
                } else {
                    Button("Review & send…") {
                        if let binary {
                            let input = chat.conversation.request(chat.draft, context: chat.includeNotes ? selected?.context : nil, history: chat.includeHistory)
                            preview = .init(agent: chat.agent, binary: binary, question: chat.draft, input: input)
                        }
                    }.buttonStyle(CenterButton(primary: true))
                        .disabled(store.isDemo || !control.localChat || !vpn.mayPollServices || binary == nil || chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }.padding(20)
        .task(id: discovery) {
            guard !store.isDemo else { return }
            let found = await Task.detached(priority: .utility) {
                var paths: [LocalAssistant: String] = [:]
                for assistant in LocalAssistant.allCases { paths[assistant] = assistant.executable() }
                return paths
            }.value
            if !Task.isCancelled { binaries = found }
        }
        .sheet(item: $preview) { request in
            VStack(alignment: .leading, spacing: 14) {
                Text("Send to \(request.agent.rawValue)?").font(.title2.bold())
                Text("This is the input sent to the local CLI. The provider may process or store it. Review for sensitive data.")
                ScrollView { Text(request.input).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                HStack {
                    if request.input.utf8.count > 64_000 { Text("Over 64 KB. Shorten text or omit history.").foregroundStyle(Color.attention) }
                    Spacer()
                    Button("Cancel") { preview = nil }.keyboardShortcut(.cancelAction)
                    Button("Send once") { preview = nil; chat.send(request, store: store) }
                        .disabled(!vpn.mayPollServices || !control.localChat || request.input.utf8.count > 64_000)
                }
            }.padding(20).frame(width: 580, height: 460)
        }
    }
}
