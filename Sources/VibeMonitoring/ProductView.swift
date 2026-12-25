import SwiftUI
import VibeMonitoringCore

@MainActor
final class ProductLibrary: ObservableObject {
    @Published private(set) var products: [ProductBook] = []
    @Published private(set) var error: String?
    @Published var selected: UUID?
    private let file: URL
    private var locked = false

    init(demo: Bool) {
        file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/VibeMonitoring/Workspace/products.json")
        locked = demo
        guard !demo, FileManager.default.fileExists(atPath: file.path) else { return }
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
                Text("Products").font(.headline)
                HStack {
                    TextField("New product", text: $name).onSubmit(create)
                    Button(action: create) { Image(systemName: "plus") }.disabled(name.isEmpty)
                }.disabled(store.isDemo)
                ScrollView {
                    ForEach(library.products) { product in
                        Button { library.selected = product.id } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(product.name).fontWeight(.medium)
                                Text("\(product.folders.count) folders · \(product.notes.count) notes")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                .background(Color.indigo.opacity(library.selected == product.id ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                if let error = library.error { Text(error).font(.caption).foregroundStyle(Color.attention) }
            }.padding().frame(width: 194)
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
        guard !title.isEmpty, !store.isDemo else { return }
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
    @State private var deleting = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(product.name).font(.title.bold())
                    Spacer()
                    Button("Delete…", role: .destructive) { deleting = true }
                        .confirmationDialog("Delete this product, pipeline history and notes? Project files will stay on disk.", isPresented: $deleting) {
                            Button("Delete product", role: .destructive) {
                                if library.save(library.products.filter { $0.id != product.id }) { library.selected = library.products.first?.id }
                            }
                        }
                }
                folders
                if let tools = product.tools, !tools.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Saved tools").font(.headline)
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
                if !product.folders.isEmpty { usage }
                PipelineView(store: store, library: library, github: store.github, trees: store.worktrees,
                             chat: store.control.chat, product: product, openChat: openChat)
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
                    Text("Saved locally in Application Support. Keep secrets out of notes.")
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
                }.padding(16).cardBackground()
            }.padding(20).frame(maxWidth: 850)
        }.frame(maxWidth: .infinity)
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
                Text("Folders").font(.headline)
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
                    Label(path, systemImage: "folder").lineLimit(1).truncationMode(.middle).help(path)
                    Spacer()
                    Button("Unlink") { library.update(product.id) { $0.folders.removeAll { $0 == path } } }.buttonStyle(.borderless)
                }
            }
        }.padding(16).cardBackground()
    }

    private var usage: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Usage").font(.headline)
                Picker("Period", selection: $store.period) {
                    Text("Today").tag(UsagePeriod.today)
                    Text("7 days").tag(UsagePeriod.week)
                    Text("30 days").tag(UsagePeriod.month)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Button("Refresh") { store.refreshHistory(force: true) }.disabled(store.historyProgress != nil)
            }
            if let progress = store.historyProgress { Text(progress); Button("Cancel", action: store.cancelHistory) }
            if let error = store.historyError { Text(error).foregroundStyle(Color.attention) }
            if let history = store.history {
                let roots = product.roots(in: store.worktrees.enabled ? store.worktrees.snapshot : nil)
                let totals = history.byProject(store.period).filter { roots.contains($0.key.path ?? "") }.map(\.value.total)
                let prices = totals.compactMap(\.usd)
                if totals.isEmpty { Text("No matched responses in this snapshot.") }
                else {
                    Text("\(totals.reduce(0.0) { $0 + Double($1.tokens.total) }.formatted()) tokens").font(.title3.bold())
                    if !prices.isEmpty { Text("API estimate · " + prices.reduce(0, +).formatted(.currency(code: "USD"))) }
                    if history.skipped > 0 { Text("Some journals were skipped. Totals may be incomplete.").foregroundStyle(Color.attention) }
                    if totals.contains(where: { $0.unpriced > 0 }) { Text("Some tokens have no price.").foregroundStyle(Color.attention) }
                }
                Text("Matched local journals · " + history.checked.formatted() + ". Shared repos count once per product.")
                    .foregroundStyle(.secondary).font(.caption)
            } else if store.historyProgress == nil { Text("Refresh to read local usage journals.").foregroundStyle(.secondary) }
        }.padding(16).cardBackground()
    }
}
