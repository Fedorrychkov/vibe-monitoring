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
