import Foundation

public struct LocalListener: Identifiable, Sendable {
    public let pid: Int32
    public let process: String
    public let port: UInt16
    public let host: String
    public let wildcard: Bool
    public let directory: String?
    public var id: String { "\(pid)/\(host)/\(port)" }

    public func project(in folders: [String]) -> String? {
        guard let directory else { return nil }
        return folders.filter { $0 == directory || directory.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }

    /// lsof -F0pcnt. Fields are NUL terminated, sets separated by newlines.
    /// Only construct local links, never use a hostname supplied by a process.
    public static func parse(_ data: Data, cwd: ((Int32) -> String?)? = nil) -> [Self] {
        var pid: Int32?, process = "", family = ""
        var result: [String: Self] = [:]
        for field in data.split(separator: 0) {
            let item = String(decoding: field.drop(while: { $0 == 10 }), as: UTF8.self)
            let value = String(item.dropFirst())
            switch item.first {
            case "p": pid = Int32(value); process = ""; family = ""
            case "c": process = String(value.prefix(80)).components(separatedBy: .controlCharacters).joined()
            case "t": family = value
            case "n":
                guard let pid, pid > 0, let separator = value.lastIndex(of: ":"),
                      let port = UInt16(value[value.index(after: separator)...]), port > 0 else { continue }
                let address = String(value[..<separator])
                let wildcard = ["*", "0.0.0.0", "[::]"].contains(address)
                guard wildcard || address == "127.0.0.1" || address == "[::1]" else { continue }
                let ipv6 = address.hasPrefix("[") || (address == "*" && family == "IPv6")
                let listener = Self(pid: pid, process: process, port: port, host: ipv6 ? "[::1]" : "127.0.0.1",
                                    wildcard: wildcard, directory: (cwd ?? ProcessSampler.directory)(pid))
                if result[listener.id]?.wildcard != true { result[listener.id] = listener }
            default: break
            }
        }
        return result.values.sorted { ($0.port, $0.id) < ($1.port, $1.id) }
    }
}

public enum LocalTools {
    public static func read(_ path: String, limit: Int = 2_000_000) -> Data? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    public static func nodeVersion(_ text: String) -> String? {
        let version = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.range(of: #"^v?[0-9]{1,3}(\.[0-9]{1,3}){0,2}$"#, options: .regularExpression) != nil else { return nil }
        return version.hasPrefix("v") ? String(version.dropFirst()) : version
    }

    public static func validName(_ name: String) -> Bool {
        name.range(of: #"^[a-zA-Z0-9_-][a-zA-Z0-9_.-]{0,79}$"#, options: .regularExpression) != nil
    }

    public static func servers(_ data: Data, toml: Bool) -> [String] {
        if toml {
            let names = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line -> String? in
                let header = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
                let prefix = "[mcp_servers."
                guard header.hasPrefix(prefix), header.hasSuffix("]") else { return nil }
                let key = header.dropFirst(prefix.count).dropLast()
                if let quote = key.first, (quote == "\"" || quote == "'"), key.last == quote {
                    return String(key.dropFirst().dropLast())
                }
                return key.contains(".") ? nil : String(key)
            }
            return Set(names.filter(validName)).sorted()
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = object["mcpServers"] as? [String: Any] else { return [] }
        return servers.keys.filter(validName).sorted()
    }
}
