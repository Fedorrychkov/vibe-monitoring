import Foundation
import CryptoKit

/// Reads Xray's info log. Verified against the pinned core (26.11.9) with sniffing and `routeOnly`:
/// `[Info] [1433598289] app/dispatcher: taking detour [direct] for [tcp:www.example.com:443]`
public enum VPNTrafficLog {
    public static func parse(_ line: Substring) -> (domain: String, route: VPNRoute)? {
        guard let detour = line.range(of: "taking detour [") else { return nil }
        let rest = line[detour.upperBound...]
        guard let tagEnd = rest.firstIndex(of: "]"), let target = rest.range(of: "for [")?.upperBound,
              let targetEnd = rest[target...].firstIndex(of: "]") else { return nil }
        let route: VPNRoute
        switch rest[..<tagEnd] {
        case "proxy": route = .vpn
        case "direct": route = .direct
        default: return nil
        }
        // "tcp:www.example.com:443" → host; unsniffed connections carry an IP and are skipped.
        var address = rest[target..<targetEnd]
        if let colon = address.firstIndex(of: ":") { address = address[address.index(after: colon)...] }
        if let colon = address.lastIndex(of: ":") { address = address[..<colon] }
        let host = String(address)
        guard VPNRoutingNetwork.address(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))) == nil,
              let domain = try? VPNRoutingDomain.normalize(host) else { return nil }
        return (domain, route)
    }
}

/// Recent connections kept in the provider's memory only. Never written to disk.
public struct VPNTrafficBuffer: Sendable {
    public static let capacity = 2_000
    private var events: [(sequence: Int, event: VPNTrafficEvent)] = []
    private var last: [String: Date] = [:]
    public private(set) var sequence = 0

    public init() {}

    public mutating func record(domain: String, route: VPNRoute, at time: Date = Date()) {
        // Browsers open many parallel connections; one event per domain and route every few seconds is enough.
        let key = route.rawValue + domain
        if let previous = last[key], time.timeIntervalSince(previous) < 5 { return }
        last[key] = time
        sequence += 1
        events.append((sequence, VPNTrafficEvent(time: time, domain: domain, route: route)))
        if events.count > Self.capacity { events.removeFirst(events.count - Self.capacity) }
        if last.count > Self.capacity * 2 { last = last.filter { time.timeIntervalSince($0.value) < 5 } }
    }

    public func reply(after cursor: Int, limit: Int = 1_000) -> VPNTrafficReply {
        // A cursor from an older provider process starts over.
        let start = cursor > sequence ? 0 : cursor
        let fresh = events.filter { $0.sequence > start }.prefix(limit)
        return VPNTrafficReply(cursor: fresh.last?.sequence ?? sequence, events: fresh.map(\.event))
    }

    public mutating func clear() { events = []; last = [:] }
}

public struct VPNTrafficReply: Codable, Sendable {
    public var cursor: Int
    public var events: [VPNTrafficEvent]
    public init(cursor: Int, events: [VPNTrafficEvent]) { self.cursor = cursor; self.events = events }
}

/// Split-routing settings stored in the tunnel configuration and sent to a running provider.
public struct VPNRoutingUpdate: Codable, Equatable, Sendable {
    public var rules: VPNRoutingRules
    /// Read site names from connections to suggest related domains. Only meaningful with direct routes.
    public var observeTraffic: Bool

    public init(rules: VPNRoutingRules, observeTraffic: Bool) { self.rules = rules; self.observeTraffic = observeTraffic }

    public var observes: Bool { observeTraffic && !rules.isFullTunnel }

    public var fingerprint: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try! encoder.encode(self)).map { String(format: "%02x", $0) }.joined()
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }

    public static func decode(_ data: Data) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: data)
        return Self(rules: try VPNRoutingRules.decode(value.rules.encoded()), observeTraffic: value.observeTraffic)
    }
}

/// App → provider messages besides the legacy `status` text and `VPNServerChange` JSON.
public struct VPNProviderCommand: Codable, Sendable {
    public var routing: VPNRoutingUpdate?
    public var trafficAfter: Int?
    /// Ask the provider to re-resolve its server over DNS-over-HTTPS; replies `VPNServerAddresses`.
    public var resolveServer: Bool?

    public static func routing(_ update: VPNRoutingUpdate) -> Self { Self(routing: update, trafficAfter: nil, resolveServer: nil) }
    public static func traffic(after cursor: Int) -> Self { Self(routing: nil, trafficAfter: cursor, resolveServer: nil) }
    public static let resolve = Self(routing: nil, trafficAfter: nil, resolveServer: true)

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }

    /// nil for anything that is not exactly one command, so server-change messages keep their own decoder.
    public static func decode(_ data: Data) -> Self? {
        guard data.count <= 600 * 1024, let value = try? JSONDecoder().decode(Self.self, from: data),
              [value.routing != nil, value.trafficAfter != nil, value.resolveServer == true].filter({ $0 }).count == 1,
              value.resolveServer == nil || value.resolveServer == true else { return nil }
        if let routing = value.routing { return (try? VPNRoutingUpdate.decode(routing.encoded())).map(Self.routing) }
        return value
    }
}

public struct VPNServerAddresses: Codable, Equatable, Sendable {
    public var addresses: [String]
    public init(addresses: [String]) { self.addresses = addresses }
}
