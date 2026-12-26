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
    @Published var developmentPage = DevelopmentCenter.Page.tasks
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
        pickFolders(prompt: "Add folders", asSheet: false, message: "Keep these folders on Work even without agent sessions.") { [weak self] in
            self?.pin($0)
        }
    }

    func pin(_ folders: [String]) {
        var next = home.folders
        for path in folders where !next.contains(path) { next.append(path) }
        if next != home.folders { home.folders = next }
    }

    func pickFolders(prompt: String, asSheet: Bool = true, message: String, onPick: @escaping ([String]) -> Void) {
        guard !demo else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        picker.prompt = AppLanguage.current.string(prompt)
        picker.message = AppLanguage.current.string(message)
        NSApp.activate(ignoringOtherApps: true)
        let complete: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            onPick(picker.urls.map { $0.standardizedFileURL.path })
        }
        if asSheet, let window = NSApp.keyWindow {
            picker.beginSheetModal(for: window, completionHandler: complete)
        } else {
            picker.begin(completionHandler: complete)
        }
    }

    func toggleReview(_ identity: String) {
        if home.reviews.contains(identity) { home.reviews.removeAll { $0 == identity } }
        else { home.reviews.insert(identity, at: 0) }
    }
}

extension DashboardTab {
    var icon: String {
        switch self {
        case .work: return "square.grid.2x2"
        case .usage: return "chart.bar"
        case .mac: return "desktopcomputer"
        case .network: return "network"
        }
    }
}

extension WorkScope {
    var tint: Color { self == .waiting ? .attention : self == .working ? .indigo : .good }
    var icon: String { self == .waiting ? "hand.raised.fill" : self == .working ? "bolt.fill" : "tray.fill" }
}

struct WorkspaceSummary: View {
    @ObservedObject var store: MonitorStore
    let sections: SessionSections
    @Binding var scope: WorkScope?
    @Environment(\.openWindow) private var openWindow
    @AppStorage("showProductShortcuts") private var showProducts = false
    @State private var more = false
    private var workspace: WorkspaceStore { store.workspace }

    var body: some View {
        let home = workspace.home
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Workspace").font(.system(size: 14, weight: .semibold))
                Spacer()
                if !store.isDemo {
                    Button(action: workspace.choose) { Image(systemName: "folder.badge.plus") }
                        .help("Add project folder").accessibilityLabel("Add folder")
                }
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "development")
                } label: { Image(systemName: "square.stack.3d.up") }.help("Dev Center").accessibilityLabel("Dev Center")
                NewTaskButton(store: store).buttonStyle(.borderedProminent).tint(.indigo).controlSize(.small)
                Menu {
                    Toggle("Product pipelines", isOn: $showProducts)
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
            TaskStrip(store: store, board: store.control.tasks)
            if home.counts {
                HStack(spacing: 6) {
                    ForEach(WorkScope.allCases, id: \.self) { item in
                        count(item, item.apply(to: sections).all.count)
                    }
                }
            }
            if let scope {
                HStack {
                    Label("Only showing · " + scope.rawValue, systemImage: "line.3.horizontal.decrease.circle")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Show all sessions") { self.scope = nil }
                }
            }
            if showProducts {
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
                    if home.reviews.count > 3 { Button(LocalizedStringKey(more ? "Less" : "Show all")) { more.toggle() } }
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

    private func count(_ item: WorkScope, _ amount: Int) -> some View {
        let active = scope == item
        let color = item.tint
        return Button {
            scope = active ? nil : item
        } label: {
            HStack(spacing: 5) {
                Image(systemName: active ? "xmark.circle.fill" : item.icon)
                Text(LocalizedStringKey(item.rawValue)).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
                Text("\(amount)").font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            .foregroundStyle(amount > 0 || active ? color : .secondary)
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 36)
            .background(color.opacity(active ? 0.18 : 0.08), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(color.opacity(active ? 0.75 : 0)))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(amount == 0 && !active).help(active ? "Show all sessions" : "Filter all projects by \(item.rawValue.lowercased())")
            .accessibilityAddTraits(active ? .isSelected : [])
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
                    else if let next = pipeline.steps.first { Text(LocalizedStringKey(next.kind.rawValue)).foregroundStyle(.secondary) }
                    Text("\(pipeline.results.count)/\(pipeline.results.count + pipeline.steps.count)").monospacedDigit()
                        .help("Accepted steps / total")
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        if library.products.count > 4 { Button(LocalizedStringKey(all ? "Fewer products" : "All products")) { all.toggle() } }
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
