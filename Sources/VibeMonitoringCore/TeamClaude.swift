import Foundation

/// A snapshot of tcclaude --status. No server, caller, key or raw command output is retained.
public struct TeamClaudeReport: Sendable {
    public struct Meter: Sendable {
        public let percent: Int?
        /// The client reports rounded relative times, not precise dates.
        public let reset: String?
    }

    public struct Account: Sendable {
        public let name: String
        public let current: Bool
        public let hourly: Meter
        public let weekly: Meter
        public let fable: Int?
        public let status: String?
    }

    public let accounts: [Account]
    public let requests: Int
    public let tokens: String
    public let share: Double
    public let observedAt: Date
    public var unflagged: Int { accounts.filter { $0.status == nil }.count }
    public var low: Bool { unflagged <= 2 }
    public func stale(at now: Date = Date()) -> Bool { now.timeIntervalSince(observedAt) >= 150 }

    /// Reject incomplete/changed output rather than showing a partial pool as exhausted.
    public init?(output: Data, now: Date = Date()) {
        guard output.count <= 512 * 1024, let text = String(data: output, encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 2, lines.count <= 502, lines[0].contains(" → "), let footer = lines.last else { return nil }
        if footer == "over 7d you used nothing from the pool" {
            requests = 0; tokens = "0"; share = 0
        } else {
            let pattern = #"^over 7d you used ([0-9]+) requests, ([0-9]+(?:\.[0-9]+)?[kMG]?) tokens — ([0-9]+(?:\.[0-9]+)?)% of the pool$"#
            guard let parts = Self.match(pattern, footer), let count = Int(parts[1]),
                  let fraction = Double(parts[3]), (0...100).contains(fraction) else { return nil }
            requests = count; tokens = parts[2]; share = fraction
        }
        let rows = lines.dropFirst().dropLast()
        let parsed = rows.compactMap(Self.account)
        guard parsed.count == rows.count else { return nil }
        accounts = parsed
        observedAt = now
    }

    private static func match(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let result = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<result.numberOfRanges).map { i in
            Range(result.range(at: i), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private static func account(_ line: String) -> Account? {
        let pattern = #"^(▶| ) (.+?) +5h +(-|[0-9]{1,3}%)(?: +(↻(?:now|[0-9]+[mhd])))? +7d +(-|[0-9]{1,3}%)(?: +(↻(?:now|[0-9]+[mhd])))?(?: +fable +([0-9]{1,3}%))?(?: +[0-9]+ resets?(?: [0-9]+[mhd] left)?(?:, not usable yet)?)?(?: +(.*))?$"#
        guard line.utf8.count < 2048, let fields = match(pattern, line) else { return nil }
        func percent(_ value: String) -> Int? { Int(value.dropLast()) }
        func meter(_ i: Int) -> Meter {
            Meter(percent: percent(fields[i]), reset: fields[i+1].isEmpty ? nil : fields[i+1])
        }
        let note = fields[8].trimmingCharacters(in: .whitespaces)
        return Account(name: String(fields[2].trimmingCharacters(in: .whitespaces).prefix(100)),
                       current: fields[1] == "▶", hourly: meter(3), weekly: meter(5), fable: percent(fields[7]),
                       status: note.isEmpty ? nil : String(note.prefix(80)))
    }
}

/// Read T3's configured provider and native thread IDs only. Never open its secrets directory.
public struct TeamClaudeClient: Sendable, Equatable {
    public let executable: String
    public let instance: String
    private let database: URL

    private struct Settings: Decodable {
        struct Provider: Decodable {
            struct Config: Decodable { let binaryPath: String? }
            let driver: String?
            let enabled: Bool?
            let config: Config?
        }
        let providerInstances: [String: Provider]
    }

    public static func detect(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self? {
        let directory = home.appendingPathComponent(".t3/userdata")
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("settings.json")),
              let settings = try? JSONDecoder().decode(Settings.self, from: data) else { return nil }
        let matches = settings.providerInstances.filter { _, provider in
            provider.driver == "claudeAgent" && provider.enabled != false &&
                provider.config?.binaryPath?.hasSuffix("/tcclaude") == true
        }
        guard matches.count == 1, let (instance, provider) = matches.first,
              let path = provider.config?.binaryPath, path.hasPrefix("/"), !path.contains(":"),
              !path.contains("\n"), !path.contains("\0") else { return nil }
        let binary = URL(fileURLWithPath: path).standardizedFileURL
        let folder = binary.deletingLastPathComponent().path
        let nvm = home.appendingPathComponent(".nvm/versions/node").path
        let known = ["/opt/homebrew/bin", "/usr/local/bin", home.path + "/.local/bin", home.path + "/.npm-global/bin"]
        let version = binary.deletingLastPathComponent().deletingLastPathComponent()
        let isNVM = version.deletingLastPathComponent().path == nvm && folder == version.path + "/bin"
        guard known.contains(folder) || isNVM,
              binary.resolvingSymlinksInPath().path.hasSuffix("/teamclaude-client/bin/tcclaude.js"),
              FileManager.default.isExecutableFile(atPath: binary.path) else { return nil }
        return Self(executable: binary.path, instance: instance, database: directory.appendingPathComponent("statev2.sqlite"))
    }

    public func sessionIDs() throws -> Set<String> { try sessionMapping().team }

    public struct Mapping: Sendable, Equatable {
        public let team: Set<String>
        public let other: Set<String>

        public func usageSource(for id: String) -> String {
            if team.contains(id) && !other.contains(id) { return "TeamClaude" }
            if other.contains(id) && !team.contains(id) { return "Claude · other T3 provider" }
            return "Claude · provider unknown"
        }
    }

    public func sessionMapping() throws -> Mapping {
        let query = """
        SELECT provider_instance_id, json_extract(payload_json, '$.nativeThreadRef.nativeId')
        FROM orchestration_v2_projection_provider_threads WHERE driver = 'claudeAgent'
        ORDER BY updated_at DESC LIMIT ?
        """
        let ids: [(String?, String?)] = try SQLiteSnapshot.rows(database, query: query, limit: 5001) { row in
            (row.text(0), row.text(1))
        }
        // A truncated mapping could send a team session through the personal client.
        guard ids.count <= 5000 else { throw SQLiteSnapshot.Failure.schema }
        return Mapping(team: Set(ids.compactMap { $0.0 == instance ? $0.1 : nil }),
                       other: Set(ids.compactMap { $0.0 != nil && $0.0 != instance ? $0.1 : nil }))
    }
}
