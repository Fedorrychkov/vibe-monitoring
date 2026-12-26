import SwiftUI
import Speech
import CoreImage.CIFilterBuiltins
import VibeMonitoringCore

struct TelegramPreferences: View {
    @ObservedObject var bot: TelegramStore
    @ObservedObject var control: AgentControlStore
    let folders: [String]
    @State private var token = ""
    @State private var voiceIssue: String?
    @State private var removing = false
    @State private var choosing = false
    @State private var selected = Set<String>()
    @State private var pairAllStatuses = true
    @State private var search = ""
    @State private var pairingImage: NSImage?

    private func setting<T>(_ key: WritableKeyPath<TelegramStore.Settings, T>) -> Binding<T> {
        Binding(get: { bot.settings[keyPath: key] }, set: { bot.change(key, $0) })
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    Image(systemName: "paperplane.circle.fill").font(.largeTitle).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        if bot.paired {
                            Text(verbatim: "@\(bot.settings.bot)  ·  ID \(bot.settings.owner)").fontWeight(.semibold)
                        } else { Text("Personal Telegram bot").fontWeight(.semibold) }
                        Text(LocalizedStringKey(bot.status)).foregroundStyle(.secondary).font(.caption)
                    }
                    Spacer()
                    if bot.paired { Toggle("Listen", isOn: setting(\.enabled)).toggleStyle(.switch) }
                }
                if bot.paired {
                    HStack {
                        Button("Send menu") { bot.test() }.disabled(!bot.settings.enabled)
                        if let date = bot.lastContact { Text(date, style: .time).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Unlink…", role: .destructive) { removing = true }
                    }
                    Text("In the chat, use /projects to switch, /live to follow progress and /results for finished work.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else { setup }
                Text("Use a dedicated bot. Telegram stores bot chats in the cloud. The Mac must be awake with VibeMonitoring running.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if bot.paired {
                projects
                Section("Access from this chat") {
                    Toggle("Notify on completion or when needed", isOn: setting(\.alerts))
                    Toggle("Show assistant text, task goals and reviews on request", isOn: setting(\.details))
                    if bot.settings.details {
                        Toggle("Allow diff previews in Telegram (may expose source code)", isOn: setting(\.patches))
                    }
                    Toggle("Reply to existing Codex threads", isOn: setting(\.replies))
                    if bot.settings.replies {
                        Text("Messages use the thread’s existing permissions and may change real files.").font(.caption).foregroundStyle(Color.attention)
                        if !control.codexMessages { Text("Also enable Codex messages in Agents.").font(.caption) }
                    }
                    Toggle("Start, stop and continue isolated tasks", isOn: setting(\.manage))
                    if bot.settings.manage {
                        Text("Authorize each agent in Tasks first. Agents can send code to their provider and use your plan.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Save finished changes to a local branch", isOn: setting(\.branch))
                    Text("Each action needs confirmation in Telegram. Apply changes and approve permissions on the Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Voice messages") {
                    Toggle("Transcribe voice on this Mac", isOn: setting(\.voice))
                    if bot.settings.voice {
                        Text("Say “show progress” or dictate a draft.")
                            .font(.caption).foregroundStyle(.secondary)
                        Picker("Language", selection: setting(\.language)) {
                            Text(verbatim: "Русский").tag("ru-RU")
                            Text(verbatim: "English").tag("en-US")
                        }
                        Text("Send up to 55 seconds. Check or replace the draft before confirming. Audio is deleted locally after recognition.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let voiceIssue { Text(LocalizedStringKey(voiceIssue)).font(.caption).foregroundStyle(Color.attention) }
                        Button("Check speech access") {
                            SFSpeechRecognizer.requestAuthorization { _ in
                                Task { @MainActor in voiceIssue = TelegramVoice.availability(bot.settings.language) }
                            }
                        }
                    }
                }.task(id: bot.settings.voice ? bot.settings.language : "") {
                    if bot.settings.voice { voiceIssue = TelegramVoice.availability(bot.settings.language) }
                }
            }
        }
        .task(id: bot.link) { pairingImage = bot.link.flatMap(qr) }
        .confirmationDialog("Unlink this Telegram account and remove its token?", isPresented: $removing, titleVisibility: .visible) {
            Button("Unlink", role: .destructive) { bot.unlink() }
        }
    }

    @ViewBuilder private var setup: some View {
        if bot.connecting {
            if let user = bot.candidate {
                Text("Verify this account before allowing access").font(.headline)
                Text(verbatim: "\(user.username.map { "@" + $0 } ?? "Telegram")  ·  ID \(user.id)").textSelection(.enabled)
                statusScope($pairAllStatuses)
                Button("Allow this account") { bot.approve(allStatuses: pairAllStatuses) }.buttonStyle(.borderedProminent)
            } else if let url = bot.link {
                HStack(spacing: 16) {
                    if let image = pairingImage {
                        Image(nsImage: image).interpolation(.none).resizable().frame(width: 142, height: 142)
                            .padding(12).background(Color.white).accessibilityHidden(true)
                    }
                    Link("Open bot and press Start", destination: url)
                }
                Text("Use this QR code or link within 5 minutes. A plain /start cannot pair your account. Confirm here to receive the menu.")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: url.absoluteString).font(.caption).textSelection(.enabled)
            }
            Button("Cancel") { bot.cancel() }
        } else {
            Link("1. Create a bot with /newbot in @BotFather", destination: URL(string: "https://t.me/BotFather")!)
            HStack {
                SecureField("2. Paste bot token", text: $token)
                Button("Connect") { bot.connect(token); token = "" }.disabled(token.isEmpty)
            }
            Text("3. Press Start in Telegram, then confirm your account here. The token stays in Keychain.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func qr(_ link: URL) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.absoluteString.utf8)
        guard let output = filter.outputImage, let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }

    @ViewBuilder private func statusScope(_ enabled: Binding<Bool>) -> some View {
        Toggle("Show status for all projects, including new ones", isOn: enabled)
        Text("Share project names, agents and progress. Only selected folders allow details or actions.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var projects: some View {
        Section("Shared projects") {
            statusScope(Binding(get: { bot.settings.showsAllStatuses },
                                set: { bot.change(\.allStatuses, $0) }))
            HStack {
                Text("Selected folders · \(bot.settings.folders.count)").fontWeight(.medium)
                Spacer()
                Button("Choose projects…") {
                    selected = bot.settings.folders
                    search = ""
                    choosing = true
                }
                .popover(isPresented: $choosing) { projectPicker }
            }
            Text("Use Send menu or /status to see the updated list in Telegram.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var projectPicker: some View {
        let paths = Set(folders).union(bot.settings.folders).sorted()
        return VStack(alignment: .leading, spacing: 10) {
            Text("Selected folders · \(selected.count)").font(.headline)
            Text("The permissions below apply to these folders.").font(.caption).foregroundStyle(.secondary)
            TextField("Search", text: $search)
            List(paths.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { path in
                Toggle(isOn: Binding(get: { selected.contains(path) }, set: { enabled in
                    if enabled { selected.insert(path) } else { selected.remove(path) }
                })) { Text(verbatim: path).lineLimit(1).truncationMode(.middle).help(path) }
            }
            HStack {
                Spacer()
                Button("Cancel") { choosing = false }.keyboardShortcut(.cancelAction)
                Button("Done") {
                    if selected != bot.settings.folders { bot.change(\.folders, selected) }
                    choosing = false
                }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 440, height: 340).padding()
    }
}
