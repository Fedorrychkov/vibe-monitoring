import Foundation

/// A public reference chosen by the user. Never derive a URL from a journal,
/// Claude gateway, shell environment or credential file.
public enum AgentEndpoint: String, CaseIterable, Identifiable, Sendable {
    case chatGPT = "chatgpt.com"
    case openAI = "api.openai.com"
    case claude = "api.anthropic.com"
    case cursor = "api2.cursor.sh"
    case gemini = "generativelanguage.googleapis.com"

    public var id: String { rawValue }
    public var probeURL: String {
        switch self {
        case .openAI, .claude: return "https://\(rawValue)/v1/models"
        case .gemini: return "https://\(rawValue)/v1beta/models"
        case .chatGPT, .cursor: return "https://\(rawValue)/"
        }
    }
    public var title: String {
        switch self {
        case .chatGPT: return "Codex · ChatGPT"
        case .openAI: return "OpenAI API"
        case .claude: return "Claude API"
        case .cursor: return "Grok Build (Cursor)"
        case .gemini: return "Gemini API"
        }
    }

    public static func suggested(for agent: AgentKind) -> Self? {
        switch agent {
        case .codex: return .chatGPT
        case .claude: return .claude
        case .cursor: return .cursor
        case .gemini: return .gemini
        case .qwen, .opencode, .cline: return nil
        }
    }

    public var statusHost: String {
        switch self {
        case .chatGPT, .openAI: return "status.openai.com"
        case .claude: return "status.claude.com"
        case .cursor: return "status.x.ai"
        case .gemini: return "status.cloud.google.com"
        }
    }

    var components: [String] {
        switch self {
        case .chatGPT: return ["Codex API", "Codex in ChatGPT Desktop", "CLI"]
        case .openAI: return ["Responses"]
        case .claude: return ["Claude Code", "Claude API (api.anthropic.com)"]
        case .cursor, .gemini: return []
        }
    }

    public var automaticStatus: Bool { !components.isEmpty }
}

public enum ProviderSignal: Equatable, Sendable {
    case operational, disrupted(String), maintenance(String), unknown, manual

    static func parse(_ data: Data, endpoint: AgentEndpoint) -> Self {
        struct Feed: Decodable {
            struct Component: Decodable { let name, status: String }
            let components: [Component]
        }
        guard endpoint.automaticStatus else { return .manual }
        guard let feed = try? JSONDecoder().decode(Feed.self, from: data) else { return .unknown }
        let matches = feed.components.filter { endpoint.components.contains($0.name) }
        if let outage = matches.first(where: { ["degraded_performance", "partial_outage", "major_outage"].contains($0.status) }) {
            return .disrupted(outage.name)
        }
        if let maintenance = matches.first(where: { $0.status == "under_maintenance" }) {
            return .maintenance(maintenance.name)
        }
        guard Set(matches.map(\.name)) == Set(endpoint.components), matches.allSatisfy({ $0.status == "operational" }) else { return .unknown }
        return .operational
    }
}

public struct AgentProbe: Sendable {
    public let endpoint: AgentEndpoint
    public let checked: Date
    public let dnsResolved: Bool
    public let dnsMilliseconds: Int
    public let http: VPNConnectivityResult
    public let provider: ProviderSignal

    public enum HTTPOutcome: Sendable {
        case reached, redirected, restricted, throttled, serverError, otherResponse, noResponse
        public init(status: Int?) {
            switch status ?? 0 {
            case 200...299, 404, 405: self = .reached
            case 300...399: self = .redirected
            case 401, 403, 407, 451: self = .restricted
            case 429: self = .throttled
            case 500...599: self = .serverError
            case 400...499: self = .otherResponse
            default: self = .noResponse
            }
        }
    }

    public static func run(_ endpoint: AgentEndpoint) async throws -> Self {
        try Task.checkCancellation()
        async let dns = lookup(endpoint.rawValue)
        async let http = VPNConnectivityCheck.checkHTTPS(endpoint.title, url: endpoint.probeURL)
        async let provider = status(endpoint)
        let (resolved, response, signal) = await (dns, http, provider)
        try Task.checkCancellation()
        return Self(endpoint: endpoint, checked: Date(), dnsResolved: resolved.0, dnsMilliseconds: resolved.1,
                    http: response, provider: signal)
    }

    private static func lookup(_ host: String) async -> (Bool, Int) {
        let start = ProcessInfo.processInfo.systemUptime
        let result = try? await VPNEndpointResolver.resolve(host)
        return (result?.isEmpty == false, Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
    }

    static func status(_ endpoint: AgentEndpoint, configuration: URLSessionConfiguration = .ephemeral) async -> ProviderSignal {
        guard endpoint.automaticStatus else { return .manual }
        let url = URL(string: "https://\(endpoint.statusHost)/api/v2/summary.json")!
        let session = VPNConnectivityCheck.probeSession(configuration, metrics: ProbeMetrics())
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return .unknown }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 256 * 1024, !Task.isCancelled else { return .unknown }
                data.append(byte)
            }
            return ProviderSignal.parse(data, endpoint: endpoint)
        } catch { return .unknown }
    }

    public static func demo() -> Self {
        Self(endpoint: .chatGPT, checked: Date(), dnsResolved: true, dnsMilliseconds: 19,
             http: VPNConnectivityResult(id: "Demo", passed: false, milliseconds: 6000, status: nil,
                                         detail: "Timeout · last observed phase: TLS handshake"),
             provider: .operational)
    }
}

/// A limit report is a dated observation. Expired windows cannot prove current exhaustion.
public enum DiagnosticQuota: Equatable, Sendable {
    case unknown, stale, reset, reported(used: Double, label: String, reset: Date?)

    public static func evaluate(_ report: AgentLimitReport?, at now: Date) -> Self {
        guard let report, let observed = report.observedAt, !report.windows.isEmpty else { return .unknown }
        guard (0...900).contains(now.timeIntervalSince(observed)) else { return .stale }
        let valid = report.windows.filter { $0.usedPercent.isFinite && $0.usedPercent >= 0 }
        guard !valid.isEmpty else { return .unknown }
        let current = valid.filter { ($0.resetsAt ?? .distantFuture) > now }
        guard let window = current.max(by: { $0.usedPercent < $1.usedPercent }) else { return .reset }
        return .reported(used: window.usedPercent, label: window.title, reset: window.resetsAt)
    }
}
