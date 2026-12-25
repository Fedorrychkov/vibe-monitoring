import AppKit
import Combine
import SwiftUI
import VibeMonitoringCore

/// The menu bar label publishes only when what it shows changes. The stores publish several times per poll, and a
/// status item redraws (and re-renders its icon) on every label update, which kept the main thread busy.
@MainActor
final class MenuBarLabelModel: ObservableObject {
    struct Content: Equatable {
        var state: VPNProtectionState?
        var help: String
        var text: String
    }

    @Published private(set) var content: Content
    let demo: Bool
    private var didRestore = false

    func restoreOnce(_ open: () -> Void) {
        guard !didRestore else { return }
        if demo {
            didRestore = true
            if Bundle.main.bundleIdentifier == "dev.vibemonitoring.preview" {
                DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
                open()
            }
            return
        }
        didRestore = true
        let prefs = UserDefaults.standard
        if prefs.object(forKey: "restoreDashboard") as? Bool != false, prefs.bool(forKey: "dashboardWasOpen") { open() }
    }
    private var observation: AnyCancellable?

    init(store: MonitorStore, vpn: VPNStore) {
        demo = store.isDemo
        content = Self.content(store: store, vpn: vpn)
        // objectWillChange fires before the new value is stored; reading on the next run loop turn sees it.
        observation = store.objectWillChange.merge(with: vpn.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak store, weak vpn] _ in
                guard let self, let store, let vpn else { return }
                let next = Self.content(store: store, vpn: vpn)
                if next != content { content = next }
            }
    }

    private static func content(store: MonitorStore, vpn: VPNStore) -> Content {
        let active = store.activeCount, waiting = store.sections.waiting.count
        let text = [waiting > 0 ? "\(waiting) waiting" : nil, vpn.traffic?.title, active > 0 ? "\(active)" : nil].compactMap { $0 }.joined(separator: " · ")
        let shield = vpn.engineAvailable || store.isDemo || vpn.needsAttention
        let help = (waiting > 0 ? "\(waiting) waiting for you · " : "") + "\(active) working"
        return Content(state: shield ? vpn.state : nil, help: shield ? "\(help) · \(vpn.statusTitle)" : help, text: text)
    }
}

struct MenuBarLabel: View {
    @ObservedObject var model: MenuBarLabelModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if let state = model.content.state {
                Image(nsImage: VPNMenuIcon.image(state)).renderingMode(.original)
            } else {
                Image(systemName: "waveform.path.ecg")
            }
        }
            .onAppear {
                NotificationRouter.openDashboard = { openWindow(id: "dashboard") }
                if !model.demo { DashboardShortcut.shared.start() }
                model.restoreOnce { openWindow(id: "dashboard") }
            }
            .accessibilityLabel(model.content.help).help(model.content.help)
        Text(model.content.text).monospacedDigit()
    }
}
