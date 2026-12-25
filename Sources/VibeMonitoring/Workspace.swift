import AppKit
import SwiftUI
import VibeMonitoringCore

@MainActor
final class WorkspaceStore: ObservableObject {
    struct Home: Codable {
        var folders: [String] = []
        var reviews: [String] = []
        var counts = true
        var reminders = true
        var shortcuts = false
    }

    private let demo: Bool
    @Published var developmentPage = DevelopmentCenter.Page.products
    lazy var library = ProductLibrary(demo: demo)
    @Published var home: Home {
        didSet {
            if !demo, let data = try? JSONEncoder().encode(home) {
                UserDefaults.standard.set(data, forKey: "workspaceHome")
            }
        }
    }

    init(demo: Bool) {
        self.demo = demo
        home = !demo ? UserDefaults.standard.data(forKey: "workspaceHome")
            .flatMap { try? JSONDecoder().decode(Home.self, from: $0) } ?? Home() : Home()
    }

    func choose() {
        guard !demo else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        picker.prompt = "Add folders"
        picker.message = "Keep these folders on Work even without agent sessions. Worktree discovery will include them when enabled."
        NSApp.activate(ignoringOtherApps: true)
        picker.begin { [weak self] response in
            guard let self, response == .OK else { return }
            var paths = self.home.folders
            for url in picker.urls {
                let folder = url.standardizedFileURL.path
                if !paths.contains(folder) { paths.append(folder) }
            }
            self.home.folders = paths
        }
    }

    func toggleReview(_ identity: String) {
        if home.reviews.contains(identity) { home.reviews.removeAll { $0 == identity } }
        else { home.reviews.insert(identity, at: 0) }
    }
}

struct WorkspaceSummary: View {
    @ObservedObject var store: MonitorStore
    let sections: SessionSections
    @Environment(\.openWindow) private var openWindow
    @AppStorage("showProductShortcuts") private var showProducts = false
    @State private var more = false
    private var workspace: WorkspaceStore { store.workspace }

    var body: some View {
        let home = workspace.home
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Workspace").font(.headline)
                Spacer()
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "development")
                } label: { Label("Dev Center", systemImage: "hammer") }
                Button(action: workspace.choose) { Label("Add folder", systemImage: "folder.badge.plus") }
                    .disabled(store.isDemo)
                Menu {
                    Toggle("Product pipelines", isOn: $showProducts).disabled(store.isDemo)
                    Toggle("Activity totals", isOn: Binding(get: { workspace.home.counts }, set: { workspace.home.counts = $0 }))
                    Toggle("Saved for review", isOn: Binding(get: { workspace.home.reminders }, set: { workspace.home.reminders = $0 }))
                    Toggle("Folder shortcuts", isOn: Binding(get: { workspace.home.shortcuts }, set: { workspace.home.shortcuts = $0 }))
                    if !home.folders.isEmpty {
                        Menu("Remove shortcut") {
                            ForEach(home.folders, id: \.self) { path in
                                Button(path) { workspace.home.folders.removeAll { $0 == path } }
                            }
                        }
                    }
                } label: { Image(systemName: "slider.horizontal.3") }
                .menuStyle(.borderlessButton).fixedSize().help("Customize Workspace")
            }.buttonStyle(.borderless)
            if home.counts {
                HStack(spacing: 6) {
                    count("Waiting", sections.waiting.count, .attention)
                    count("Working", sections.working.count, .indigo)
                    count("New", sections.newResults.count, .good)
                }
            }
            if showProducts, !store.isDemo {
                ProductShortcuts(workspace: workspace, library: workspace.library)
            }
            if home.shortcuts {
                if home.folders.isEmpty { Text("Add folders to keep them here.").foregroundStyle(.secondary) }
                ForEach(home.folders, id: \.self) { FolderButton(path: $0, workspace: workspace) }
            }
            if home.reminders, !home.reviews.isEmpty {
                Divider()
                HStack {
                    Label("Review later · \(home.reviews.count)", systemImage: "bookmark.fill").fontWeight(.medium)
                    Spacer()
                    if home.reviews.count > 3 { Button(more ? "Less" : "Show all") { more.toggle() } }
                }
                ForEach(Array(home.reviews.prefix(more ? home.reviews.count : 3)), id: \.self) { id in
                    let session = sections.visibleRow(for: id)?.session
                    HStack {
                        Button {
                            store.focusedSession = SessionFocus(identity: id)
                        } label: {
                            Text(session.map { s in
                                s.agent.title + " · " + (store.taskName(of: s) ?? s.projectPath.map { ($0 as NSString).lastPathComponent } ?? "Session")
                            } ?? "Hidden or unavailable · \(id.suffix(6))").lineLimit(1)
                        }.disabled(session == nil)
                        Spacer()
                        Button { workspace.toggleReview(id) } label: { Image(systemName: "checkmark.circle") }
                            .help("Remove reminder without changing the session")
                    }
                }
            }
        }
        .font(.caption).buttonStyle(.borderless).padding(14).cardBackground()
    }

    private func count(_ title: String, _ amount: Int, _ tint: Color) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 2)
            Text("\(amount)").font(.headline.monospacedDigit()).foregroundStyle(amount > 0 ? tint : .secondary)
        }.padding(9).background(tint.opacity(amount > 0 ? 0.1 : 0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct ProductShortcuts: View {
    @ObservedObject var workspace: WorkspaceStore
    @ObservedObject var library: ProductLibrary
    @Environment(\.openWindow) private var openWindow
    @State private var all = false

    var body: some View {
        if library.products.isEmpty {
            Text("Create a product in Dev Center to see its next step here.").foregroundStyle(.secondary)
        }
        ForEach(Array(library.products.prefix(all ? library.products.count : 4))) { product in
            let pipeline = product.pipeline ?? ProductPipeline()
            Button {
                library.selected = product.id
                workspace.developmentPage = .products
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "development")
            } label: {
                HStack {
                    Image(systemName: "square.stack.3d.up")
                    Text(product.name).fontWeight(.medium).lineLimit(1)
                    Spacer()
                    if pipeline.pauseReason != nil { Text("Paused").foregroundStyle(Color.attention) }
                    else if let next = pipeline.steps.first { Text(next.kind.rawValue).foregroundStyle(.secondary) }
                    Text("\(pipeline.results.count)/\(pipeline.results.count + pipeline.steps.count)").monospacedDigit()
                        .help("Accepted steps / total")
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        if library.products.count > 4 { Button(all ? "Fewer products" : "All products") { all.toggle() } }
    }
}

struct FolderLinks: View {
    let project: SessionProject
    @ObservedObject var workspace: WorkspaceStore
    var body: some View {
        ForEach(project.manualFolders, id: \.self) { FolderButton(path: $0, workspace: workspace) }
    }
}

private struct FolderButton: View {
    let path: String
    @ObservedObject var workspace: WorkspaceStore
    var body: some View {
        HStack {
            Button { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) } label: {
                Label(path, systemImage: "folder").lineLimit(1).truncationMode(.middle)
            }.help("Show in Finder")
            Spacer()
            Button { workspace.home.folders.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                .help("Remove shortcut only. Agent sessions and files stay on this Mac.")
        }.buttonStyle(.borderless).font(.caption)
    }
}
