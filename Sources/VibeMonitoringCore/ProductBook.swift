import Foundation

/// User-authored context only. A journal entry or agent reply never becomes a decision by itself.
public struct ProductBook: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var folders: [String] = []
    public var notes: [Note] = []
    public var pipeline: ProductPipeline?
    public var tools: [String]?

    public mutating func toggleTool(_ name: String) {
        var next = tools ?? []
        if next.contains(name) { next.removeAll { $0 == name } }
        else { next.append(name) }
        tools = next.sorted()
    }
    public init(name: String) { id = UUID(); self.name = name }

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case requirement = "Requirement", decision = "Decision", question = "Open question", idea = "Hypothesis"
    }
    public struct Note: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let kind: Kind
        public let text: String
        public let source: String
        public let created: Date
        public init(kind: Kind, text: String, source: String) {
            self.kind = kind
            self.text = text
            self.source = source
            created = Date()
            id = UUID()
        }
    }

    /// The scanner already accounts for linked worktrees in the main repository.
    public func roots(in snapshot: WorktreeSnapshot?) -> Set<String> {
        let locations = ProjectLocations(snapshot)
        return Set(folders.map { locations.resolve($0).path })
    }

    public var context: String {
        (["Product: \(name)"] + notes.reversed().map { "[\($0.kind.rawValue)] \($0.text) (source: \($0.source))" }).joined(separator: "\n")
    }
}

/// Resolve a picker selection before saving. Only an explicit target groups
/// multiple folders into one product. Reopening an existing path is idempotent.
public struct ProductFolderImport {
    public let products: [ProductBook]
    public let selected: UUID
    public let added: Int

    public init?(_ paths: [String], in products: [ProductBook], target: UUID? = nil) {
        var next = products
        var first: UUID?
        var count = 0
        guard !paths.isEmpty else { return nil }
        for path in paths {
            guard path.hasPrefix("/"), path != "/", !path.utf8.contains(0) else { return nil }
            if let target {
                guard let index = next.firstIndex(where: { $0.id == target }) else { return nil }
                first = target
                if !next[index].folders.contains(path) {
                    next[index].folders.append(path)
                    count += 1
                }
            } else if let match = next.first(where: { $0.folders.contains(path) }) {
                first = first ?? match.id
            } else {
                let base = String((path as NSString).lastPathComponent.prefix(80))
                var name = base
                var suffix = 2
                while next.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                    let end = " (\(suffix))"
                    name = String(base.prefix(80 - end.count)) + end
                    suffix += 1
                }
                var product = ProductBook(name: name)
                product.folders = [path]
                next.append(product)
                first = first ?? product.id
                count += 1
            }
        }
        guard let first else { return nil }
        self.products = next
        selected = first
        added = count
    }
}
