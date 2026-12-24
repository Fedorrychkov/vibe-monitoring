import XCTest
@testable import VibeMonitoringCore

final class DashboardLayoutTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ id: String, _ phase: SessionPhase, age: TimeInterval = 10, project: String? = nil, agent: AgentKind = .codex) -> CodexSession {
        var value = CodexSession(id: id, agent: agent)
        value.phase = phase
        value.projectPath = project ?? "/work/\(id)"
        value.lastActivity = now.addingTimeInterval(-age)
        value.stateChangedAt = value.lastActivity
        return value
    }

    private func sections(_ sessions: [CodexSession], _ layout: DashboardLayout = DashboardLayout(), agent: AgentKind? = nil,
                          showFinished: Bool = true) -> SessionSections {
        SessionSections(sessions: sessions, layout: layout, agent: agent, showFinished: showFinished, now: now) { $0.displayPhase(at: now) }
    }

    func testCompactPanelKeepsSessionChoicesAndExpansion() {
        var layout = DashboardLayout(hidden: [.agents], expanded: [.worktrees], pinned: ["a"], muted: ["b"])
        layout.useCompactPanel()
        XCTAssertEqual(layout.visible, [.agents, .limits, .usageByModel, .load])
        XCTAssertEqual(layout.pinned, ["a"])
        XCTAssertEqual(layout.muted, ["b"])
        XCTAssertEqual(layout.expanded, [.worktrees])
        layout.setVisible(.worktrees, true)
        XCTAssertTrue(layout.isVisible(.worktrees))
    }

    func testMonitoringEditionPreservesVPNPreferencesAcrossReorderAndSave() throws {
        for hidden in [true, false] {
            var layout = DashboardLayout(expanded: [.vpn])
            layout.setVisible(.vpn, !hidden)
            layout.vpnAvailable = false
            XCTAssertFalse(layout.isVisible(.vpn))
            XCTAssertFalse(layout.available.contains(.vpn))
            layout.step(.limits, up: true)
            XCTAssertEqual(layout.visible.prefix(2), [.limits, .agents])
            layout.move(from: [0, 1], to: layout.available.count)
            XCTAssertEqual(layout.available.suffix(2), [.limits, .agents])
            layout.useCompactPanel()
            let restored = try JSONDecoder().decode(DashboardLayout.self, from: JSONEncoder().encode(layout))
            XCTAssertEqual(restored.isVisible(.vpn), !hidden)
            XCTAssertTrue(restored.expanded.contains(.vpn))
            XCTAssertEqual(restored.order[1], .vpn)
            XCTAssertEqual(restored.order, layout.order)
        }
    }

    func testMonitoringEditionMovingPastHiddenBlocks() {
        var layout = DashboardLayout(hidden: [.limits])
        layout.vpnAvailable = false
        XCTAssertFalse(layout.canStep(.vpn, up: false))
        XCTAssertFalse(layout.canStep(.agents, up: true))
        layout.step(.agents, up: false)
        XCTAssertEqual(layout.visible.prefix(2), [.usageByModel, .agents])
        layout.move(from: [0], to: 2)
        XCTAssertEqual(layout.available.prefix(2), [.usageByModel, .limits])
    }

    func testOrderAlwaysHoldsEveryBlockOnce() {
        let layout = DashboardLayout(order: [.load, .load, .vpn])
        XCTAssertEqual(layout.order, [.load, .vpn, .agents, .limits, .usageByModel, .quickping, .worktrees])
    }

    func testExistingLayoutGetsSeparateUsageNextToLimits() throws {
        let saved = Data(#"{"order":["vpn","worktrees","limits","agents","load","quickping"],"hidden":["load"],"expanded":["limits"]}"#.utf8)
        let layout = try JSONDecoder().decode(DashboardLayout.self, from: saved)
        XCTAssertEqual(layout.visible, [.vpn, .worktrees, .limits, .usageByModel, .agents, .quickping])
        XCTAssertEqual(layout.expanded, [.limits])
    }

    func testUsageVisibilityExpansionAndPositionAreIndependentOfLimits() throws {
        var layout = DashboardLayout()
        layout.step(.usageByModel, up: true)
        layout.setVisible(.limits, false)
        layout.setExpanded(.usageByModel, true)
        let restored = try JSONDecoder().decode(DashboardLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(restored.order, [.agents, .vpn, .usageByModel, .limits, .load, .quickping, .worktrees])
        XCTAssertEqual(restored.expanded, [.usageByModel])
        XCTAssertEqual(restored.hidden, [.limits])
        XCTAssertTrue(restored.isVisible(.usageByModel))
    }

    func testMoveMatchesListSemantics() {
        var layout = DashboardLayout()
        var expected = layout.order
        layout.move(from: IndexSet(integer: 0), to: 3)
        expected = [expected[1], expected[2], expected[0]] + expected[3...]
        XCTAssertEqual(layout.order, expected)
        layout.move(from: IndexSet(integer: layout.order.count - 1), to: 0)
        XCTAssertEqual(layout.order.first, .worktrees)
        layout.move(from: IndexSet(integer: 40), to: 90)
        XCTAssertEqual(Set(layout.order), Set(DashboardBlock.allCases))
        XCTAssertEqual(layout.order.count, DashboardBlock.allCases.count)
    }

    func testStepSkipsHiddenNeighbours() {
        var layout = DashboardLayout(order: [.agents, .vpn, .limits], hidden: [.vpn])
        layout.step(.limits, up: true)
        XCTAssertEqual(layout.visible.first, .limits)
        XCTAssertFalse(layout.canStep(.limits, up: true))
        XCTAssertTrue(layout.canStep(.limits, up: false))
        layout.step(.limits, up: false)
        XCTAssertEqual(Array(layout.visible.prefix(2)), [.agents, .limits])
    }

    func testLayoutSurvivesUnknownAndMissingFields() throws {
        let saved = Data(#"{"order":["quickping","future","agents"],"hidden":["future","vpn"],"expanded":7}"#.utf8)
        let layout = try JSONDecoder().decode(DashboardLayout.self, from: saved)
        XCTAssertEqual(Array(layout.order.prefix(2)), [.quickping, .agents])
        XCTAssertEqual(layout.hidden, [.vpn])
        XCTAssertTrue(layout.expanded.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(DashboardLayout.self, from: JSONEncoder().encode(layout)), layout)
    }

    func testPinningAndHidingExcludeEachOther() {
        var layout = DashboardLayout()
        layout.setPinned("project:/a", true)
        layout.setMuted("project:/a", true)
        XCTAssertTrue(layout.pinned.isEmpty)
        layout.setPinned("project:/a", true)
        XCTAssertTrue(layout.muted.isEmpty)
    }

    func testSessionsAreGroupedByWhatTheUserHasToDo() {
        let result = sections([session("done", .completed), session("run", .running), session("ask", .attention), session("odd", .unknown)])
        XCTAssertEqual(result.waiting.map(\.session.id), ["ask"])
        XCTAssertEqual(result.working.map(\.session.id), ["run"])
        XCTAssertEqual(Set(result.recent.map(\.session.id)), ["done", "odd"])
    }

    func testFirstObservationOfNewQuestionNotifiesOnceWithoutReplayingHistory() {
        let question = session("ask", .attention, age: 5)
        let start = now.addingTimeInterval(-30)
        XCTAssertTrue(question.needsAttentionNotification(previous: nil, monitoringSince: start, now: now))
        XCTAssertTrue(question.needsAttentionNotification(previous: session("ask", .running), monitoringSince: start, now: now))
        XCTAssertFalse(question.needsAttentionNotification(previous: question, monitoringSince: start, now: now))
        XCTAssertFalse(question.needsAttentionNotification(previous: nil, monitoringSince: now, now: now))
        XCTAssertFalse(question.needsAttentionNotification(previous: nil, monitoringSince: start, now: now.addingTimeInterval(60)))
    }

    func testTerminalFallbackRespectsRunningAndWaitingRows() {
        XCTAssertFalse(AgentActions.canResumeInTerminal(session("run", .running), load: nil, now: now))
        XCTAssertFalse(AgentActions.canResumeInTerminal(session("ask", .attention), load: nil, now: now))
        XCTAssertFalse(AgentActions.canResumeInTerminal(session("ask", .attention, age: 900), load: nil, now: now))
        XCTAssertTrue(AgentActions.canResumeInTerminal(session("done", .completed), load: nil, now: now))
        let quiet = session("run", .running, age: 900)
        let sample = ProcessSample(pid: 5, parent: 1, name: "codex", directory: quiet.projectPath, agent: .codex, cpu: 50, memory: 0)
        let report = ProcessLoadReport(snapshot: .init(sampledAt: now, processes: [sample]), sessions: [quiet])
        XCTAssertFalse(AgentActions.canResumeInTerminal(quiet, load: report, now: now))
    }

    func testWaitingOutlivesTheStaleSignalUntilTheAgentWritesAgain() {
        XCTAssertEqual(sections([session("ask", .attention, age: 1_800)]).waiting.count, 1)
        XCTAssertEqual(sections([session("ask", .attention, age: 5 * 3_600)]).waiting.count, 0)
        var answered = session("ask", .attention, age: 1_800)
        answered.lastActivity = now.addingTimeInterval(-900)
        XCTAssertEqual(sections([answered]).waiting.count, 0)
        XCTAssertEqual(sections([answered]).recent.first?.phase, .stale)
    }

    func testRecentKeepsPinnedAndSilentTurnsFirst() {
        var list = (0..<8).map { session("done\($0)", .completed, age: Double($0) + 1) }
        list.append(session("silent", .running, age: 1_200))
        list.append(session("old", .completed, age: 90_000))
        let layout = DashboardLayout(pinned: ["project:/work/old"])
        let result = sections(list, layout)
        XCTAssertEqual(result.recent(limit: 3).map(\.session.id), ["old", "silent", "done0"])
        XCTAssertEqual(result.recent.count, 10)
        XCTAssertEqual(result.recent(limit: 0).map(\.session.id), ["old"])
    }

    func testHiddenProjectIsCountedAndAPinnedSessionStays() {
        let list = [session("a", .running, project: "/work/x"), session("b", .completed, project: "/work/x"), session("c", .completed)]
        var layout = DashboardLayout(muted: ["project:/work/x"])
        var result = sections(list, layout)
        XCTAssertTrue(result.working.isEmpty)
        XCTAssertEqual(result.mutedCount, 2)
        XCTAssertEqual(result.mutedActive, 1)
        layout.setPinned("session:codex:a", true)
        result = sections(list, layout)
        XCTAssertEqual(result.working.map(\.session.id), ["a"])
        XCTAssertEqual(result.mutedCount, 1)
    }

    func testAgentAndFinishedFilters() {
        let list = [session("a", .running), session("b", .completed), session("c", .completed, agent: .claude)]
        XCTAssertEqual(sections(list, agent: .claude).recent.map(\.session.id), ["c"])
        XCTAssertTrue(sections(list, showFinished: false).recent.isEmpty)
    }
}
