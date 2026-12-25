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

extension ProductBookTests {
    func testFolderCreatesProductAndReopeningSelectsExistingWithoutOverwriting() throws {
        let result = try XCTUnwrap(ProductFolderImport(["/dev/app", "/dev/app", "/other/app"], in: []))
        XCTAssertEqual(result.added, 2)
        XCTAssertEqual(result.products.map(\.name), ["app", "app (2)"])
        XCTAssertEqual(result.selected, result.products.first?.id)
        var saved = result.products
        saved[1].notes = [.init(kind: .decision, text: "Keep it", source: "User")]
        let reopened = try XCTUnwrap(ProductFolderImport(["/other/app"], in: saved))
        XCTAssertEqual(reopened.selected, saved[1].id)
        XCTAssertEqual(reopened.products, saved)
        XCTAssertEqual(reopened.added, 0)
    }

    func testLinkBatchTargetsOnlyNamedProductAndRejectsStaleTarget() throws {
        let books = [ProductBook(name: "Other"), ProductBook(name: "App")]
        let result = try XCTUnwrap(ProductFolderImport(["/api", "/web", "/api"], in: books, target: books[1].id))
        XCTAssertEqual(result.products.map(\.folders), [[], ["/api", "/web"]])
        XCTAssertEqual(result.selected, books[1].id)
        XCTAssertEqual(result.added, 2)
        XCTAssertNil(ProductFolderImport(["/web"], in: books, target: UUID()))
        XCTAssertNil(ProductFolderImport(["/web", "relative"], in: books))
        XCTAssertNil(ProductFolderImport([], in: books))
    }
}
