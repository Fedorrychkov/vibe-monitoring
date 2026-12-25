import SwiftUI
import VibeMonitoringCore

@MainActor
final class ProductLibrary: ObservableObject {
    @Published private(set) var products: [ProductBook] = []
    @Published private(set) var error: String?
    @Published var selected: UUID? {
        didSet { if oldValue != selected { folderNotice = nil; page = "Overview" } }
    }
    @Published var existingReview = false
    @Published var folderNotice: String?
    @Published var page = CommandLine.arguments.contains("--render-pipeline-demo") ? "Pipeline" : "Overview"
    var drafts: [UUID: String] = [:]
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

    func chooseFolders(in workspace: WorkspaceStore, for product: ProductBook? = nil) {
        let target = product?.id
        let message = product.map { "Link the selected folders to “\($0.name)” and keep them on Work." }
            ?? "Create one product per folder and keep it on Work. Existing links open their product."
        workspace.pickFolders(prompt: target == nil ? "Create or open" : "Add folders", message: message) { [weak self] paths in
            guard self?.add(paths, to: target) == true else { return }
            workspace.pin(paths)
        }
    }

    @discardableResult
    func add(_ paths: [String], to target: UUID? = nil) -> Bool {
        guard !locked else { return false }
        folderNotice = nil
        guard let change = ProductFolderImport(paths, in: products, target: target) else {
            error = "Choose a project folder and an available product."
            return false
        }
        guard change.added == 0 || save(change.products) else { return false }
        error = nil
        selected = change.selected
        if change.added == 0 { folderNotice = "Already linked. No duplicate was created." }
        else if target == nil { folderNotice = change.added == 1 ? "Created product from folder." : "Created \(change.added) products." }
        else { folderNotice = change.added == 1 ? "Added one folder." : "Added \(change.added) folders." }
        return true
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
    @Environment(\.locale) private var locale
    @ObservedObject var store: MonitorStore
    @ObservedObject var library: ProductLibrary
    let openChat: () -> Void
    @State private var name = ""
    @State private var creating = false
    private var workFolders: [String] {
        var seen = Set<String>()
        return (store.workspace.home.folders.reversed() + store.projects(store.sections).compactMap(\.path))
            .filter { $0.hasPrefix("/") && seen.insert($0).inserted }
    }

    private var newFromFolder: some View {
        Button { library.chooseFolders(in: store.workspace) } label: {
            Label("New from folder…", systemImage: "folder.badge.plus")
        }
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading) {
                HStack {
                    Text("Products").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Menu {
                        if !store.isDemo { newFromFolder }
                        Button("New empty product…") { name = ""; creating = true }
                    } label: { Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(Color.indigo) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("New product")
                }
                .alert("New product", isPresented: $creating) {
                    TextField("Product name", text: $name)
                    Button("Cancel", role: .cancel) {}
                    Button("Create", action: create).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } message: { Text("You can link one or more project folders after creating it.") }
                if !store.isDemo, !library.products.isEmpty {
                    let paths = workFolders
                    Menu {
                        ForEach(paths, id: \.self) { path in Button(path) { library.add([path]) } }
                    } label: { Label("Open from Work", systemImage: "square.grid.2x2") }
                    .menuStyle(.borderlessButton).disabled(paths.isEmpty).padding(.vertical, 6)
                }
                Divider().padding(.vertical, 4)
                ScrollView {
                    ForEach(library.products) { product in
                        Button { library.selected = product.id } label: {
                            HStack(spacing: 10) {
                                ProductMark(name: product.name, size: 31)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(product.name).fontWeight(.medium).lineLimit(1)
                                    Group {
                                        if let step = product.pipeline?.steps.first {
                                            Text(locale.interfaceLanguage.string("Next · ") + locale.interfaceLanguage.string(step.kind.rawValue))
                                        } else { Text("Folders: \(product.folders.count)") }
                                    }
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
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        Label("Start with a project folder", systemImage: "folder.badge.plus").font(.title2.bold())
                        Text("Choose a folder to create a product. Add more repositories to it later, or use + to start with a name.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if !store.isDemo { newFromFolder.buttonStyle(.borderedProminent).tint(.indigo) }
                        let paths = workFolders
                        if !paths.isEmpty {
                            Divider()
                            Text("From Work").font(.headline)
                            ForEach(paths, id: \.self) { path in
                                Button { library.add([path]) } label: {
                                    HStack {
                                        Image(systemName: "folder").foregroundStyle(.indigo)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text((path as NSString).lastPathComponent).fontWeight(.medium)
                                            Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                        }
                                        Spacer()
                                        Text("Create product").foregroundStyle(.indigo)
                                    }.padding(12).cardBackground().contentShape(Rectangle())
                                }.buttonStyle(.plain).help(path)
                            }
                        }
                    }.frame(maxWidth: 620, alignment: .leading).padding(28)
                }.frame(maxWidth: .infinity)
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
    @Environment(\.locale) private var locale
    @ObservedObject var store: MonitorStore
    @ObservedObject var library: ProductLibrary
    let openChat: () -> Void
    let product: ProductBook
    @State private var kind = ProductBook.Kind.requirement
    @State private var deletingNote: UUID?
    @State private var editingNote: UUID?
    @State private var text = ""
    @State private var source = ""
    private var summary: String {
        func count(_ n: Int, _ noun: String) -> String {
            n == 1 ? "1 \(noun)" : "\(n) \(noun)s"
        }
        if locale.interfaceLanguage == .russian {
            return AppLanguage.russian.format("Folders: %lld · Notes: %lld · Tools: %lld", product.folders.count, product.notes.count, product.tools?.count ?? 0)
        }
        let folders = count(product.folders.count, "folder")
        let notes = count(product.notes.count, "note")
        let tools = count(product.tools?.count ?? 0, "saved tool")
        return [folders, notes, tools].joined(separator: "  ·  ")
    }
    @State private var deleting = false
    private var page: String {
        get { library.page }
        nonmutating set { library.folderNotice = nil; library.page = newValue }
    }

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
                ProductChatButton(chat: store.control.chat, product: product, openChat: openChat).buttonStyle(CenterButton())
                if !store.isDemo {
                    Button { library.chooseFolders(in: store.workspace, for: product) } label: {
                        Label("Add folder…", systemImage: "folder.badge.plus")
                    }.buttonStyle(CenterButton()).help("Link folders to " + product.name)
                }
                Menu {
                    if store.control.tasks.owner == product.id || store.control.tasks.exists(product.id) {
                        Button("Open task before deleting product") { library.existingReview = false; page = "Harness" }
                    } else {
                        Button("Delete product…", role: .destructive) { deleting = true }
                    }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .confirmationDialog("Delete this product, pipeline history and notes? Project files will stay on disk.", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Delete product", role: .destructive) {
                        if library.save(library.products.filter { $0.id != product.id }) { library.selected = library.products.first?.id }
                    }
                }
            }.padding(.horizontal, 24).padding(.top, 20)
            HStack(spacing: 24) {
                ForEach(["Overview", "Pipeline", "Harness", "Notes"], id: \.self) { item in
                    Button { page = item } label: {
                        Text(LocalizedStringKey(item)).fontWeight(item == page ? .semibold : .regular)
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
            if let notice = library.folderNotice {
                HStack {
                    Label(notice, systemImage: "checkmark.circle").foregroundStyle(Color.good)
                    Spacer()
                    if page != "Overview" { Button("View folders") { page = "Overview" } }
                    Button { library.folderNotice = nil } label: { Image(systemName: "xmark") }.accessibilityLabel("Dismiss")
                }.font(.caption).buttonStyle(.borderless).padding(.horizontal, 24).padding(.top, 10)
                    .task(id: notice) {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        if !Task.isCancelled, library.folderNotice == notice { library.folderNotice = nil }
                    }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if page == "Overview" {
                        ProductOverview(product: product) { page = "Pipeline" }
                        folders
                        if !product.folders.isEmpty { usage }
                        tools
                    } else if page == "Pipeline" {
                        PipelineView(store: store, library: library, github: store.github, trees: store.worktrees,
                                     chat: store.control.chat, product: product, openChat: openChat)
                    } else if page == "Harness" {
                        Picker("Harness mode", selection: $library.existingReview) {
                            Text("Code task").tag(false)
                            Text("Review existing changes").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 380)
                        if library.existingReview {
                            HarnessView(store: store, library: library, session: store.control.harness,
                                        control: store.control, vpn: store.vpn, product: product)
                        } else {
                            TaskWorkspace(store: store, library: library, session: store.control.tasks,
                                          control: store.control, vpn: store.vpn, product: product)
                        }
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

    private var noteExample: String {
        switch kind {
        case .requirement: return "All projects stay visible when the New filter has no matches."
        case .decision: return "We will filter tasks separately from project navigation."
        case .question: return "Should a project with no active sessions stay pinned?"
        case .idea: return "Showing a reset action may reduce confusion when filters hide results."
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Label(LocalizedStringKey(editingNote == nil ? "Keep project context" : "Edit note"), systemImage: "note.text").font(.headline)
                Text("Turn a note into a pipeline step, or attach your notes in Chat. Notes stay on this Mac until you choose to share them.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker("Kind", selection: $kind) {
                    ForEach(ProductBook.Kind.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                Text("Example · " + noteExample).font(.callout).foregroundStyle(.indigo).fixedSize(horizontal: false, vertical: true)
                TextField("Write a note", text: $text, axis: .vertical)
                    .lineLimit(2...8).textFieldStyle(.plain).padding(10).background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    TextField("Source · name, issue or document", text: $source).textFieldStyle(.roundedBorder)
                    if editingNote != nil { Button("Cancel") { resetNote() }.buttonStyle(CenterButton()) }
                    Button(LocalizedStringKey(editingNote == nil ? "Save note" : "Update"), action: save).buttonStyle(CenterButton(primary: true)).disabled(!valid)
                }
                Text("Both fields are required. Keep secrets out of notes.").font(.caption).foregroundStyle(.secondary)
            }.padding(18).cardBackground()
            ForEach(product.notes) { note in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(LocalizedStringKey(note.kind.rawValue)).fontWeight(.semibold).foregroundStyle(.indigo)
                        Text(note.created.formatted(.dateTime.day().month().year().locale(locale))).foregroundStyle(.secondary)
                        Spacer()
                        Button("Add as step") {
                            var flow = product.pipeline ?? ProductPipeline()
                            let step = ProductPipeline.Step(kind: note.kind == .requirement ? .manual : .plan, instruction: note.text)
                            if flow.steps.isEmpty {
                                guard flow.configure(.init(String(note.text.prefix(70)), [step]), starting: true) else { return }
                            } else {
                                flow.add(step)
                            }
                            if library.update(product.id, change: { $0.pipeline = flow }) { page = "Pipeline" }
                        }.buttonStyle(CenterButton())
                        Button { editingNote = note.id; kind = note.kind; text = note.text; source = note.source }
                            label: { Image(systemName: "pencil") }.buttonStyle(.borderless)
                            .disabled(editingNote != nil || !text.isEmpty || !source.isEmpty).help("Edit note")
                        Button { deletingNote = note.id } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Delete note")
                    }
                    Text(note.text).textSelection(.enabled)
                    Text(note.source).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }.padding(16).cardBackground()
            }
        }
        .confirmationDialog("Delete this note?", isPresented: Binding(get: { deletingNote != nil }, set: { if !$0 { deletingNote = nil } }),
                            titleVisibility: .visible, presenting: deletingNote) { id in
            Button("Delete note", role: .destructive) {
                if library.update(product.id, change: { $0.notes.removeAll { $0.id == id } }), editingNote == id { resetNote() }
            }
        }
    }

    private func resetNote() { editingNote = nil; text = ""; source = "" }

    private var valid: Bool {
        [text, source].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 8000 }
    }
    private func save() {
        let note = ProductBook.Note(kind: kind, text: text, source: source)
        if library.update(product.id, change: { book in
            if let editingNote, let index = book.notes.firstIndex(where: { $0.id == editingNote }) { book.notes[index] = note }
            else { book.notes.insert(note, at: 0) }
        }) { resetNote() }
    }

    private var folders: some View {
        let available = Set(store.workspace.home.folders + store.projects(store.sections).compactMap(\.path)).subtracting(product.folders)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Folders", systemImage: "folder").font(.headline)
                Spacer()
                Menu("Link from Work") {
                    ForEach(available.sorted(), id: \.self) { path in
                        Button(path) { library.add([path], to: product.id) }
                    }
                }.fixedSize().disabled(available.isEmpty)
            }
            if product.folders.isEmpty { Text("Choose Add folder above or link a project from Work.").foregroundStyle(.secondary) }
            ForEach(product.folders, id: \.self) { path in
                HStack {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary)
                    Text((path as NSString).lastPathComponent).fontWeight(.medium).lineLimit(1)
                    Text((path as NSString).deletingLastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head).help(path)
                    Spacer()
                    Button("Unlink") { library.folderNotice = nil; library.update(product.id) { $0.folders.removeAll { $0 == path } } }.buttonStyle(.borderless)
                        .disabled(store.control.tasks.owner == product.id && store.control.tasks.busy)
                }
            }
        }.padding(16).cardBackground()
    }

    private func metric(_ name: LocalizedStringKey, _ amount: String, color: Color = .primary) -> some View {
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
                        metric("Tokens", totals.reduce(0.0) { $0 + Double($1.tokens.total) }.formatted(.number.notation(.compactName).locale(locale)))
                        Divider()
                        metric("Responses", totals.reduce(0) { $0 + $1.responses }.formatted())
                        Divider()
                        metric("API estimate", prices.isEmpty ? "—" : prices.reduce(0, +).formatted(.currency(code: "USD").locale(locale)), color: .indigo)
                    }.padding(.vertical, 4)
                    if history.skipped > 0 { Text("Some journals were skipped. Totals may be incomplete.").foregroundStyle(Color.attention) }
                    if totals.contains(where: { $0.unpriced > 0 }) { Text("Some tokens have no price.").foregroundStyle(Color.attention) }
                }
                Text("Matched local journals · \(history.checked.formatted(.dateTime.day().month().hour().minute().locale(locale))). Shared repos count once per product.")
                    .foregroundStyle(.secondary).font(.caption)
            } else if store.historyProgress == nil { Text("Refresh to read local usage journals.").foregroundStyle(.secondary) }
        }.padding(16).cardBackground()
    }
}
