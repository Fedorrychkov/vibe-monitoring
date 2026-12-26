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
        var waiting: Int
        var active: Int
        var traffic: String?
        var status: String?

        func text(_ ui: AppLanguage) -> String {
            [waiting > 0 ? ui.format("%lld waiting", waiting) : nil, traffic, active > 0 ? String(active) : nil]
                .compactMap { $0 }.joined(separator: " · ")
        }

        func help(_ ui: AppLanguage) -> String {
            [waiting > 0 ? ui.format("%lld waiting for you", waiting) : nil,
             ui.format("%lld working", active), status.map { ui.string($0) }]
                .compactMap { $0 }.joined(separator: " · ")
        }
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
        let active = store.activeCount, waiting = store.sections.waiting.count + store.control.tasks.waiting.count
        let shield = vpn.engineAvailable || store.isDemo || vpn.needsAttention
        return Content(state: shield ? vpn.state : nil, waiting: waiting, active: active,
                       traffic: vpn.traffic?.title, status: shield ? vpn.statusTitle : nil)
    }
}

struct MenuBarLabel: View {
    @ObservedObject var model: MenuBarLabelModel
    @Environment(\.openWindow) private var openWindow

    @Environment(\.locale) private var locale

    var body: some View {
        let ui = locale.interfaceLanguage
        let help = model.content.help(ui)
        Group {
            if let state = model.content.state {
                Image(nsImage: VPNMenuIcon.image(state)).renderingMode(.original)
            } else {
                Image(systemName: "waveform.path.ecg")
            }
        }
            .onAppear {
                NotificationRouter.openDashboard = { openWindow(id: "dashboard") }
                NotificationRouter.openTasks = { openWindow(id: "development") }
                if !model.demo { DashboardShortcut.shared.start() }
                model.restoreOnce { openWindow(id: "dashboard") }
            }
            .accessibilityLabel(help).help(help)
        Text(model.content.text(ui)).monospacedDigit()
    }
}
