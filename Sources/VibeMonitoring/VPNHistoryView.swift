import AppKit
import SwiftUI
import VibeMonitoringCore

extension VPNStability.Level {
    var title: String {
        switch self {
        case .unknown: return "Checking"
        case .stable: return "Stable"
        case .unstable: return "Unstable"
        case .failing: return "Not responding"
        case .offline: return "No network"
        }
    }
    var color: Color {
        switch self {
        case .unknown: return .secondary
        case .stable: return .green
        case .unstable: return .orange
        case .failing: return .red
        case .offline: return .gray
        }
    }
}

/// Banner for the popover: unstable network, a suggested server, or both.
struct VPNStabilityBanner: View {
    let activeTurns: Int
    @ObservedObject var store: VPNStore

    var body: some View {
        switch store.failover {
        case .warn(let text):
            banner(color: .orange, symbol: "exclamationmark.triangle.fill", title: "Network is unstable", text: text) {
                Button("Dismiss") { store.dismissFailover() }.buttonStyle(.borderless)
            }
        case .suggest(let node, let reason):
            banner(color: .red, symbol: "bolt.horizontal.circle.fill", title: "Server is not responding", text: reason) {
                Button("Switch to \(store.nodeName(node))") { store.confirmFailover(to: node, activeTurns: activeTurns) }
                Button("Dismiss") { store.dismissFailover() }.buttonStyle(.borderless)
            }
        default:
            EmptyView()
        }
    }

    private func banner<Actions: View>(color: Color, symbol: String, title: String, text: String,
                                       @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.caption.bold()).foregroundStyle(color)
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
            HStack { actions() }.font(.caption)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Compact colored strip of check results, newest on the right.
struct VPNHealthStrip: View {
    let events: [VPNHealthEvent]
    let span: TimeInterval
    var now = Date()
    var buckets = 60

    var body: some View {
        let size = span / Double(buckets)
        let start = now.addingTimeInterval(-span)
        HStack(spacing: 1.5) {
            ForEach(0..<buckets, id: \.self) { index in
                let from = start.addingTimeInterval(Double(index) * size)
                let slice = events.filter { $0.time >= from && $0.time < from.addingTimeInterval(size) }
                RoundedRectangle(cornerRadius: 1.5).fill(color(slice)).frame(maxWidth: .infinity).frame(height: 18)
                    .help(from.formatted(date: .omitted, time: .shortened))
            }
        }
    }

    private func color(_ slice: [VPNHealthEvent]) -> Color {
        if slice.contains(where: { $0.kind == .networkLost }) { return .gray }
        let checks = slice.filter { $0.kind == .checkPassed || $0.kind == .checkFailed }
        let failures = slice.filter(\.isFailure).count
        if checks.isEmpty && failures == 0 { return .secondary.opacity(0.15) }
        if failures == 0 { return .green.opacity(0.75) }
        return failures * 2 >= max(checks.count, 1) ? .red.opacity(0.8) : .orange.opacity(0.8)
    }
}

struct VPNHistoryView: View {
    var activeTurns: Int = 0
    @ObservedObject var store: VPNStore
    @State private var span: TimeInterval = 3_600
    @State private var server: String?
    @State private var problemsOnly = false

    private var now: Date { store.history.events.last.map { max($0.time, Date()) } ?? Date() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            summary
            Toggle(isOn: $store.autoSwitch) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Switch servers automatically on failures")
                    Text("After 3 failed checks in a row, moves to the fastest recently healthy server in the same group. Manual routes stay pinned. At most once per 5 minutes and 3 times per 30 minutes, then only suggests. Never switches when the Mac itself has no network.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VPNStabilityBanner(activeTurns: activeTurns, store: store)
            HStack {
                Picker("Period", selection: $span) {
                    Text("1 hour").tag(3_600.0)
                    Text("6 hours").tag(21_600.0)
                    Text("24 hours").tag(86_400.0)
                    Text("7 days").tag(604_800.0)
                }.pickerStyle(.segmented).frame(width: 300)
                Spacer()
                Picker("Server", selection: $server) {
                    Text("All servers").tag(String?.none)
                    ForEach(servers, id: \.self) { Text(store.nodeName($0)).tag(String?.some($0)) }
                }.frame(width: 220)
            }
            VPNHealthStrip(events: filtered(problems: false), span: span, now: now)
            HStack {
                Text(now.addingTimeInterval(-span).formatted(date: span > 86_400 ? .abbreviated : .omitted, time: .shortened))
                Spacer()
                Text("now")
            }.font(.caption2).foregroundStyle(.secondary)
            HStack {
                Toggle("Problems and switches only", isOn: $problemsOnly).toggleStyle(.checkbox).font(.caption)
                Spacer()
                Button("Clear history") { store.clearHistory() }.buttonStyle(.borderless).font(.caption)
            }
            List(filtered(problems: problemsOnly).reversed().prefix(500)) { event in
                HStack(spacing: 8) {
                    Image(systemName: symbol(event.kind)).foregroundStyle(color(event.kind)).frame(width: 16)
                    Text(event.time.formatted(date: span > 86_400 ? .abbreviated : .omitted, time: .standard))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: span > 86_400 ? 150 : 70, alignment: .leading)
                    Text(describe(event)).font(.caption).lineLimit(1)
                    Spacer()
                    if let ms = event.milliseconds { Text("\(ms) ms").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
            }
            .listStyle(.inset)
            Text("Checks run every 30 seconds through the VPN while protection is on (an HTTPS request to 1.1.1.1, forced through the VPN), and the VPN engine checks its own path every 20 seconds. When traffic stops, the engine restarts in place, then the whole VPN reconnects, then servers switch if allowed. History keeps 7 days on this Mac and contains server names only, never sites.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 620)
    }

    private var summary: some View {
        HStack(alignment: .top, spacing: 12) {
            let level = store.stability?.level ?? .unknown
            Circle().fill(level.color).frame(width: 12, height: 12).padding(.top, 4)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(level.title) · \(store.nodeName(store.stability?.nodeID ?? store.subscription?.selectedID))").font(.headline)
                Text(store.stability?.summary ?? "Checks start when VPN protection is on.").font(.callout).foregroundStyle(.secondary)
                let switches = store.history.since(Date().addingTimeInterval(-86_400)).filter { $0.kind == .autoSwitch }.count
                let problems = store.history.since(Date().addingTimeInterval(-86_400)).filter(\.isFailure).count
                Text("Last 24 hours: \(problems) problem\(problems == 1 ? "" : "s"), \(switches) automatic switch attempt\(switches == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var servers: [String] {
        Array(Set(store.history.events.compactMap(\.nodeID))).sorted { store.nodeName($0) < store.nodeName($1) }
    }

    private func filtered(problems: Bool) -> [VPNHealthEvent] {
        store.history.since(now.addingTimeInterval(-span)).filter { event in
            (server == nil || event.nodeID == server || event.nodeID == nil)
                && (!problems || event.kind != .checkPassed)
        }
    }

    private func describe(_ event: VPNHealthEvent) -> String {
        let server = event.nodeID.map { store.nodeName($0) }
        switch event.kind {
        case .checkPassed: return "Check passed" + (server.map { " · \($0)" } ?? "") + (event.detail.map { " · \($0)" } ?? "")
        case .checkFailed: return "Check failed · \(event.detail ?? "error")" + (server.map { " · \($0)" } ?? "")
        case .tunnelIssue: return "VPN reported: \(event.detail ?? "issue")" + (server.map { " · \($0)" } ?? "")
        case .tunnelRestart: return "VPN engine restarted" + (event.detail.map { " (\($0))" } ?? "")
        case .networkLost: return "Mac lost its network"
        case .networkChanged: return "Network available again"
        case .manualSwitch: return "Switch requested: \(event.detail ?? server ?? "server")"
        case .autoSwitch: return "Automatic switch requested: \(event.detail ?? server ?? "server")"
        case .switchConfirmed: return "Switch confirmed: \(event.detail ?? server ?? "server")"
        case .switchFailed: return "Switch not confirmed" + (server.map { " · \($0)" } ?? "")
        case .reconnect: return "VPN reconnected automatically" + (event.detail.map { " (\($0))" } ?? "")
        }
    }

    private func symbol(_ kind: VPNHealthEvent.Kind) -> String {
        switch kind {
        case .checkPassed: return "checkmark.circle"
        case .checkFailed: return "xmark.circle.fill"
        case .tunnelIssue, .tunnelRestart: return "exclamationmark.arrow.triangle.2.circlepath"
        case .networkLost: return "wifi.slash"
        case .networkChanged: return "wifi"
        case .manualSwitch: return "arrow.left.arrow.right"
        case .autoSwitch: return "bolt.horizontal.circle"
        case .switchConfirmed: return "checkmark.circle"
        case .switchFailed: return "exclamationmark.circle"
        case .reconnect: return "arrow.clockwise.circle"
        }
    }

    private func color(_ kind: VPNHealthEvent.Kind) -> Color {
        switch kind {
        case .checkPassed: return .green
        case .checkFailed: return .red
        case .tunnelIssue, .tunnelRestart: return .orange
        case .networkLost, .networkChanged: return .gray
        case .manualSwitch, .autoSwitch: return .accentColor
        case .switchConfirmed: return .green
        case .switchFailed: return .red
        case .reconnect: return .orange
        }
    }
}

extension DemoPreview {
    static func writeRouting(to path: String) throws {
        let monitor = MonitorStore(demo: true, startPolling: false)
        try render(VPNRoutingView(store: monitor.vpn), size: NSSize(width: 620, height: 1_040), to: path)
    }

    static func writeHistory(to path: String) throws {
        let monitor = MonitorStore(demo: true, startPolling: false)
        try render(VPNHistoryView(store: monitor.vpn), size: NSSize(width: 680, height: 760), to: path)
    }

    static func render<Content: View>(_ view: Content, size: NSSize, to path: String) throws {
        let dark = CommandLine.arguments.contains("--dark")
        let content = view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw NSError(domain: "VibeMonitoring.Preview", code: 2) }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw NSError(domain: "VibeMonitoring.Preview", code: 3) }
        try png.write(to: URL(fileURLWithPath: path))
    }
}
