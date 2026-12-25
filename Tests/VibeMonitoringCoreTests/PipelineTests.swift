import XCTest
@testable import VibeMonitoringCore

final class PipelineTests: XCTestCase {
    func testAppendingAfterAcceptanceKeepsTheRunUntilExplicitRestart() throws {
        var flow = ProductPipeline()
        let first = ProductPipeline.Step(kind: .manual, instruction: "Reproduce")
        let second = ProductPipeline.Step(kind: .plan, instruction: "Plan the fix")
        flow.add(first)
        XCTAssertTrue(flow.accept(first.id, evidence: "Reproduced"))
        flow.add(first)
        flow.add(second)
        XCTAssertEqual(flow.steps, [second])
        XCTAssertEqual(flow.sequence, [first, second])
        XCTAssertTrue(flow.accept(second.id, evidence: "Test first"))
        XCTAssertEqual(flow.results.count, 2)
        XCTAssertTrue(flow.configure(.init("Retry", flow.sequence), starting: true))
        XCTAssertEqual(flow.history?.first?.results.map(\.evidence), ["Test first", "Reproduced"])
        XCTAssertTrue(flow.results.isEmpty)
    }

    func testSessionSnapshotsCannotBeCountedTwice() throws {
        var flow = ProductPipeline()
        var session = CodexSession(id: "one", agent: .claude)
        XCTAssertNil(ProductPipeline.Usage(session))
        session.usage = TokenUsage(input: 20, total: 20)
        let usage = try XCTUnwrap(ProductPipeline.Usage(session))
        let first = ProductPipeline.Step(kind: .plan, instruction: "Confirm context")
        let next = ProductPipeline.Step(kind: .review, instruction: "Check evidence")
        flow.add(first)
        flow.add(next)
        XCTAssertTrue(flow.accept(first.id, evidence: "Approved", usage: usage))
        XCTAssertFalse(flow.accept(next.id, evidence: "Different step", usage: usage))
        XCTAssertTrue(flow.accept(next.id, evidence: "Different step"))
        XCTAssertEqual(flow.results.compactMap { $0.usage?.tokens }, [20])
    }

    func testPauseAndOrderSurviveReload() throws {
        var flow = ProductPipeline()
        let plan = ProductPipeline.Step(kind: .plan, instruction: "Confirm context")
        let review = ProductPipeline.Step(kind: .review, instruction: "Check evidence")
        flow.add(plan)
        flow.add(review)
        flow.moveUp(review.id)
        flow.pause("Need evidence")
        flow = try JSONDecoder().decode(ProductPipeline.self, from: JSONEncoder().encode(flow))
        XCTAssertFalse(flow.accept(review.id, evidence: "answer"))
        flow.pause(nil)
        XCTAssertFalse(flow.accept(plan.id, evidence: "answer"))
        XCTAssertFalse(flow.accept(review.id, evidence: "  "))
        XCTAssertTrue(flow.accept(review.id, evidence: "Report reviewed"))
        XCTAssertEqual(flow.steps, [plan])
        XCTAssertEqual(flow.results.first?.step, review)
    }

    func testChecksNeedRecentCleanExactCheckout() throws {
        let snapshot = DemoData.worktrees()
        let list = snapshot.repositories.flatMap(\.worktrees)
        let main = try XCTUnwrap(list.first { $0.path == "/demo/projects/orbit-api" })
        let dirty = try XCTUnwrap(list.first { $0.status?.isDirty == true })
        let now = Date()
        XCTAssertNil(ProductPipeline.Check(tree: main, checks: .success, scanned: now.addingTimeInterval(-91)))
        XCTAssertNil(ProductPipeline.Check(tree: main, checks: .pending, scanned: now))
        XCTAssertNil(ProductPipeline.Check(tree: dirty, checks: .success, scanned: now))
        let proof = try XCTUnwrap(ProductPipeline.Check(tree: main, checks: .success, scanned: now))
        var flow = ProductPipeline()
        let other = ProductPipeline.Step(kind: .checks, instruction: "CI", checkout: dirty.path)
        flow.add(other)
        XCTAssertFalse(flow.accept(other.id, evidence: "Wrong folder", check: proof))
        flow.remove(other.id)
        let exact = ProductPipeline.Step(kind: .checks, instruction: "CI", checkout: main.path)
        flow.add(exact)
        XCTAssertFalse(flow.accept(exact.id, evidence: "No check"))
        XCTAssertTrue(flow.accept(exact.id, evidence: "Checked", check: proof))
        XCTAssertEqual(flow.results.first?.head, main.entry.head)
    }
}

extension PipelineTests {
    func testLegacyQueueRepeatsWithFreshStepsAndRetainsEvidence() throws {
        var flow = try JSONDecoder().decode(ProductPipeline.self, from: Data(#"{"steps":[],"results":[]}"#.utf8))
        let template = ProductPipeline.Starter.bug.template(goal: "Filter hides projects")
        XCTAssertTrue(flow.configure(template, starting: true))
        XCTAssertFalse(flow.configure(template, starting: true))
        let sequence = flow.steps
        var agent = CodexSession(id: "work", agent: .codex)
        agent.usage = TokenUsage(input: 10, total: 10)
        let usage = try XCTUnwrap(ProductPipeline.Usage(agent))
        for step in sequence {
            XCTAssertTrue(flow.accept(step.id, evidence: "Test passed", usage: step == sequence.first ? usage : nil))
        }
        XCTAssertEqual(flow.sequence, sequence)
        XCTAssertTrue(flow.saveTemplate(named: "Regression"))
        XCTAssertFalse(flow.saveTemplate(named: " regression "))
        let saved = try XCTUnwrap(flow.templates?.first)
        XCTAssertTrue(flow.configure(saved, starting: true))
        XCTAssertFalse(flow.accept(flow.steps[0].id, evidence: "x", usage: usage))
        XCTAssertEqual(flow.steps.map(\.instruction), sequence.map(\.instruction))
        XCTAssertTrue(Set(flow.steps.map(\.id)).isDisjoint(with: sequence.map(\.id)))
        XCTAssertTrue(flow.results.isEmpty)
        XCTAssertEqual(flow.history?.first?.results.count, 3)
        XCTAssertEqual(flow, try JSONDecoder().decode(ProductPipeline.self, from: JSONEncoder().encode(flow)))
        flow.deleteTemplate(saved.id)
        XCTAssertEqual(flow.templates, [])
        XCTAssertEqual(flow.steps.count, 3)
    }

    func testEditingKeepsAcceptedStepsAndPauseAndRejectsBadCheckouts() throws {
        var flow = ProductPipeline()
        XCTAssertFalse(flow.configure(ProductPipeline.Starter.release.template(goal: ""), starting: true))
        XCTAssertTrue(flow.configure(ProductPipeline.Starter.feature.template(goal: ""), starting: true))
        let first = flow.steps[0]
        XCTAssertTrue(flow.accept(first.id, evidence: "Reviewed"))
        flow.pause("Waiting for design")
        let order = Array(flow.steps.reversed())
        XCTAssertTrue(flow.configure(.init("New goal", order), starting: false))
        XCTAssertEqual(flow.steps, order)
        XCTAssertEqual(flow.results.first?.step, first)
        XCTAssertEqual(flow.pauseReason, "Waiting for design")
        XCTAssertFalse(flow.configure(.init("Bad", [order[0],order[0]]), starting: false))
        XCTAssertFalse(flow.configure(.init("Bad", [.init(kind: .plan, instruction: " ")]), starting: false))
    }
}
