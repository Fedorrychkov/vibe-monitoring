import AppKit
import SwiftUI
import VibeMonitoringCore

struct DevelopmentCenter: View {
    @ObservedObject var store: MonitorStore
    @StateObject private var scans = ToolScans()
    enum Page: String, CaseIterable, Sendable {
        case tasks = "Tasks", products = "Products", chat = "Chat", ports = "Localhost", doctor = "Dev Doctor", tools = "MCP & Skills"
    }
    private var page: Page { store.workspace.developmentPage }
    private func icon(_ item: Page) -> String {
        switch item {
        case .tasks: return "wand.and.stars"
        case .products: return "square.stack.3d.up"
        case .chat: return "bubble.left.and.bubble.right"
        case .ports: return "point.3.connected.trianglepath.dotted"
        case .doctor: return "stethoscope"
        case .tools: return "puzzlepiece.extension"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Page.allCases, id: \.self) { item in
                    Button { store.workspace.developmentPage = item } label: {
                        HStack(spacing: 6) {
                            Image(systemName: icon(item))
                            Text(LocalizedStringKey(item.rawValue))
                        }.font(.system(size: 12, weight: page == item ? .semibold : .medium))
                            .fixedSize().padding(.horizontal, 11).frame(height: 32)
                            .foregroundStyle(page == item ? Color.indigo : .secondary)
                            .background(page == item ? Color.indigo.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(page == item ? .isSelected : [])
                }
                Spacer(minLength: 4)
                if store.isDemo {
                    Text("DEMO").font(.caption.monospaced().bold()).foregroundStyle(.secondary)
                        .padding(.horizontal, 9).padding(.vertical, 4).background(.secondary.opacity(0.09), in: Capsule())
                        .help("Sample data. Changes last only until you quit.")
                }
            }.padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
            Divider()
            if page == .tasks { TasksView(store: store, board: store.control.tasks) }
            else if page == .products { ProductsView(store: store, library: store.workspace.library) { store.workspace.developmentPage = .chat } }
            else if page == .chat { LocalChat(store: store, control: store.control, chat: store.control.chat, library: store.workspace.library, vpn: store.vpn) }
            else { ToolBrowser(store: store, page: page, library: store.workspace.library, scans: scans).id(page) }
        }.background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct ToolReport: Sendable {
    struct Entry: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let warning: Bool
    }
    var entries: [Entry] = []
    var ports: [LocalListener] = []
    var issue: String?
    var date: Date?

    mutating func add(_ title: String, _ detail: String, warning: Bool = false) {
        entries.append(Entry(title: title, detail: detail, warning: warning))
    }

    static func sample(_ page: DevelopmentCenter.Page) -> Self {
        var result = Self()
        result.date = Date()
        switch page {
        case .ports:
            let records = "p312\0cnode\0tIPv4\0n127.0.0.1:3000\0\np415\0cbun\0tIPv4\0n*:5173\0\np911\0cpython\0tIPv4\0n127.0.0.1:8080\0"
            result.ports = LocalListener.parse(Data(records.utf8)) { pid in
                "/demo/projects/" + (pid == 312 ? "orbit-api" : pid == 415 ? "billing-core" : "studio-web")
            }
        case .doctor:
            result.add("Node · nvm", "/demo/.nvm/versions/node/v22.13.0/bin/node")
            result.add("TeamClaude · T3", "T3 uses a separate path.", warning: true)
            result.add("Codex", "/demo/.local/bin/codex")
            result.add("Claude Code", "/demo/.local/bin/claude")
        case .tools:
            result.add("Example docs", "Codex · MCP")
            result.add("ElevenLabs", "Codex · MCP")
            result.add("Design review", "Shared · Skill")
            result.add("Release checklist", "Claude · Skill")
        default: break
        }
        return result
    }

    static func scan(_ page: DevelopmentCenter.Page, folders: [String], codex: String) async -> Self {
        var report = Self()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        switch page {
        case .tasks, .products, .chat: break
        case .ports:
            let result = await CommandRunner.run("/usr/sbin/lsof",
                ["-nP", "-a", "-u", String(getuid()), "-iTCP", "-sTCP:LISTEN", "-F0pcnt"], timeout: 5)
            if result.status == 0 {
                report.ports = LocalListener.parse(result.output)
            } else if result.status != 1 || !result.error.isEmpty { report.issue = "Could not read listeners. Try again." }
        case .doctor:
            let nvm = home + "/.nvm/versions/node"
            let versions = ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? [])
                .filter { $0.hasPrefix("v") && LocalTools.nodeVersion($0) != nil && FileManager.default.isExecutableFile(atPath: nvm + "/" + $0 + "/bin/node") }
                .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            let team = TeamClaudeClient.detect()?.executable
            for name in ["node", "codex", "claude", "tcclaude", "gh"] {
                let found = AgentActions.find(name)
                let other = versions.map { nvm + "/" + $0 + "/bin/" + name }.filter { FileManager.default.isExecutableFile(atPath: $0) }
                report.add(name, found ?? "Missing from common app paths", warning: found == nil)
                if !other.isEmpty { report.add(name + " · nvm", other.joined(separator: "\n")) }
                if name == "tcclaude" {
                    report.add("TeamClaude · T3", team.map { $0 + ($0 != found ? "\nT3 uses a separate path." : "") } ?? "No recognized T3 wrapper",
                               warning: team != nil && team != found)
                }
            }
            for path in folders.prefix(80) {
                guard let data = LocalTools.read(path + "/.nvmrc", limit: 128),
                      let wanted = LocalTools.nodeVersion(String(decoding: data, as: UTF8.self)) else { continue }
                let match = versions.first { $0 == "v" + wanted || $0.hasPrefix("v" + wanted + ".") }
                report.add(path + " · Node " + wanted, match.map { "Installed in nvm · " + $0 } ?? "No matching nvm release found", warning: match == nil)
            }
        case .tools:
            let configs = [("Codex", codex + "/config.toml"), ("Claude", home + "/.claude.json"), ("Cursor", home + "/.cursor/mcp.json")]
            for (agent, file) in configs {
                guard let data = LocalTools.read(file) else { continue }
                let names = LocalTools.servers(data, toml: file.hasSuffix(".toml"))
                for name in names { report.add(name, agent + " · MCP") }
            }
            for (agent, folder) in [("Codex", codex + "/skills"), ("Shared", home + "/.agents/skills"), ("Claude", home + "/.claude/skills")] {
                let paths = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                for name in paths.filter(LocalTools.validName).sorted().prefix(200)
                    where FileManager.default.fileExists(atPath: folder + "/" + name + "/SKILL.md") {
                    report.add(name, agent + " · Skill")
                }
            }
        }
        report.date = Date()
        return report
    }
}

/// Retain the last snapshot while this window is open. A slow lsof must
/// neither block another tab nor write its result into that tab.
@MainActor
private final class ToolScans: ObservableObject {
    typealias Page = DevelopmentCenter.Page
    @Published private(set) var reports: [Page: ToolReport] = [:]
    @Published private(set) var running: Set<Page> = []

    func read(_ page: Page, store: MonitorStore) {
        guard !store.isDemo else { reports[page] = .sample(page); return }
        guard running.insert(page).inserted else { return }
        var paths: [String] = []
        if page == .doctor {
            var seen = Set<String>()
            let linked = store.workspace.library.products.flatMap(\.folders)
            let recent = store.projects(store.sections).compactMap(\.path)
            paths = (store.workspace.home.folders.reversed() + linked + recent).filter { seen.insert($0).inserted }
        }
        let codex = NSString(string: store.codexHome).expandingTildeInPath
        Task { [weak self] in
            let snapshot = await ToolReport.scan(page, folders: paths, codex: codex)
            self?.reports[page] = snapshot
            self?.running.remove(page)
        }
    }
}

private struct ToolBrowser: View {
    @ObservedObject var store: MonitorStore
    let page: DevelopmentCenter.Page
    @ObservedObject var library: ProductLibrary
    @ObservedObject var scans: ToolScans
    @State private var query = ""

    var body: some View {
        let report = scans.reports[page] ?? ToolReport()
        let busy = scans.running.contains(page)
        let ports = report.ports.filter { matches("\($0.process) \($0.pid) \($0.port) \($0.directory ?? "")") }
        let entries = report.entries.filter { matches($0.title + " " + $0.detail) }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(LocalizedStringKey(page.rawValue)).font(.title2.bold())
                if let date = report.date { Text(date, style: .time).foregroundStyle(.secondary) }
                Spacer()
                TextField("Filter", text: $query).textFieldStyle(.roundedBorder).frame(width: 170)
                if busy { ProgressView().controlSize(.small) }
                Button("Refresh") { scans.read(page, store: store) }.disabled(busy || store.isDemo)
            }
            Text(LocalizedStringKey(hint)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if let issue = report.issue { Text(issue).foregroundStyle(Color.attention) }
                    else if entries.isEmpty && ports.isEmpty {
                        VStack(spacing: 10) {
                            if report.date == nil {
                                Text("Reading local data…")
                            } else if !query.isEmpty {
                                Text("Nothing matches this filter.")
                                Button("Clear filter") { query = "" }
                            } else {
                                Text(LocalizedStringKey(emptyMessage))
                            }
                        }.frame(maxWidth: .infinity).foregroundStyle(.secondary).padding(.vertical, 30)
                    }
                    ForEach(ports) { port in
                        listener(port)
                    }
                    ForEach(entries) { item in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: item.warning ? "exclamationmark.triangle" : page == .tools ? "puzzlepiece.extension" : "terminal")
                                .foregroundStyle(item.warning ? Color.attention : .indigo).frame(width: 32, height: 32)
                                .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.title).fontWeight(.medium)
                                Text(item.detail).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }.textSelection(.enabled)
                            Spacer()
                            if page == .tools, !library.products.isEmpty {
                                let key = item.detail + " · " + item.title
                                Menu("Save to…") {
                                    ForEach(library.products) { product in
                                        Button {
                                            library.update(product.id) { $0.toggleTool(key) }
                                        } label: {
                                            if product.tools?.contains(key) == true { Label(product.name, systemImage: "checkmark") }
                                            else { Text(product.name) }
                                        }
                                    }
                                }.fixedSize().help("Keep a reference in this product. No configuration changes.")
                            }
                        }.padding(12).cardBackground()
                    }
                }
            }
        }.padding(20)
        .task(id: page) {
            // Skip tabs that were just passed through. No timer or background probes.
            if !store.isDemo { try? await Task.sleep(nanoseconds: 120_000_000) }
            guard !Task.isCancelled else { return }
            scans.read(page, store: store)
        }
    }

    private var emptyMessage: String {
        switch page {
        case .ports: return "No loopback or wildcard TCP listeners found for your user."
        case .doctor: return "No development tools found in the checked paths."
        case .tools: return "No MCP servers or skills found in supported user configurations."
        default: return ""
        }
    }

    private func matches(_ text: String) -> Bool { query.isEmpty || text.localizedCaseInsensitiveContains(query) }
    private var hint: String {
        switch page {
        case .tasks, .products, .chat: return ""
        case .ports: return "Your TCP listeners on loopback or all interfaces. No requests are sent. Only open a port you recognize as a web server."
        case .doctor: return "Common app paths, nvm installs and numeric .nvmrc files in up to 80 folders. No shell or version scripts run."
        case .tools: return "Names from user configs and skill folders. This list can be incomplete. No server starts, credentials or connection checks."
        }
    }

    private func listener(_ item: LocalListener) -> some View {
        let trees = store.worktrees.enabled ? store.worktrees.snapshot.repositories.flatMap(\.worktrees) : []
        let folder = item.project(in: trees.map(\.path) + store.workspace.home.folders)
        let branch = trees.first { $0.path == folder }?.branchTitle
        return HStack(spacing: 14) {
            Text(":\(item.port)").font(.title3.monospacedDigit().bold()).foregroundStyle(.indigo).frame(width: 70)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("\(item.process) · PID \(item.pid)").fontWeight(.medium)
                    if item.wildcard { Text("All interfaces").foregroundStyle(Color.attention) }
                }
                if let folder { Text((folder as NSString).lastPathComponent + (branch.map { " · " + $0 } ?? "")) }
                Text(item.directory ?? "Folder unavailable").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            Menu("Open") {
                ForEach(["http", "https"], id: \.self) { scheme in
                    Button("\(scheme)://\(item.host):\(item.port)") {
                        if let url = URL(string: "\(scheme)://\(item.host):\(item.port)") { NSWorkspace.shared.open(url) }
                    }
                }
                if let path = item.directory {
                    Button("Reveal in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) }
                }
            }.fixedSize().disabled(store.isDemo)
        }.padding(12).cardBackground()
    }
}
