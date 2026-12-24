import Foundation

/// New installations get one introduction. Existing installations see the changes
/// for this release family until they dismiss them or open the full guide.
public enum PanelIntroduction: Equatable, Sendable {
    case welcome, whatsNew

    private static let release = "0.4"
    private static let releaseKey = "panelIntroductionRelease"
    private static let welcomeKey = "panelGuideDismissed"

    public static func initial(in defaults: UserDefaults) -> Self? {
        guard defaults.string(forKey: releaseKey) != release else { return nil }
        let existing = [welcomeKey, releaseKey, "dashboardLayout", "disabledAgents", "codexHome",
                        "teamClaudeEnabled", "quickpingServer", "vpnProtectionRequested", "networkLockRequested",
                        "notifyOnFinish", "notifyOnAttention", "processLoadDisabled", "worktreesDisabled",
                        "dashboardShortcut", "disableReturnSummary", "settingsTab"]
        return existing.contains { defaults.object(forKey: $0) != nil } ? .whatsNew : .welcome
    }

    public static func dismiss(in defaults: UserDefaults) {
        defaults.set(release, forKey: releaseKey)
        defaults.set(true, forKey: welcomeKey)
    }
}
