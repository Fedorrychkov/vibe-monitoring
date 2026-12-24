import AppKit
import SwiftUI
import VibeMonitoringCore

@MainActor
final class DashboardLayoutStore: ObservableObject {
    private static let key = "dashboardLayout"

    @Published var layout: DashboardLayout {
        didSet {
            guard !demo, layout != oldValue, let data = try? JSONEncoder().encode(layout) else { return }
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
    /// Blocks opened by a problem and closed by the user; the next problem opens them again.
    @Published private var dismissed: Set<DashboardBlock> = []
    /// Sessions with open details; kept while a session moves between sections.
    @Published var openSessions: Set<String> = []
    private let demo: Bool
    private static let welcomeKey = "panelGuideDismissed"
    @Published var showWelcome: Bool

    var defaultLayout: DashboardLayout {
        var value = DashboardLayout()
        value.vpnAvailable = layout.vpnAvailable
        return value
    }

    init(demo: Bool) {
        self.demo = demo
        let saved = demo ? nil : UserDefaults.standard.data(forKey: Self.key)
        let knownSettings = [Self.welcomeKey, Self.key, "disabledAgents", "codexHome", "teamClaudeEnabled",
                             "quickpingServer", "vpnProtectionRequested", "networkLockRequested", "notifyOnFinish",
                             "notifyOnAttention", "processLoadDisabled", "worktreesDisabled"]
        showWelcome = !demo && !knownSettings.contains { UserDefaults.standard.object(forKey: $0) != nil }
        var initial = saved.flatMap { try? JSONDecoder().decode(DashboardLayout.self, from: $0) } ?? DashboardLayout()
        initial.vpnAvailable = demo || VPNStore.includesVPN
        layout = initial
    }

    func finishWelcome(compact: Bool = false) {
        if compact { layout.useCompactPanel() }
        showWelcome = false
        if !demo { UserDefaults.standard.set(true, forKey: Self.welcomeKey) }
    }

    func isOpen(_ block: DashboardBlock, problem: Bool) -> Bool {
        layout.expanded.contains(block) || (problem && !dismissed.contains(block))
    }

    func toggle(_ block: DashboardBlock, problem: Bool) {
        let open = isOpen(block, problem: problem)
        layout.setExpanded(block, !open)
        if open, problem { dismissed.insert(block) }
    }

    func problemEnded(_ block: DashboardBlock) { dismissed.remove(block) }
}

/// One summary line that opens into details, by hand or when something needs a look.
struct BlockCard<Summary: View, Content: View>: View {
    let block: DashboardBlock
    let symbol: String
    let title: String
    @ObservedObject var layout: DashboardLayoutStore
    var problem = false
    @ViewBuilder var summary: () -> Summary
    @ViewBuilder var content: () -> Content

    var body: some View {
        let open = layout.isOpen(block, problem: problem)
        VStack(alignment: .leading, spacing: 10) {
            Button { layout.toggle(block, problem: problem) } label: {
                HStack(spacing: 10) {
                    Image(systemName: symbol).foregroundStyle(problem ? .orange : .secondary).frame(width: 18)
                    Text(title).font(.system(size: 12, weight: .semibold)).fixedSize()
                    Spacer(minLength: 4)
                    HStack(spacing: 6) { summary() }
                        .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint(open ? "Hides details" : "Shows details")
            if open {
                Divider()
                content()
            }
        }
        .font(.caption)
        .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
        .onChange(of: problem) { if !$0 { layout.problemEnded(block) } }
    }
}

extension View {
    func cardBackground() -> some View {
        background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.13)))
    }
}

/// Order and visibility of blocks, plus hidden and pinned sessions. Used in the panel and in Settings.
struct LayoutEditor: View {
    @ObservedObject var store: DashboardLayoutStore

    var body: some View {
        List {
            Section("Drag to reorder, untick to hide") {
                ForEach(store.layout.available) { block in
                    HStack(spacing: 8) {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                        Toggle(block.title, isOn: Binding(
                            get: { store.layout.isVisible(block) }, set: { store.layout.setVisible(block, $0) }
                        )).toggleStyle(.checkbox)
                        Spacer()
                        step(block, up: true)
                        step(block, up: false)
                    }.padding(.vertical, 2)
                }.onMove { store.layout.move(from: $0, to: $1) }
                Text(store.layout.vpnAvailable ? "Hidden blocks keep monitoring. VPN warnings stay visible." : "Hiding a block keeps monitoring and notifications on.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            keys("Hidden projects and sessions", store.layout.muted, action: "Show") { store.layout.setMuted($0, false) }
            keys("Pinned projects and sessions", store.layout.pinned, action: "Unpin") { store.layout.setPinned($0, false) }
            if store.layout != store.defaultLayout {
                Button("Reset to default") { store.layout = store.defaultLayout }.font(.caption)
            }
        }
        .listStyle(.inset)
    }

    private func step(_ block: DashboardBlock, up: Bool) -> some View {
        Button { store.layout.step(block, up: up) } label: { Image(systemName: up ? "chevron.up" : "chevron.down") }
            .buttonStyle(.borderless).disabled(!store.layout.canStep(block, up: up))
            .accessibilityLabel("Move \(block.title) \(up ? "up" : "down")")
    }

    @ViewBuilder private func keys(_ title: String, _ keys: Set<String>, action: String, perform: @escaping (String) -> Void) -> some View {
        if !keys.isEmpty {
            Section(title) {
                ForEach(keys.sorted(), id: \.self) { key in
                    HStack {
                        Text(Self.name(key)).font(.caption).lineLimit(1).truncationMode(.middle).help(key)
                        Spacer()
                        Button(action) { perform(key) }.buttonStyle(.borderless).font(.caption)
                    }
                }
            }
        }
    }

    /// `project:/path/name` or `session:agent:id`.
    static func name(_ key: String) -> String {
        let parts = key.split(separator: ":", maxSplits: 2).map(String.init)
        if parts.first == "session", parts.count == 3 {
            return "\(AgentKind(rawValue: parts[1])?.title ?? parts[1]) session \(parts[2].prefix(8))"
        }
        return NSString(string: String(key.dropFirst("project:".count))).abbreviatingWithTildeInPath
    }
}

enum SettingsTab: String {
    case panel, agents, vpn, services, privacy
    static let key = "settingsTab"

    @MainActor func open(_ openWindow: OpenWindowAction) {
        UserDefaults.standard.set(rawValue, forKey: Self.key)
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "preferences")
    }
}

/// Drops its content while the window is closed. SwiftUI keeps a closed menu bar panel alive and re-evaluates it on
/// every store update; a panel nobody sees should cost nothing.
struct WhileWindowOpen<Content: View>: View {
    @State private var open = true
    @ViewBuilder var content: () -> Content

    var body: some View {
        // The placeholder keeps the panel's size, so it opens where it was.
        ZStack { if open { content() } else { Color(nsColor: .windowBackgroundColor) } }
            .background(WindowVisibility { if open != $0 { open = $0 } })
    }
}

private struct WindowVisibility: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.changed = changed }

    final class Probe: NSView {
        var changed: ((Bool) -> Void)?
        private var observation: NSKeyValueObservation?
        private var notifications: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            observation = window.observe(\.isVisible) { [weak self] _, _ in self?.report() }
            // Backup for a window that does not send key-value changes: content must never stay blank once shown.
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                         NSWindow.didExposeNotification, NSWindow.didDeminiaturizeNotification] {
                notifications.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                    self?.report(shown: name == NSWindow.didBecomeKeyNotification)
                })
            }
        }

        /// A window that takes the keyboard is on screen whatever `isVisible` says.
        private func report(shown: Bool = false) {
            // Not during the AppKit callback: the state change would land in the middle of a view update.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                self.changed?(shown || window.isKeyWindow || window.isVisible)
            }
        }

        private func stop() {
            observation = nil
            notifications.forEach(NotificationCenter.default.removeObserver)
            notifications = []
        }

        deinit { notifications.forEach(NotificationCenter.default.removeObserver) }
    }
}
