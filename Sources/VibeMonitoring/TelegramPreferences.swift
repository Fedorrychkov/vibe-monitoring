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
                Button("Allow this account") { bot.approve() }.buttonStyle(.borderedProminent)
            } else if let url = bot.link {
                HStack(spacing: 16) {
                    if let image = pairingImage {
                        Image(nsImage: image).interpolation(.none).resizable().frame(width: 142, height: 142)
                            .padding(12).background(Color.white).accessibilityHidden(true)
                    }
                    Link("Open bot and press Start", destination: url)
                }
                Text("Open the link on your phone within 5 minutes. Keep it private.").font(.caption)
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

    private var projects: some View {
        Section("Shared projects") {
            ForEach(bot.settings.folders.sorted(), id: \.self) { path in
                HStack {
                    Text(verbatim: path).lineLimit(1).truncationMode(.middle).help(path)
                    Spacer()
                    Button("Remove") { bot.change(\.folders, bot.settings.folders.subtracting([path])) }
                }
            }
            Button("Choose projects…") { choosing = true }
                .popover(isPresented: $choosing) {
                    VStack {
                        TextField("Search", text: $search)
                        List(folders.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { path in
                            Toggle(isOn: Binding(get: { bot.settings.folders.contains(path) }, set: { enabled in
                                var selected = bot.settings.folders
                                if enabled { selected.insert(path) } else { selected.remove(path) }
                                bot.change(\.folders, selected)
                            })) { Text(verbatim: path).lineLimit(1).truncationMode(.middle).help(path) }
                        }
                        Button("Done") { choosing = false }
                    }.frame(width: 440, height: 300).padding()
                }
            Text("Only selected folders appear in Telegram. Start with /status or send a draft.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
