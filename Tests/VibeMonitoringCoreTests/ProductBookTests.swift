import XCTest
@testable import VibeMonitoringCore

final class ProductBookTests: XCTestCase {
    func testSavedToolsRemainSeparateFromAgentInput() {
        var product = ProductBook(name: "Orbit")
        product.toggleTool("Codex · MCP · ElevenLabs")
        XCTAssertEqual(product.tools?.count, 1)
        XCTAssertFalse(product.context.contains("ElevenLabs"))
        product.toggleTool("Codex · MCP · ElevenLabs")
        XCTAssertEqual(product.tools, [])
    }

    func testOneRepoAndAttributedContextSurviveReload() throws {
        var product = ProductBook(name: "Orbit")
        product.folders = ["/demo/projects/orbit-api", "/demo/home/.codex/worktrees/invoices/orbit-api"]
        product.notes.append(.init(kind: .idea, text: "Green theme", source: "Prototype"))
        let copy = try JSONDecoder().decode(ProductBook.self, from: JSONEncoder().encode(product))
        XCTAssertEqual(copy.roots(in: DemoData.worktrees()), ["/demo/projects/orbit-api"])
        XCTAssertEqual(copy.roots(in: nil).count, 2)
        XCTAssertEqual(copy.context, "Product: Orbit\n[Hypothesis] Green theme (source: Prototype)")
    }
}
