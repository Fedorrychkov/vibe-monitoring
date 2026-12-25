import AppKit
import VibeMonitoringCore

extension VPNStore {
    func confirmFailover(to node: String, activeTurns: Int) {
        VPNActionConfirmation.perform("Switch to \(nodeName(node))", activeTurns: activeTurns) {
            // The suggested node can change while the confirmation is on screen.
            guard case .suggest(let current, _) = failover, current == node else { return }
            acceptFailoverSuggestion()
        }
    }
}

@MainActor
enum VPNActionConfirmation {
    static func perform(_ title: String, direct: Bool = false, warning: String? = nil, activeTurns: Int, action: () -> Void) {
        let applications = NSWorkspace.shared.runningApplications.filter { app in
            guard let id = app.bundleIdentifier?.lowercased() else { return false }
            return ["chrome", "safari", "firefox", "brave", "opera", "edge", "terminal", "iterm", "warp", "cursor", "vscode", "xcode", "codex", "claude", "jetbrains"].contains { id.contains($0) }
        }.compactMap(\.localizedName)
        guard direct || warning != nil || activeTurns > 0 || !applications.isEmpty else { action(); return }
        let alert = NSAlert()
        let ui = AppLanguage.current
        alert.messageText = ui.string(title)
        var text = ui.string(direct ? "This removes our VPN profile and disables our network filter. Your subscription stays saved. Wait for confirmation before starting Happ or another VPN. Direct Internet can expose your real IP; existing connections may reconnect outside our VPN." : "This changes network access. Open connections may pause or reconnect.")
        if let warning { text += "\n" + warning }
        if activeTurns > 0 { text += "\n" + ui.string("Observed active agent turns") + ": \(activeTurns)." }
        if !applications.isEmpty { text += "\n" + ui.string("Open apps") + ": " + Array(Set(applications)).sorted().joined(separator: ", ") + "." }
        text += "\n" + ui.string("This is a local app list, not a complete inventory of background network activity.")
        alert.informativeText = text
        alert.addButton(withTitle: ui.string("Cancel"))
        alert.addButton(withTitle: ui.string(title))
        alert.alertStyle = .warning
        if alert.runModal() == .alertSecondButtonReturn { action() }
    }
}
