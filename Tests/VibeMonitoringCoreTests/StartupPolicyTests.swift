import XCTest
@testable import VibeMonitoringCore

final class StartupPolicyTests: XCTestCase {
    func testPauseBeatsStaleEnabledManager() {
        for vpn in [false, true] {
            XCTAssertEqual(NetworkResume.resolve(savedLock: true, requestedVPN: vpn, profileEnabled: true,
                mode: .paused, filterEnabled: true, acknowledged: true), .paused)
        }
    }

    func testStartupCannotTreatLostIntentOrAckAsPermission() {
        for mode: NetworkLockMode? in [.protected, .paused, .directAllowed, nil] {
            for enabled in [false, true] {
                XCTAssertEqual(NetworkResume.resolve(savedLock: true, requestedVPN: false, profileEnabled: false,
                    mode: mode, filterEnabled: enabled, acknowledged: false), .unverified)
            }
        }
        XCTAssertEqual(NetworkResume.resolve(savedLock: false, requestedVPN: true, profileEnabled: true,
            mode: .directAllowed, filterEnabled: false, acknowledged: true), .unverified)
        XCTAssertEqual(NetworkResume.resolve(savedLock: false, requestedVPN: false, profileEnabled: true,
            mode: .protected, filterEnabled: true, acknowledged: true), .protected)
        XCTAssertEqual(NetworkResume.resolve(savedLock: false, requestedVPN: false, profileEnabled: false,
            mode: nil, filterEnabled: false, acknowledged: false), .direct)
    }

    func testMissingOrHiddenStartupTabFallsBackToWork() {
        XCTAssertEqual(LaunchDestination.last.target(previous: "network", visible: [.work]), .work)
        XCTAssertEqual(LaunchDestination.last.target(previous: "usage", visible: [.work, .usage]), .usage)
        XCTAssertEqual(LaunchDestination.mac.target(previous: "work", visible: [.work, .mac]), .mac)
    }
}
