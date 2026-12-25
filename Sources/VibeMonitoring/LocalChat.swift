import AppKit
import SwiftUI
import VibeMonitoringCore

@MainActor
final class ChatSession: ObservableObject {
    @Published var agent = LocalAssistant.codex
    @Published var productID: UUID?
    @Published var draft = ""
    @Published var includeNotes = false
    @Published var includeHistory = true
    @Published private(set) var issue: String?
    @Published private(set) var conversation = LocalConversation()
    @Published private(set) var pending = false
    private var running: CommandRunner.Request?
    private var cancelled = false

    func clear() {
        guard !pending else { return }
        issue = nil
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

struct LocalChat: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var control: AgentControlStore
    @ObservedObject var chat: ChatSession
    @ObservedObject var library: ProductLibrary
    @ObservedObject var vpn: VPNStore
    @State private var preview: ChatSession.Preview?
    @State private var binary: String?
    @FocusState private var typing: Bool
    private var selected: ProductBook? { library.products.first { $0.id == chat.productID } }
    private var hasContent: Bool { !chat.conversation.exchanges.isEmpty || !chat.draft.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Agent", selection: $chat.agent) {
                    ForEach(LocalAssistant.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.frame(maxWidth: 216).disabled(!chat.conversation.exchanges.isEmpty)
                Picker("Product", selection: $chat.productID) {
                    Text("No product").tag(UUID?.none)
                    ForEach(library.products) { Text($0.name).tag(Optional($0.id)) }
                }.frame(maxWidth: 300).disabled(hasContent)
                Spacer()
                Button("Clear chat") { chat.clear() }
            }.disabled(chat.pending)
            Toggle("Allow new CLI requests until VibeMonitoring quits", isOn: $control.localChat).disabled(store.isDemo)
            Text("Each send starts a new CLI process in an empty folder. Your CLI may contact its provider and use your plan. Chat stays in app memory. To switch agents or products, clear the chat first.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if chat.conversation.exchanges.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 30)).foregroundStyle(.indigo)
                                Text("Start a conversation").font(.title2.bold())
                                Text("Ask about a decision or paste a change for review. No repository is attached.")
                                    .foregroundStyle(.secondary)
                                HStack {
                                    ForEach(["Plan the next step", "Review a change", "Identify open questions"], id: \.self) { prompt in
                                        Button(prompt) { chat.draft = prompt + "\n"; typing = true }.disabled(!chat.draft.isEmpty)
                                    }
                                }
                            }.frame(maxWidth: .infinity).padding(.vertical, 58)
                        }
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
            if let issue = chat.issue { Text(issue).foregroundStyle(Color.attention) }
            if store.isDemo { Text("Preview only · Sending is disabled.").foregroundStyle(.secondary) }
            else if binary == nil { Text("CLI not found in recognized paths. TeamClaude needs its T3 wrapper and Claude Code.").foregroundStyle(Color.attention) }
            else if !vpn.mayPollServices { Text("Sending paused until network access is confirmed.").foregroundStyle(Color.attention) }
            HStack {
                if selected != nil { Toggle("Attach product notes", isOn: $chat.includeNotes) }
                if !chat.conversation.exchanges.isEmpty { Toggle("Include up to 4 previous turns", isOn: $chat.includeHistory) }
                Spacer()
                Button { typing = true } label: { Label("Use macOS Dictation shortcut", systemImage: "mic") }
                    .buttonStyle(.borderless).help("Focus the message here, then press your Mac’s Dictation shortcut.")
            }.font(.caption).disabled(chat.pending)
            TextEditor(text: $chat.draft).focused($typing).font(.body).frame(height: 78).padding(6)
                .background(.background, in: RoundedRectangle(cornerRadius: 8)).disabled(chat.pending)
            HStack {
                if let binary { Text(binary).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle) }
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
                    }.buttonStyle(.borderedProminent)
                        .disabled(!control.localChat || !vpn.mayPollServices || binary == nil || chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }.padding(20)
        .onAppear { if !store.isDemo { binary = chat.agent.executable() } }
        .onChange(of: chat.agent) { _ in binary = chat.agent.executable() }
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
