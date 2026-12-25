import XCTest
@testable import VibeMonitoringCore

final class PipelineTests: XCTestCase {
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
