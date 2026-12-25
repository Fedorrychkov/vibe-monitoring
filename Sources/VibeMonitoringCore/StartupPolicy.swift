import Foundation

/// A login item restores the UI. Only macOS's saved packet filter can enforce a lock before login.
public enum NetworkResume: Equatable, Sendable {
    case direct, paused, protected, unverified

    public static func resolve(savedLock: Bool, requestedVPN: Bool, profileEnabled: Bool,
                               mode: NetworkLockMode?, filterEnabled: Bool, acknowledged: Bool) -> Self {
        switch mode {
        case .paused:
            return filterEnabled && acknowledged ? .paused : .unverified
        case .protected:
            return filterEnabled && acknowledged && profileEnabled ? .protected : .unverified
        case .directAllowed, nil:
            guard !savedLock, !requestedVPN, !profileEnabled, !filterEnabled else { return .unverified }
            return .direct
        }
    }
}

public enum LaunchDestination: String, CaseIterable, Sendable {
    case last, work, usage, mac, network
    public var title: String { DashboardTab(rawValue: rawValue)?.title ?? "Last used tab" }
    public func target(previous: String?, visible: [DashboardTab]) -> DashboardTab {
        let saved = self == .last ? previous : rawValue
        guard let saved, let tab = DashboardTab(rawValue: saved), visible.contains(tab) else { return .work }
        return tab
    }
}
