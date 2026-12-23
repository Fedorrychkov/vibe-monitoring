import AppKit
import Combine
import SwiftUI
import VibeMonitoringCore

/// The menu bar label publishes only when what it shows changes. The stores publish several times per poll, and a
/// status item redraws (and re-renders its icon) on every label update, which kept the main thread busy.
@MainActor
final class MenuBarLabelModel: ObservableObject {
    struct Content: Equatable {
        var state: VPNProtectionState
        var help: String
        var text: String
    }

    @Published private(set) var content: Content
    private var observation: AnyCancellable?

    init(store: MonitorStore, vpn: VPNStore) {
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
        let active = store.activeCount
        let text = [vpn.traffic?.title, active > 0 ? "\(active)" : nil].compactMap { $0 }.joined(separator: " · ")
        return Content(state: vpn.state, help: vpn.statusTitle, text: text)
    }
}

struct MenuBarLabel: View {
    @ObservedObject var model: MenuBarLabelModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: VPNMenuIcon.image(model.content.state)).renderingMode(.original)
            .onAppear { NotificationRouter.openDashboard = { openWindow(id: "dashboard") } }
            .accessibilityLabel(model.content.help).help(model.content.help)
        Text(model.content.text).monospacedDigit()
    }
}
