import Foundation
import XCTest
@testable import VibeMonitoringCore

final class TeamActivityTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1000)

    func testOneMinuteIncludesSixStatusAndOneUsageRequest() {
        var schedule = TeamClaudePolling()
        var checks: [TeamClaudePolling.Check] = []
        for second in 0..<60 {
            if let check = schedule.begin(live: true, now: now.addingTimeInterval(Double(second))) {
                checks.append(check)
                schedule.finish(success: true)
            }
        }
        XCTAssertEqual(checks, [.full, .activity, .activity, .activity, .activity, .activity])
        XCTAssertEqual(schedule.begin(live: false, now: now.addingTimeInterval(60)), .full)
        XCTAssertNil(schedule.begin(live: false, now: now.addingTimeInterval(80)))
    }

    func testErrorsPauseAutomaticChecksAndRelistsUntilRecovery() {
        var schedule = TeamClaudePolling()
        var time = now
        XCTAssertEqual(schedule.begin(live: true, now: time), .full)
        for seconds in [60, 120, 240, 300, 300] {
            schedule.finish(success: false, now: time)
            time = time.addingTimeInterval(Double(seconds))
            XCTAssertNil(schedule.begin(live: true, force: true, now: time.addingTimeInterval(-1)))
            XCTAssertEqual(schedule.begin(live: true, now: time), .full)
        }
        schedule.finish(success: true, now: time)
        XCTAssertEqual(schedule.begin(live: true, now: time.addingTimeInterval(10)), .activity)
    }

    func testPoolButtonRetriesImmediatelyAndResetsBackoffOnRecovery() {
        var schedule = TeamClaudePolling()
        XCTAssertEqual(schedule.begin(live: false, now: now), .full)
        schedule.finish(success: false, now: now)
        XCTAssertEqual(schedule.begin(live: false, manual: true, now: now), .full)
        schedule.finish(success: false, now: now)
        XCTAssertNil(schedule.begin(live: true, manual: true, now: now.addingTimeInterval(1)))
        XCTAssertNil(schedule.begin(live: true, force: true, now: now.addingTimeInterval(2)))
        XCTAssertEqual(schedule.begin(live: true, manual: true, now: now.addingTimeInterval(2)), .full)
        schedule.finish(success: true, now: now.addingTimeInterval(2))
        XCTAssertEqual(schedule.begin(live: true, now: now.addingTimeInterval(12)), .activity)
    }

    func testRecentEventsAreNewestFirstWithoutFutureOrOldOnes() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let activity = try decoder.decode(TeamClaudeActivity.self, from: Data("""
        {"rotation":2,"events":[
          {"model":"x","name":"One","at":997000},{"model":"x","name":"Two","at":999000},
          {"model":"x","name":"Old","at":100000},{"model":"x","name":"Future","at":1009000}
        ]}
        """.utf8))
        XCTAssertEqual(activity.recent(at: now).map(\.name), ["Two", "One"])
    }
}
