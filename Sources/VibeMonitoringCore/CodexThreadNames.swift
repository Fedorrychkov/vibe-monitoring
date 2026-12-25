import Foundation

/// Names from `session_index.jsonl` in the Codex home: appended records, the last one per thread wins.
public actor CodexThreadNames {
    private static let tailBytes: UInt64 = 4 << 20
    private struct Version: Equatable { let path: String; let size: UInt64; let modified: Date; let inode: UInt64 }
    private var version: Version?
    private var names: [String: String] = [:]

    private struct Record: Decodable { let id: String; let thread_name: String? }

    public init() {}

    /// Reads the file only when it changed. A missing or unreadable file means no names, not an issue.
    public func read(home: URL) -> [String: String] {
        let url = home.appendingPathComponent("session_index.jsonl")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else {
            version = nil
            names = [:]
            return names
        }
        let next = Version(path: url.path, size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
                           modified: attributes[.modificationDate] as? Date ?? .distantPast,
                           inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
        guard next != version else { return names }
        // Never reuse another home's titles after a failed read or a truncated index.
        names = [:]
        version = nil
        guard next.size > 0 else { version = next; return [:] }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [:] }
        defer { try? handle.close() }
        let start = next.size > Self.tailBytes ? next.size - Self.tailBytes : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.read(upToCount: Int(Self.tailBytes)) else { return [:] }
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        var result: [String: String] = [:]
        let decoder = JSONDecoder()
        for line in lines {
            guard let record = try? decoder.decode(Record.self, from: Data(line)) else { continue }
            result[record.id] = SessionTitle.clean(record.thread_name)
        }
        version = next
        names = result
        return result
    }
}
