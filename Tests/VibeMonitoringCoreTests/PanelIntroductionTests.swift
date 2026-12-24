import XCTest
@testable import VibeMonitoringCore

final class PanelIntroductionTests: XCTestCase {
    private func withDefaults(_ test: (UserDefaults) -> Void) {
        let suite = "PanelIntroductionTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        test(defaults)
    }

    func testFreshInstallDoesNotGetSecondGuideAfterDismissal() {
        withDefaults { defaults in
            XCTAssertEqual(PanelIntroduction.initial(in: defaults), .welcome)
            PanelIntroduction.dismiss(in: defaults)
            XCTAssertNil(PanelIntroduction.initial(in: defaults))
            XCTAssertNil(defaults.object(forKey: "dashboardLayout"))
        }
    }

    func testExistingLayoutGetsReleaseNotesWithoutChangingPreferences() throws {
        let data = try JSONEncoder().encode(DashboardLayout(hidden: [.agents], pinned: ["session"]))
        withDefaults { defaults in
            defaults.set(data, forKey: "dashboardLayout")
            defaults.set(true, forKey: "vpnProtectionRequested")
            XCTAssertEqual(PanelIntroduction.initial(in: defaults), .whatsNew)
            PanelIntroduction.dismiss(in: defaults)
            XCTAssertNil(PanelIntroduction.initial(in: defaults))
            XCTAssertEqual(defaults.data(forKey: "dashboardLayout"), data)
            XCTAssertTrue(defaults.bool(forKey: "vpnProtectionRequested"))
        }
    }

    func testOldWelcomeFlagAndDisabledSettingsIndicateUpgrade() {
        for key in ["panelGuideDismissed", "notifyOnAttention", "networkLockRequested"] {
            withDefaults { defaults in
                defaults.set(false, forKey: key)
                XCTAssertEqual(PanelIntroduction.initial(in: defaults), .whatsNew)
            }
        }
    }
}
