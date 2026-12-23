import Foundation
import XCTest
@testable import VibeMonitoringCore

final class ReturnSummaryTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var interval: DateInterval { DateInterval(start: now.addingTimeInterval(-600), end: now) }

    private func session(_ id: String, _ phase: SessionPhase, secondsAgo: Double = 60,
                         agent: AgentKind = .codex) -> CodexSession {
        var row = CodexSession(id: id, agent: agent)
        row.projectPath = "/demo/\(id)"
        row.phase = phase
        row.stateChangedAt = now.addingTimeInterval(-secondsAgo)
        row.lastActivity = row.stateChangedAt
        return row
    }

    private func sections(_ rows: [CodexSession], layout: DashboardLayout = DashboardLayout(),
                          showFinished: Bool = true, agent: AgentKind? = nil) -> SessionSections {
        SessionSections(sessions: rows, layout: layout, agent: agent, showFinished: showFinished, now: now) {
            $0.displayPhase(at: self.now)
        }
    }

    func testOneSummaryOnFirstInputAfterFiveMinutes() {
        var tracker = AbsenceTracker()
        let start = now.addingTimeInterval(-300)
        XCTAssertNil(tracker.sample(idle: 0, at: start))
        for t in stride(from: 2, through: 300, by: 2) {
            XCTAssertNil(tracker.sample(idle: Double(t), at: start.addingTimeInterval(Double(t))))
        }
        let result = tracker.sample(idle: 1.5, at: now.addingTimeInterval(1.5))
        XCTAssertEqual(result, DateInterval(start: start, end: now))
        XCTAssertNil(tracker.sample(idle: 0, at: now.addingTimeInterval(3)))
    }

    func testStartupShortBreakAndPollingGapDoNotInventAbsence() {
        var tracker = AbsenceTracker()
        XCTAssertNil(tracker.sample(idle: 700, at: now))
        XCTAssertNil(tracker.sample(idle: 0, at: now.addingTimeInterval(2)))
        XCTAssertNil(tracker.sample(idle: 296, at: now.addingTimeInterval(298)))
        XCTAssertNil(tracker.sample(idle: 0, at: now.addingTimeInterval(301)))
        XCTAssertNil(tracker.sample(idle: 0, at: now.addingTimeInterval(1200)))
        XCTAssertNil(tracker.sample(idle: .infinity, at: now.addingTimeInterval(1202)))
        XCTAssertNil(tracker.sample(idle: -1, at: now.addingTimeInterval(1203)))
        XCTAssertNil(tracker.sample(idle: 0, at: now))
        XCTAssertNil(tracker.sample(idle: 0, at: now.addingTimeInterval(-1)))
    }

    func testSleepIncludesPriorIdleAndDoesNotTriggerAgainOnNextSample() {
        var tracker = AbsenceTracker()
        let start = interval.start
        XCTAssertNil(tracker.sample(idle: 0, at: start))
        tracker.willSleep(at: start.addingTimeInterval(35))
        XCTAssertNil(tracker.sample(idle: 0, at: now.addingTimeInterval(-2)))
        XCTAssertEqual(tracker.didWake(at: now), interval)
        XCTAssertNil(tracker.didWake(at: now))
        XCTAssertNil(tracker.sample(idle: 0, at: now.addingTimeInterval(1)))
        tracker.willSleep(at: now.addingTimeInterval(2))
        XCTAssertNil(tracker.didWake(at: now.addingTimeInterval(14)))
    }

    func testExplicitChangesOnlyAndPrioritizePendingOverNewerResults() {
        var noDate = session("unknown", .completed)
        noDate.stateChangedAt = nil
        let rows = [session("old", .completed, secondsAgo: 600), session("new", .completed, secondsAgo: 0),
                    session("next", .completed, secondsAgo: -1), session("active", .running), noDate,
                    session("quiet", .running, secondsAgo: 400), session("stopped", .interrupted),
                    session("waiting", .attention, secondsAgo: 420), session("other", .completed)]
        let summary = ReturnSummary(interval: interval, sections: sections(rows))
        XCTAssertEqual(summary.items.map(\.row.session.id), ["waiting", "stopped", "new", "other"])
    }

    func testResolvedQuestionAndDuplicateEventsDoNotProduceStaleRows() {
        let row = session("one", .attention)
        let done = session("one", .completed, secondsAgo: 20)
        let result = ReturnSummary(interval: interval, sections: sections([row, done, done]))
        XCTAssertEqual(result.items.map(\.row.phase), [.completed])
        XCTAssertTrue(ReturnSummary(interval: interval, sections: sections([session("one", .running)])).items.isEmpty)
    }

    func testPermissionHookUsesItsOwnTime() {
        let row = session("cli", .running, secondsAgo: 900, agent: .claude)
        let waiting = SessionSections(sessions: [row], now: now) { _ in .attention }
        XCTAssertTrue(ReturnSummary(interval: interval, sections: waiting).items.isEmpty)
        let time = now.addingTimeInterval(-50)
        let summary = ReturnSummary(interval: interval, sections: waiting) { _ in time }
        XCTAssertEqual(summary.items.map(\.changed), [time])
    }

    func testFiltersPinningAndAgentScopedNotificationLookup() {
        let first = session("same", .attention)
        let second = session("same", .attention, agent: .claude)
        let done = session("done", .completed)
        var layout = DashboardLayout()
        layout.setMuted(first.projectKey!, true)
        layout.setPinned(second.sessionKey, true)
        let visible = sections([first, second, done], layout: layout, showFinished: false)
        XCTAssertEqual(ReturnSummary(interval: interval, sections: visible).items.map(\.id), [second.identity])
        XCTAssertNil(visible.visibleRow(for: first.identity))
        XCTAssertNil(visible.visibleRow(for: done.identity))
        XCTAssertEqual(visible.visibleRow(for: second.identity)?.session.agent, .claude)
        XCTAssertNil(sections([first, second], agent: .codex).visibleRow(for: second.identity))
    }

    func testNoDoubleListingAndFocusFindsCollapsedRecentRows() {
        let rows = (1...9).map { session("result-\($0)", .completed, secondsAgo: Double($0)) }
        let all = sections(rows)
        let summary = ReturnSummary(interval: interval, sections: all)
        let preview = summary.visibleItems(expanded: false)
        XCTAssertEqual(preview.count, 3)
        XCTAssertEqual(summary.visibleItems(expanded: true).count, 9)
        let remaining = all.excluding(Set(preview.map(\.id)))
        XCTAssertEqual(remaining.recent.count, 6)
        XCTAssertNil(remaining.visibleRow(for: rows[0].identity))
        XCTAssertEqual(all.visibleRow(for: rows[8].identity)?.id, rows[8].identity)
        XCTAssertEqual(all.recent.count, 9)
    }
}
