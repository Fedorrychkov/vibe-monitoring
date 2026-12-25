import AppKit
import SwiftUI
import VibeMonitoringCore

extension VPNProtectionState {
    var title: String {
        switch self {
        case .unavailable: return "VPN not configured"
        case .off: return "Protection off"
        case .connecting: return "VPN connecting"
        case .connected: return "VPN active"
        case .blocked: return "VPN recovering · traffic blocked"
        case .unverified: return "Protection not confirmed"
        }
    }

    var symbol: String {
        switch self {
        case .unavailable, .off: return "shield.slash"
        case .connecting: return "shield.lefthalf.filled"
        case .connected: return "checkmark.shield.fill"
        case .blocked: return "lock.shield.fill"
        case .unverified: return "exclamationmark.shield.fill"
        }
    }

    var nsColor: NSColor {
        switch self {
        case .unavailable, .off: return .secondaryLabelColor
        case .connecting: return .systemOrange
        case .connected: return .systemGreen
        case .blocked, .unverified: return .systemRed
        }
    }
}

extension VPNStore {
    /// Shown even when the VPN block is hidden: protection was requested and is not in place, or its server fails.
    var needsAttention: Bool {
        switch failover {
        case .warn, .suggest: return true
        default: break
        }
        return [.blocked, .unverified].contains(state) || networkLock.disabledOutsideApp
            || (requested || networkLock.wantsLock) && (issue ?? networkLock.issue) != nil
    }
}

enum VPNMenuIcon {
    @MainActor private static var cache: [VPNProtectionState: NSImage] = [:]

    /// One image per state, so an unchanged state does not make the status item draw a new image.
    @MainActor static func image(_ state: VPNProtectionState) -> NSImage {
        if let image = cache[state] { return image }
        let image = make(state)
        cache[state] = image
        return image
    }

    static func make(_ state: VPNProtectionState) -> NSImage {
        let icon = NSImage(size: NSSize(width: 34, height: 18), flipped: false) { _ in
            let pulse = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.systemPurple]))
            let colors: [NSColor] = [.connected, .blocked, .unverified].contains(state) ? [.white, state.nsColor] : [state.nsColor]
            let shield = NSImage(systemSymbolName: state.symbol, accessibilityDescription: state.title)?
                .withSymbolConfiguration(.init(paletteColors: colors))
            pulse?.draw(in: NSRect(x: 0, y: 1, width: 16, height: 16))
            shield?.draw(in: NSRect(x: 19, y: 1, width: 15, height: 16))
            return true
        }
        icon.isTemplate = false
        icon.accessibilityDescription = state.title
        return icon
    }
}

struct VPNView: View {
    @ObservedObject var store: VPNStore
    var showsSettings = true
    var activeTurns = 0
    @AppStorage("protectionExpanded") private var expanded = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { expanded.toggle() } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: store.state.symbol).foregroundStyle(Color(nsColor: store.state.nsColor))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LocalizedStringKey(store.statusTitle)).font(.system(size: 12, weight: .semibold))
                        if let value = store.subscription, let node = value.selected {
                            HStack(spacing: 5) {
                                Text(node.name).lineLimit(1)
                                Text(value.routeLabel(node)).fontWeight(.medium).layoutPriority(1)
                            }.font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text(LocalizedStringKey(store.subscription == nil ? "Import a subscription in Settings." : "Choose a server below."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if store.busy { ProgressView().controlSize(.small) }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Protection details")
            VPNStabilityBanner(activeTurns: activeTurns, store: store)
            // Expanded controls already show it.
            if !expanded, let issue = store.issue ?? store.networkLock.issue {
                Text(issue).font(.caption).foregroundStyle(Color.attention).lineLimit(2)
            }
            if let first = store.suggestions.first {
                Button {
                    NSApp.activate(ignoringOtherApps: true); openWindow(id: "vpn-routing")
                } label: {
                    Label("\(first.site) loads \(first.candidates.count) more domain\(first.candidates.count == 1 ? "" : "s") \(first.siteRoute == .direct ? "through VPN" : "directly") · review",
                          systemImage: "sparkles")
                        .font(.caption).foregroundStyle(.purple).lineLimit(1)
                }.buttonStyle(.plain)
            }
            if expanded {
                Divider()
                VPNQuickControls(store: store, activeTurns: activeTurns)
                VPNRoutingSummary(store: store)
                VPNServerList(store: store, activeTurns: activeTurns)
                VPNDiagnosticsView(store: store)
                VPNCheckLinks()
                if showsSettings {
                    Button("Subscription settings…") { SettingsTab.vpn.open(openWindow) }
                        .buttonStyle(.borderless).font(.caption)
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.13)))
    }
}

private struct VPNRoutingSummary: View {
    @ObservedObject var store: VPNStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                let direct = store.routing.active.filter { $0.route != store.routing.defaultRoute }.count
                Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary)
                Text(store.routing.defaultRoute == .vpn
                     ? (direct == 0 ? "Everything through VPN" : "Through VPN except \(direct) rule\(direct == 1 ? "" : "s")")
                     : "Only \(direct) rule\(direct == 1 ? "" : "s") through VPN")
                    .font(.caption)
                Spacer()
                Button("Routing…") { NSApp.activate(ignoringOtherApps: true); openWindow(id: "vpn-routing") }
                    .buttonStyle(.borderless).font(.caption)
            }
            HStack(spacing: 8) {
                let level = store.stability?.level ?? .unknown
                Circle().fill(level.color).frame(width: 7, height: 7)
                Text(LocalizedStringKey(level.title)).font(.caption)
                VPNHealthStrip(events: Array(store.history.since(Date().addingTimeInterval(-3_600))), span: 3_600, buckets: 30)
                    .frame(maxWidth: 140).scaleEffect(y: 0.6)
                Spacer()
                Button("History…") { NSApp.activate(ignoringOtherApps: true); openWindow(id: "vpn-history") }
                    .buttonStyle(.borderless).font(.caption)
            }
        }
    }
}

private struct VPNQuickControls: View {
    @ObservedObject var store: VPNStore
    var activeTurns: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("After restart, macOS manages the saved filter. Protected mode retries this VPN. Locked pause waits for you. Happ is not managed here. Early boot, crash and leak protection remain unverified.")
                .font(.caption2).foregroundStyle(Color.attention)
            if !store.installed || !store.networkLock.installed {
                VStack(spacing: 10) {
                    component("VPN", build: store.registeredBuild, ready: store.installed, available: store.engineAvailable) {
                        VPNActionConfirmation.perform("Update VPN component", activeTurns: activeTurns) { store.install() }
                    }
                    Divider()
                    component("Network Lock", build: store.networkLock.registeredBuild, ready: store.networkLock.installed,
                              available: store.networkLock.ready) {
                        VPNActionConfirmation.perform("Update network lock component",
                            warning: store.networkLock.wantsLock ? "macOS restarts the filter during replacement. Close sensitive apps first." : nil,
                            activeTurns: activeTurns) { store.networkLock.install() }
                    }
                }.padding(10).background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            }
            HStack {
                if !store.requested || store.state == .blocked || store.state == .unverified {
                    Button(LocalizedStringKey(store.requested ? "Retry VPN + lock" : "Connect VPN + lock")) {
                        VPNActionConfirmation.perform("Connect VPN + lock", activeTurns: activeTurns) { store.enable() }
                    }.disabled(!store.installed || !store.networkLock.installed || store.subscription?.selected == nil)
                }
                if store.requested, [.connected, .connecting].contains(store.state) {
                    Button("Reconnect") { store.reconnectTunnel(reason: "manual", manual: true) }
                        .help("Restart the VPN tunnel. The network stays locked while it reconnects.")
                }
                Button("Pause · lock network") {
                    VPNActionConfirmation.perform("Pause and lock network", activeTurns: activeTurns) { store.pause() }
                }.disabled(!store.networkLock.installed || store.networkLock.locked)
            }.disabled(store.busy || store.networkLock.busy)
            Button("Allow direct Internet…") {
                VPNActionConfirmation.perform("Allow direct Internet", direct: true, activeTurns: activeTurns) { store.allowDirect() }
            }.disabled(store.busy || store.networkLock.busy || !store.networkLock.ready)
            Button("Open macOS network settings…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension")!)
            }.buttonStyle(.borderless).font(.caption)
            Text(LocalizedStringKey(store.networkLock.confirmed && (store.networkLock.locked || store.state == .blocked)
                 ? "Network Lock acknowledged. Connect VPN or explicitly allow direct Internet. Closing this window keeps the saved lock."
                 : "Pausing VPN keeps the lock. If protection is not confirmed, Internet access is not verified. To use Happ or another VPN, first choose Allow direct Internet and wait for confirmation; this removes our VPN profile and disables our filter."))
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if store.networkLock.disabledOutsideApp {
                Text("VibeMonitoring Network Lock was disabled or removed outside the app while the lock was requested. Direct traffic is not blocked. Retry VPN + lock to re-enable it, or allow direct Internet to make this explicit.")
                    .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let issue = store.issue { problem(issue) }
            if let issue = store.networkLock.issue, issue != store.issue { problem(issue) }
        }
    }

    private func problem(_ message: String) -> some View {
        Text(message).font(.caption).foregroundStyle(Color.attention).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    private func component(_ name: String, build: String?, ready: Bool, available: Bool, action: @escaping () -> Void) -> some View {
        let target = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return HStack {
            Text(LocalizedStringKey(name)).fontWeight(.medium)
            Spacer()
            if ready {
                Label("Build \(target)", systemImage: "checkmark.circle.fill").foregroundStyle(Color.good)
            } else {
                Text(build.map { "Build \($0) → \(target)" } ?? "Build \(target)").foregroundStyle(.secondary)
                Button(LocalizedStringKey(build == nil ? "Install…" : "Update…"), action: action)
                    .disabled(!available || store.busy || store.networkLock.busy)
                    .accessibilityLabel("Install or update " + name)
            }
        }.font(.caption)
    }
}

private enum ServerFilter: String, CaseIterable {
    case all = "All", ordinary = "Ordinary", restricted = "БС", manual = "Manual"

    func includes(_ group: VPNRouteGroup?) -> Bool {
        switch self {
        case .all: return true
        case .ordinary: return group == .ordinary
        case .restricted: return group == .restricted
        case .manual: return group == nil
        }
    }
}

private extension VPNSubscription {
    func routeLabel(_ node: VPNNode) -> String {
        switch automaticGroup(for: node.id) {
        case .ordinary: return ServerFilter.ordinary.rawValue
        case .restricted: return ServerFilter.restricted.rawValue
        case nil: return isTCPOnly(node.id) ? "Manual · TCP only" : "Manual"
        }
    }
}

private struct VPNServerList: View {
    @ObservedObject var store: VPNStore
    var activeTurns: Int
    @State private var filter = ServerFilter.all

    var body: some View {
        if let subscription = store.subscription {
            let nodes = subscription.nodes.filter { subscription.groups == nil || filter.includes(subscription.automaticGroup(for: $0.id)) }
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Toggle("Auto Switch", isOn: $store.autoSwitch).toggleStyle(.checkbox)
                    Spacer()
                    Button(LocalizedStringKey(store.probingServers ? "Measuring…" : "Measure TCP")) { store.probeServers() }
                        .buttonStyle(.borderless).disabled(store.probingServers || store.busy)
                }.font(.caption)
                if subscription.groups == nil {
                    Text("No verified Happ groups. Manual selection only. Refresh the subscription in Settings to retry.")
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if let selected = subscription.selected {
                    Text(subscription.automaticGroup(for: selected.id) == nil
                         ? "Manual server selected. Auto Switch is paused."
                         : "Backups stay in the selected server’s group · \(subscription.routeLabel(selected))")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text("Select a server to choose its group.").font(.caption2).foregroundStyle(.secondary)
                }
                if subscription.groups != nil {
                    Picker("Show servers", selection: $filter) {
                        ForEach(ServerFilter.allCases, id: \.self) { item in
                            let count = subscription.nodes.filter { item.includes(subscription.automaticGroup(for: $0.id)) }.count
                            Text("\(item.rawValue) \(count)").tag(item)
                        }
                    }.labelsHidden().pickerStyle(.segmented).controlSize(.small)
                }
                if nodes.isEmpty {
                    Text("No servers in this group.").font(.caption).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(nodes) { node in
                                row(node, in: subscription)
                            }
                        }
                    }.frame(height: CGFloat(min(nodes.count, 5)) * 30)
                }
                if let time = store.serverResultsAt {
                    Text("Measured \(time.formatted(date: .omitted, time: .standard)) via the connection used at that time.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Text("TCP measures connection readiness only. A VPN can respond locally. This check cannot verify login or UDP support. Switching may interrupt connections.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.onChange(of: subscription.importedAt) { _ in filter = .all }
        }
    }

    private func row(_ node: VPNNode, in subscription: VPNSubscription) -> some View {
        let tcp = subscription.isTCPOnly(node.id)
        return HStack(spacing: 6) {
            Button {
                guard node.id != subscription.selectedID else { return }
                if store.requested {
                    VPNActionConfirmation.perform("Switch VPN server", activeTurns: activeTurns) { store.select(node.id) }
                } else { store.select(node.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: subscription.selectedID == node.id ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(subscription.selectedID == node.id ? Color.accentColor : .secondary)
                    Text(node.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(subscription.routeLabel(node)).font(.caption2)
                        .foregroundStyle(tcp ? Color.orange : .secondary).layoutPriority(1)
                    if let result = store.serverResults[node.id] {
                        Text(result.reachable ? "\(result.milliseconds) ms" : "Failed")
                            .foregroundStyle(result.reachable ? Color.secondary : .orange)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .disabled(store.networkLock.busy || (store.requested && store.state != .connected))
                .help(node.name)
            Menu {
                Toggle("TCP only · manual selection", isOn: Binding(get: { tcp }, set: { store.setTCPOnly($0, for: node.id) }))
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Options for \(node.name)")
        }.font(.caption).frame(height: 28).disabled(store.busy)
    }
}

struct VPNPreferencesView: View {
    @ObservedObject var store: VPNStore
    var activeTurns = 0
    @State private var subscriptionURL = ""

    var body: some View {
        Section("Protection") {
            Label(store.statusTitle, systemImage: store.state.symbol).foregroundStyle(Color(nsColor: store.state.nsColor))
            VPNQuickControls(store: store, activeTurns: activeTurns)
            VPNServerList(store: store, activeTurns: activeTurns)
            VPNDiagnosticsView(store: store)
            VPNCheckLinks()
        }
        Section("VPN subscription") {
            if let subscription = store.subscription {
                HStack {
                    Text("\(subscription.nodes.count) supported servers").font(.caption)
                    Spacer()
                    Text(URL(string: subscription.sourceURL)?.host ?? "Saved subscription").font(.caption).foregroundStyle(.secondary)
                }
                Button("Refresh subscription") { store.importSubscription(subscription.sourceURL) }
                    .disabled(store.requested || store.busy || !store.engineAvailable)
            }
            SecureField("HTTPS subscription URL", text: $subscriptionURL).textFieldStyle(.roundedBorder)
                .disabled(store.requested || store.busy || !store.engineAvailable)
            Button("Import subscription") {
                store.importSubscription(subscriptionURL)
                subscriptionURL = ""
            }.disabled(store.requested || store.busy || subscriptionURL.isEmpty || !store.engineAvailable)
            Text("Subscriptions and credentials stay in Keychain. Refresh and import use the current network; a paused network lock blocks these requests.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct VPNCheckLinks: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Open external checks").font(.caption.bold())
            HStack {
                Link("Claude · CleanIP", destination: URL(string: "https://cleanip.io/en-US/claude")!)
                Link("Codex · CleanIP", destination: URL(string: "https://cleanip.io/en-US/codex")!)
                Link("Claude · Coffee", destination: URL(string: "https://ip.net.coffee/claude/")!)
            }.font(.caption)
            Text("Third-party checks open in your browser and see its network address. Results do not guarantee absence of leaks or service restrictions.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct VPNDiagnosticsView: View {
    @ObservedObject var store: VPNStore

    var body: some View {
        if let traffic = store.traffic {
            Text("\(traffic.title) · KiB/s / MiB/s · VPN interface traffic")
                .font(.caption).monospacedDigit()
        }
        if let diagnostics = store.providerDiagnostics {
            Text("Since provider start: engine starts \(diagnostics.coreStarts) · path changes \(diagnostics.pathChanges)"
                 + (diagnostics.lastRestart.map { " · last restart: \($0.rawValue)" } ?? ""))
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let counts = store.providerDiagnostics?.packetFlow {
            Text("Packets · system → Xray \(counts.toCore)/\(counts.fromSystem) · Xray → system \(counts.toSystem)/\(counts.fromCore) · dropped \(counts.dropped)")
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Test DNS / HTTPS latency") { store.checkNetwork() }.disabled(store.checkingNetwork)
            if store.checkingNetwork { ProgressView().controlSize(.small) }
        }
        if let report = store.networkReport {
            Text(store.networkReportContext).font(.caption2).foregroundStyle(.secondary)
            ForEach(report.results) { result in
                VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Image(systemName: result.passed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(result.passed ? Color.green : Color.orange)
                    Text(result.id)
                    Spacer()
                    Text(result.passed ? "\(result.milliseconds) ms" : "Failed · \(result.milliseconds) ms")
                    if let status = result.status { Text("HTTP \(status)") }
                }.font(.caption)
                if let detail = result.detail { Text(detail).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            Text("Measured \(report.time.formatted(date: .omitted, time: .standard)). HTTPS timing includes DNS, TCP and TLS; this is not ICMP ping or a leak test.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
