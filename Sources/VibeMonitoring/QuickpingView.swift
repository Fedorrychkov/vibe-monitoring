import SwiftUI
import VibeMonitoringCore

struct QuickpingView: View {
    @ObservedObject var store: QuickpingStore
    let layout: DashboardLayoutStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        BlockCard(block: .quickping, symbol: "server.rack", title: "Quickping", layout: layout,
                  problem: !store.stale && store.snapshot?.services.contains { $0.status == "down" } == true) {
            if let snapshot = store.snapshot {
                Image(systemName: store.stale ? "clock.badge.exclamationmark" : "circle.fill")
                    .font(.system(size: 7)).foregroundStyle(summaryColor(snapshot))
                Text(summary(snapshot))
            } else {
                Text(store.hasAccess ? (store.issue == nil ? "Waiting for a report" : "Unavailable") : "Not connected")
            }
        } content: {
            if store.paused { Text("Updates paused until network access is confirmed.").font(.caption).foregroundStyle(.secondary) }
            if let snapshot = store.snapshot {
                ForEach(snapshot.services) { service in
                    HStack(alignment: .top) {
                        Circle().fill(serviceColor(service)).frame(width: 6, height: 6).padding(.top, 5)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(service.name).font(.caption).lineLimit(2)
                            Text(serviceStatus(service)).font(.caption2).foregroundStyle(.secondary)
                            if !service.openIncidents.isEmpty {
                                Text("\(service.openIncidents.count) open incident(s)").font(.caption2).foregroundStyle(Color.attention)
                            }
                        }
                        Spacer()
                        if let latency = service.latencyMs, latency.isFinite, latency >= 0, !store.stale {
                            Text("\(latency, specifier: "%.0f") ms").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                if snapshot.truncated { Text("Showing the first 100 services.").font(.caption2).foregroundStyle(.secondary) }
                Text("Server report: \(snapshot.sampledAt.formatted(.relative(presentation: .numeric)))")
                    .font(.caption2).foregroundStyle(.secondary)
            } else if !store.hasAccess {
                HStack {
                    Text("Connect your account to see service checks and incidents.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Connect…") { SettingsTab.services.open(openWindow) }.font(.caption).buttonStyle(.borderless)
                }
            }
            if let issue = store.issue { Text(issue).font(.caption2).foregroundStyle(Color.attention).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func summary(_ snapshot: QuickpingSnapshot) -> String {
        if store.stale { return "Previous report · data stale" }
        if snapshot.services.isEmpty { return "No active services" }
        let down = snapshot.services.filter { $0.status == "down" }.count
        let degraded = snapshot.services.filter { $0.status == "degraded" }.count
        let unknown = snapshot.services.filter { !["operational", "down", "degraded"].contains($0.status) }.count
        if down + degraded + unknown == 0 { return "\(snapshot.services.count) services operational" }
        return [(down, "down"), (degraded, "degraded"), (unknown, "unknown")].filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)" }.joined(separator: " · ")
    }

    private func summaryColor(_ snapshot: QuickpingSnapshot) -> Color {
        if store.stale || snapshot.services.isEmpty { return .secondary }
        if snapshot.services.contains(where: { $0.status == "down" }) { return .red }
        if snapshot.services.contains(where: { $0.status != "operational" }) { return .orange }
        return .teal
    }

    private func serviceColor(_ service: QuickpingService) -> Color {
        if store.stale { return .secondary }
        switch service.status {
        case "operational": return .teal
        case "down": return .red
        case "degraded": return .orange
        default: return .secondary
        }
    }

    private func serviceStatus(_ service: QuickpingService) -> String {
        if store.stale { return "Previous result · \(service.status)" }
        switch service.status {
        case "operational": return "Operational"
        case "down": return "Down"
        case "degraded": return "Degraded"
        case "pending": return "Monitoring not enabled"
        default: return "No recent check result"
        }
    }
}

struct QuickpingPreferencesView: View {
    @ObservedObject var store: QuickpingStore
    @State private var server = ""

    var body: some View {
        Section("Quickping") {
            if store.hasAccess {
                Text(store.serverText).font(.caption).textSelection(.enabled)
                if let expires = store.expiresAt { Text("Access expires: \(expires.formatted(date: .abbreviated, time: .shortened))").font(.caption) }
                HStack {
                    Button("Refresh") { Task { await store.refresh() } }.disabled(store.isRefreshing || store.paused)
                    Button("Disconnect") { store.disconnect() }
                    if let origin = try? QuickpingServer(store.serverText) {
                        Link("Manage access", destination: origin.endpoint("integrations"))
                    }
                }
            } else {
                TextField("Quickping server", text: $server, prompt: Text(QuickpingServer.defaultOrigin)).textFieldStyle(.roundedBorder)
                    .disabled(store.isConnecting)
                HStack {
                    Button("Sign in with Quickping…") { store.connect(to: server) }.disabled(store.isConnecting)
                    if store.isConnecting {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { store.cancelConnection() }
                    }
                }
            }
            if let issue = store.issue { Text(issue).font(.caption).foregroundStyle(Color.attention) }
            Text("Sign in and approve read-only monitoring in your browser. Credentials are stored in macOS Keychain. The server needs the desktop integration update.")
                .font(.caption).foregroundStyle(.secondary)
        }.onAppear { server = store.serverText }
    }
}
