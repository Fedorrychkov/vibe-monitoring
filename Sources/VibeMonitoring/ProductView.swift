import SwiftUI
import VibeMonitoringCore

@MainActor
final class ProductLibrary: ObservableObject {
    @Published private(set) var products: [ProductBook] = []
    @Published private(set) var error: String?
    @Published var selected: UUID?
    private let file: URL
    private var locked = false
    private let demo: Bool

    init(demo: Bool) {
        file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/VibeMonitoring/Workspace/products.json")
        self.demo = demo
        if demo {
            products = Self.samples()
            selected = products.first?.id
            return
        }
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            products = try JSONDecoder().decode([ProductBook].self, from: Data(contentsOf: file))
            selected = products.first?.id
        } catch {
            locked = true
            self.error = "Could not read products.json. Saving disabled to preserve your data."
        }
    }

    @discardableResult
    func save(_ items: [ProductBook]) -> Bool {
        if demo { products = items; return true }
        guard !locked else { return false }
        do {
            let folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(items).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            products = items
            error = nil
            return true
        } catch {
            self.error = "Could not save product data in Application Support."
            return false
        }
    }

    @discardableResult
    func update(_ id: UUID, change: (inout ProductBook) -> Void) -> Bool {
        var next = products
        guard let index = next.firstIndex(where: { $0.id == id }) else { return false }
        change(&next[index])
        return save(next)
    }
}

struct ProductsView: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var library: ProductLibrary
    let openChat: () -> Void
    @State private var name = ""
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading) {
                Text("Products").font(.system(size: 15, weight: .semibold)).padding(.bottom, 6)
                HStack {
                    TextField("New product", text: $name).textFieldStyle(.roundedBorder).onSubmit(create)
                    Button(action: create) { Image(systemName: "plus") }.disabled(name.isEmpty)
                }
                ScrollView {
                    ForEach(library.products) { product in
                        Button { library.selected = product.id } label: {
                            HStack(spacing: 10) {
                                ProductMark(name: product.name, size: 31)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(product.name).fontWeight(.medium).lineLimit(1)
                                    Text(product.folders.count == 1 ? "1 folder" : "\(product.folders.count) folders")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                .background(Color.indigo.opacity(library.selected == product.id ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                if let error = library.error { Text(error).font(.caption).foregroundStyle(Color.attention) }
            }.padding(14).frame(width: 210).background(.secondary.opacity(0.05))
            Divider()
            if let product = library.products.first(where: { $0.id == library.selected }) {
                ProductDetail(store: store, library: library, openChat: openChat, product: product).id(product.id)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "square.stack.3d.up").font(.largeTitle).foregroundStyle(.indigo)
                    Text("One product, several repositories").font(.title2.bold())
                    Text("Give it a name on the left. Link folders, keep decisions and check usage together.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.padding().frame(maxWidth: .infinity)
            }
        }
    }

    private func create() {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        if let match = library.products.first(where: { $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame }) {
            library.selected = match.id
        } else {
            let product = ProductBook(name: String(title.prefix(80)))
            guard library.save(library.products + [product]) else { return }
            library.selected = product.id
        }
        name = ""
    }
}

private struct ProductDetail: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var library: ProductLibrary
    let openChat: () -> Void
    let product: ProductBook
    @State private var kind = ProductBook.Kind.requirement
    @State private var text = ""
    @State private var source = ""
    private var summary: String {
        func count(_ n: Int, _ noun: String) -> String {
            n == 1 ? "1 \(noun)" : "\(n) \(noun)s"
        }
        let folders = count(product.folders.count, "folder")
        let notes = count(product.notes.count, "note")
        let tools = count(product.tools?.count ?? 0, "saved tool")
        return [folders, notes, tools].joined(separator: "  ·  ")
    }
    @State private var deleting = false
    @State private var page = CommandLine.arguments.contains("--render-pipeline-demo") ? "Pipeline" : "Overview"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                ProductMark(name: product.name, size: 45)
                VStack(alignment: .leading, spacing: 3) {
                    Text(product.name).font(.system(size: 23, weight: .bold)).lineLimit(1).help(product.name)
                    Text(summary)
                        .foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                Menu {
                    Button("Delete product…", role: .destructive) { deleting = true }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .confirmationDialog("Delete this product, pipeline history and notes? Project files will stay on disk.", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Delete product", role: .destructive) {
                        if library.save(library.products.filter { $0.id != product.id }) { library.selected = library.products.first?.id }
                    }
                }
            }.padding(.horizontal, 24).padding(.top, 20)
            HStack(spacing: 24) {
                ForEach(["Overview", "Pipeline", "Notes"], id: \.self) { item in
                    Button { page = item } label: {
                        Text(item).fontWeight(item == page ? .semibold : .regular)
                            .foregroundStyle(item == page ? Color.indigo : .secondary)
                            .padding(.vertical, 11).contentShape(Rectangle())
                            .overlay(alignment: .bottom) {
                                if item == page { Capsule().fill(.indigo).frame(height: 2) }
                            }
                    }.buttonStyle(.plain).accessibilityAddTraits(page == item ? .isSelected : [])
                }
                Spacer()
            }.padding(.horizontal, 24).padding(.top, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if page == "Overview" {
                        ProductOverview(product: product) { page = "Pipeline" }
                        if !product.folders.isEmpty { usage }
                        folders
                        tools
                    } else if page == "Pipeline" {
                        PipelineView(store: store, library: library, github: store.github, trees: store.worktrees,
                                     chat: store.control.chat, product: product, openChat: openChat)
                    } else { notes }
                }.padding(.horizontal, 22).padding(.vertical, 18).frame(maxWidth: 930)
            }.id(page).frame(maxWidth: .infinity)
        }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private var tools: some View {
        if let tools = product.tools, !tools.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label("Saved tools", systemImage: "puzzlepiece.extension").font(.headline)
                Text("Local references only. Chat cannot use these tools.").font(.caption).foregroundStyle(.secondary)
                ForEach(tools, id: \.self) { tool in
                    HStack {
                        Text(tool)
                        Spacer()
                        Button("Unlink") { library.update(product.id) { $0.toggleTool(tool) } }
                    }
                }
            }.padding(16).cardBackground()
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Product notes").font(.headline)
                Spacer()
                Picker("Kind", selection: $kind) {
                    ForEach(ProductBook.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
            }
            TextField("What should we remember?", text: $text, axis: .vertical).lineLimit(2...8)
            HStack {
                TextField("Source · person, issue or document", text: $source)
                Button("Save note") { save() }.disabled(!valid)
            }
            Text(store.isDemo ? "Sample notes last until you quit." : "Saved locally in Application Support. Keep secrets out of notes.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(product.notes) { note in
                Divider()
                HStack {
                    Text(note.kind.rawValue).fontWeight(.medium).foregroundStyle(.indigo)
                    Text(note.created, style: .date).foregroundStyle(.secondary)
                    Spacer()
                    Button { library.update(product.id) { $0.notes.removeAll { $0.id == note.id } } }
                        label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
                Text(note.text).textSelection(.enabled)
                Text(note.source).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }.textFieldStyle(.roundedBorder).padding(16).cardBackground()
    }

    private var valid: Bool {
        [text, source].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 8000 }
    }
    private func save() {
        if library.update(product.id, change: { $0.notes.insert(.init(kind: kind, text: text, source: source), at: 0) }) {
            text = ""; source = ""
        }
    }

    private var folders: some View {
        let available = Set(store.workspace.home.folders + store.projects(store.sections).compactMap(\.path)).subtracting(product.folders)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Folders", systemImage: "folder").font(.headline)
                Spacer()
                Menu("Link folder") {
                    ForEach(available.sorted(), id: \.self) { path in
                        Button(path) { library.update(product.id) { $0.folders.append(path) } }
                    }
                }.fixedSize().disabled(available.isEmpty)
            }
            if product.folders.isEmpty { Text("Use Add folder above, then link it here.").foregroundStyle(.secondary) }
            ForEach(product.folders, id: \.self) { path in
                HStack {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary)
                    Text((path as NSString).lastPathComponent).fontWeight(.medium).lineLimit(1)
                    Text((path as NSString).deletingLastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head).help(path)
                    Spacer()
                    Button("Unlink") { library.update(product.id) { $0.folders.removeAll { $0 == path } } }.buttonStyle(.borderless)
                }
            }
        }.padding(16).cardBackground()
    }

    private func metric(_ name: String, _ amount: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).foregroundStyle(.secondary).font(.caption)
            Text(amount).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.65)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var usage: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Usage", systemImage: "chart.bar").font(.headline)
                Picker("Period", selection: $store.period) {
                    Text("Today").tag(UsagePeriod.today)
                    Text("7 days").tag(UsagePeriod.week)
                    Text("30 days").tag(UsagePeriod.month)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Button { store.refreshHistory(force: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).disabled(store.historyProgress != nil || store.isDemo).help("Refresh local usage")
            }
            if let progress = store.historyProgress { Text(progress); Button("Cancel", action: store.cancelHistory) }
            if let error = store.historyError { Text(error).foregroundStyle(Color.attention) }
            if let history = store.isDemo ? UsageHistory.demo() : store.history {
                let roots = product.roots(in: store.worktrees.enabled ? store.worktrees.snapshot : nil)
                let totals = history.byProject(store.period).filter { roots.contains($0.key.path ?? "") }.map(\.value.total)
                let prices = totals.compactMap(\.usd)
                if totals.isEmpty { Text("No matched responses in this snapshot.") }
                else {
                    HStack(spacing: 20) {
                        metric("Tokens", totals.reduce(0.0) { $0 + Double($1.tokens.total) }.formatted(.number.notation(.compactName).locale(Locale(identifier: "en_US"))))
                        Divider()
                        metric("Responses", totals.reduce(0) { $0 + $1.responses }.formatted())
                        Divider()
                        metric("API estimate", prices.isEmpty ? "—" : prices.reduce(0, +).formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))), color: .indigo)
                    }.padding(.vertical, 4)
                    if history.skipped > 0 { Text("Some journals were skipped. Totals may be incomplete.").foregroundStyle(Color.attention) }
                    if totals.contains(where: { $0.unpriced > 0 }) { Text("Some tokens have no price.").foregroundStyle(Color.attention) }
                }
                Text("Matched local journals · " + history.checked.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "en_GB"))) + ". Shared repos count once per product.")
                    .foregroundStyle(.secondary).font(.caption)
            } else if store.historyProgress == nil { Text("Refresh to read local usage journals.").foregroundStyle(.secondary) }
        }.padding(16).cardBackground()
    }
}
