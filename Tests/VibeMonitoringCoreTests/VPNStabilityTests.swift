import Foundation
import XCTest
@testable import VibeMonitoringCore

final class VPNStabilityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 100_000)
    private func at(_ s: Double) -> Date { now.addingTimeInterval(s) }

    private func history(_ kinds: [(Double, VPNHealthEvent.Kind, String, Int?)]) -> VPNHealthHistory {
        var history = VPNHealthHistory()
        for (time, kind, node, ms) in kinds { history.append(VPNHealthEvent(time: at(time), kind: kind, nodeID: node, milliseconds: ms), now: now) }
        return history
    }

    func testAssessmentLevels() {
        let stable = history([(-60, .checkPassed, "a", 120), (-30, .checkPassed, "a", 140)])
        XCTAssertEqual(VPNStability.assess(stable, nodeID: "a", now: now).level, .stable)
        XCTAssertEqual(VPNStability.assess(stable, nodeID: "a", now: now).medianMilliseconds, 140)
        XCTAssertEqual(VPNStability.assess(VPNHealthHistory(), nodeID: "a", now: now).level, .unknown)

        let unstable = history([(-200, .checkFailed, "a", nil), (-150, .checkPassed, "a", 100), (-100, .checkFailed, "a", nil),
                                (-60, .checkPassed, "a", 100), (-30, .checkPassed, "a", 100)])
        XCTAssertEqual(VPNStability.assess(unstable, nodeID: "a", now: now).level, .unstable)

        let slow = history([(-60, .checkPassed, "a", 2_000), (-30, .checkPassed, "a", 2_500)])
        XCTAssertEqual(VPNStability.assess(slow, nodeID: "a", now: now).level, .unstable)

        let failing = history([(-90, .checkFailed, "a", nil), (-60, .checkFailed, "a", nil), (-30, .checkFailed, "a", nil)])
        XCTAssertEqual(VPNStability.assess(failing, nodeID: "a", now: now).level, .failing)
        XCTAssertEqual(VPNStability.assess(failing, nodeID: "a", now: now, networkAvailable: false).level, .offline)
        // Old failures and other servers do not count.
        XCTAssertEqual(VPNStability.assess(failing, nodeID: "b", now: now).level, .unknown)
        XCTAssertEqual(VPNStability.assess(failing, nodeID: "a", now: at(600)).level, .unknown)
    }

    func testSwitchResetsAssessment() {
        var events = history([(-90, .checkFailed, "a", nil), (-60, .checkFailed, "a", nil), (-50, .checkFailed, "a", nil)])
        events.append(VPNHealthEvent(time: at(-40), kind: .autoSwitch, nodeID: "a"), now: now)
        events.append(VPNHealthEvent(time: at(-20), kind: .checkPassed, nodeID: "a", milliseconds: 90), now: now)
        XCTAssertEqual(VPNStability.assess(events, nodeID: "a", now: now).level, .stable)
    }

    func testFailoverSwitchesSuggestsAndRespectsLimits() {
        var events = history([(-600, .checkPassed, "b", 300), (-600, .checkPassed, "c", 80),
                              (-90, .checkFailed, "a", nil), (-60, .checkFailed, "a", nil), (-30, .checkFailed, "a", nil)])
        let stability = VPNStability.assess(events, nodeID: "a", now: now)
        let auto = VPNFailoverPolicy(autoSwitch: true)
        XCTAssertEqual(auto.decide(stability: stability, history: events, candidates: ["a", "b", "c"], now: now),
                       .switchTo(nodeID: "c", reason: stability.summary))
        guard case .suggest(nodeID: "c", _) = VPNFailoverPolicy(autoSwitch: false)
            .decide(stability: stability, history: events, candidates: ["a", "b", "c"], now: now) else { return XCTFail() }

        // A recently failing candidate is skipped.
        events.append(VPNHealthEvent(time: at(-10), kind: .checkFailed, nodeID: "c"), now: now)
        guard case .switchTo(nodeID: "b", _) = auto.decide(stability: stability, history: events, candidates: ["a", "b", "c"], now: now)
        else { return XCTFail() }

        // Cooldown after a recent automatic switch turns it into a suggestion.
        var cooled = events
        cooled.append(VPNHealthEvent(time: at(-120), kind: .autoSwitch, nodeID: "a"), now: now)
        guard case .suggest = auto.decide(stability: stability, history: cooled, candidates: ["a", "b", "c"], now: now)
        else { return XCTFail() }

        // No healthy alternative: warn instead.
        guard case .warn = auto.decide(stability: stability, history: events, candidates: ["a", "c"], now: now) else { return XCTFail() }
        XCTAssertEqual(auto.decide(stability: stability, history: events, candidates: ["a", "c"], now: now, lastWarning: at(-60)), .none)
    }

    func testUnstableWarnsOncePerEpisodeAndOfflineNeverSwitches() {
        let unstable = VPNStability(level: .unstable, nodeID: "a", checks: 5, failures: 3, consecutiveFailures: 1, medianMilliseconds: 100, summary: "x")
        let policy = VPNFailoverPolicy(autoSwitch: true)
        XCTAssertEqual(policy.decide(stability: unstable, history: VPNHealthHistory(), candidates: ["b"], now: now), .warn("x"))
        XCTAssertEqual(policy.decide(stability: unstable, history: VPNHealthHistory(), candidates: ["b"], now: now, lastWarning: at(-60)), .none)
        let offline = VPNStability.assess(VPNHealthHistory(), nodeID: "a", now: now, networkAvailable: false)
        XCTAssertEqual(policy.decide(stability: offline, history: VPNHealthHistory(), candidates: ["b"], now: now), .none)
    }

    func testFailoverNeverSelectsUntestedOrStaleServers() {
        let failing = VPNStability(level: .failing, nodeID: "a", checks: 3, failures: 3,
                                   consecutiveFailures: 3, summary: "failed")
        let policy = VPNFailoverPolicy(autoSwitch: true)
        let stale = history([(-3_000, .checkPassed, "b", 50)])
        guard case .warn = policy.decide(stability: failing, history: stale, candidates: ["a", "b", "untested"], now: now)
        else { return XCTFail("Unproven backup servers must not trigger failover") }
        let fresh = history([(-100, .checkPassed, "b", 200), (-10, .switchFailed, "b", nil)])
        guard case .warn = policy.decide(stability: failing, history: fresh, candidates: ["a", "b"], now: now)
        else { return XCTFail("An unconfirmed switch penalizes the target") }
    }

    func testHistoryDropsAllExpiredEventsEvenWithoutFreshOnes() {
        var history = VPNHealthHistory()
        history.append(.init(time: at(-8 * 24 * 3600), kind: .checkFailed), now: now)
        XCTAssertTrue(history.events.isEmpty)
    }

    func testHistoryIsBoundedAndRoundTrips() throws {
        var history = VPNHealthHistory()
        history.append(VPNHealthEvent(time: at(-8 * 24 * 3600), kind: .checkPassed), now: now)
        history.append(VPNHealthEvent(time: at(-10), kind: .checkFailed, detail: "Timeout"), now: now)
        XCTAssertEqual(history.events.count, 1)
        XCTAssertEqual(try VPNHealthHistory.decode(JSONEncoder().encode(history)), history)
        XCTAssertThrowsError(try VPNHealthHistory.decode(Data(repeating: 32, count: 4 * 1024 * 1024 + 1)))
    }
}
