import AppKit
import ServiceManagement
import SwiftUI
import VibeMonitoringCore

/// Never register on launch. System Settings is authoritative, including after an external change.
struct StartupSection: View {
    @ObservedObject var store: MonitorStore
    @State private var status = SMAppService.mainApp.status
    @State private var pending = false
    @State private var error: String?
    @AppStorage("launchDestination") private var destination = LaunchDestination.last
    @AppStorage("restoreDashboard") private var restore = true
    @AppStorage("restoreProject") private var restoreProject = true

    var body: some View {
        Section("When VibeMonitoring starts") {
            Toggle("Open at login", isOn: Binding(get: { status == .enabled }, set: change))
                .disabled(pending || status == .requiresApproval || status == .notFound)
            if status == .requiresApproval || status == .notFound || error != nil {
                Text(error ?? (status == .requiresApproval ? "Allow VibeMonitoring in Login Items." : "Open the installed app from Applications."))
                    .font(.caption).foregroundStyle(Color.attention)
                Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
            }
            Picker("Start on", selection: $destination) {
                ForEach(LaunchDestination.allCases.filter { value in
                    value == .last || store.visibleTabs.contains { $0.rawValue == value.rawValue } || destination == value
                }, id: \.self) { Text(LocalizedStringKey($0.title)).tag($0) }
            }
            Toggle("Reopen Dashboard if it was open", isOn: $restore)
            Toggle("Remember the selected project and usage period", isOn: $restoreProject)
                .onChange(of: restoreProject) { enabled in
                    if !enabled {
                        for key in ["lastDashboardProject", "lastUsagePeriod"] { UserDefaults.standard.removeObject(forKey: key) }
                    }
                }
            if store.vpn.engineAvailable { StartupNetwork(vpn: store.vpn) }
            Text("Login starts the menu app after sign-in. Only an enabled system filter can enforce a lock while the app is closed. Startup traffic before filter activation is unverified.")
                .fixedSize(horizontal: false, vertical: true).font(.caption).foregroundStyle(.secondary)
        }.disabled(store.isDemo)
        .onAppear { status = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
            if status == .enabled { error = nil }
        }
    }

    private func change(_ enabled: Bool) {
        guard !store.isDemo, !pending else { return }
        pending = true
        error = nil
        Task { @MainActor in
            defer { status = SMAppService.mainApp.status; pending = false }
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
            } catch {
                self.error = "macOS did not confirm the change. Check Login Items."
            }
        }
    }
}

private struct StartupNetwork: View {
    @ObservedObject var vpn: VPNStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(LocalizedStringKey(vpn.statusTitle), systemImage: vpn.state.symbol).fontWeight(.medium)
                Spacer()
                Button("VPN settings…") { SettingsTab.vpn.open(openWindow) }
            }
            Text(LocalizedStringKey(detail)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var detail: String {
        if vpn.networkLock.disabledOutsideApp { return "Direct traffic can pass. Review Network Lock in macOS." }
        if vpn.networkLock.locked { return "Pause keeps the saved lock. Resume the VPN or explicitly allow direct Internet." }
        if vpn.state == .connected {
            return vpn.routing.isFullTunnel
                ? "The app will try to reconnect this VPN under its saved lock."
                : "Split routing permits direct traffic. Use a full tunnel for stricter protection."
        }
        if vpn.state == .off && vpn.mayPollServices { return "VibeMonitoring allows direct traffic. Other VPN apps manage their own startup." }
        return "Check VPN and Network Lock before relying on protection."
    }
}

/// Persist real open/close actions only. Hiding or minimising the app is not closing the window.
struct DashboardPresence: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let nc = NotificationCenter.default
            nc.removeObserver(self)
            guard let window else { return }
            nc.addObserver(self, selector: #selector(opened), name: NSWindow.didBecomeKeyNotification, object: window)
            nc.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: window)
            if window.isVisible { opened() }
        }
        @objc private func opened() { UserDefaults.standard.set(true, forKey: "dashboardWasOpen") }
        @objc private func closed() { UserDefaults.standard.set(false, forKey: "dashboardWasOpen") }
    }
}
