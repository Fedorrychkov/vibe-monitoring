import XCTest
@testable import VibeMonitoringCore

final class ReviewHarnessTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Review sample " + UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("example.txt") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try git("init", "-q")
        try "before\n".write(to: file, atomically: true, encoding: .utf8)
        try git("add", "example.txt")
        try git("commit", "-qm", "start")
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func git(_ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", folder.path, "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid"] + args
        p.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }

    private func stage(_ text: String) throws {
        try text.write(to: file, atomically: true, encoding: .utf8)
        try git("add", "example.txt")
    }

    func testReadsOnlySelectedScopeAndChecksWhitespace() async throws {
        try stage("staged  \n")
        try "secret local edits".write(to: file, atomically: true, encoding: .utf8)
        let staged = try await ReviewSnapshot.read(folder: folder.path, scope: .staged)
        XCTAssertTrue(staged.patch.contains("+staged"))
        XCTAssertFalse(staged.patch.contains("secret"))
        XCTAssertTrue(staged.warnings.contains("whitespace"))
        let last = try await ReviewSnapshot.read(folder: folder.path, scope: .commit)
        XCTAssertTrue(last.patch.contains("+before"))
        XCTAssertFalse(last.patch.contains("staged"))
        XCTAssertTrue(last.warnings.isEmpty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "secret local edits")
    }

    func testRejectsEmptyOversizedAndBinaryPatches() async throws {
        for failure in [ReviewSnapshot.Failure.empty, .limit, .unsupported] {
            if failure == .limit { try stage(String(repeating: "large\n", count: 10000)) }
            if failure == .unsupported { try stage("a\0b") }
            do {
                _ = try await ReviewSnapshot.read(folder: folder.path, scope: .staged)
                XCTFail("Unexpectedly accepted \(failure)")
            } catch { XCTAssertEqual(error as? ReviewSnapshot.Failure, failure) }
        }
    }

    func testReplyCanOnlyAdvanceTheReviewedStepAfterExplicitDecision() async throws {
        var product = ProductBook(name: "Billing")
        product.folders = [folder.path]
        var flow = ProductPipeline()
        flow.add(.init(kind: .review, instruction: "Review tax rounding"))
        product.pipeline = flow
        try stage("rounded\n")
        let diff = try await ReviewSnapshot.read(folder: folder.path, scope: .staged)
        var run = ReviewHarness(product: product, goal: "Review rounding", snapshot: diff)
        let input = try XCTUnwrap(run.request)
        XCTAssertFalse(input.contains(folder.path))
        XCTAssertNil(run.saved("accept", in: product, latest: diff))
        XCTAssertFalse(run.record("answer", from: .codex, input: input + "extra"))
        XCTAssertTrue(run.record("Currency edge case", from: .codex, input: input))
        XCTAssertFalse(run.record("late reply", from: .codex, input: input))
        let second = try XCTUnwrap(run.request)
        XCTAssertTrue(second.contains("Currency edge case"))
        XCTAssertTrue(run.record("Test cents", from: .claude, input: second))
        XCTAssertNil(run.request)
        XCTAssertNil(run.saved(" ", in: product, latest: diff))
        XCTAssertEqual(product.pipeline?.steps.count, 1)
        let saved = try XCTUnwrap(run.saved("Check fractional amounts", in: product, latest: diff))
        XCTAssertTrue(saved.pipeline?.steps.isEmpty == true)
        XCTAssertNil(run.saved("again", in: saved, latest: diff))
        let result = try XCTUnwrap(saved.pipeline?.results.first?.evidence)
        XCTAssertTrue(result.contains("Codex + Claude Code"))
        XCTAssertFalse(result.contains("Currency edge case"))
        XCTAssertFalse(result.contains("rounded"))
        product.pipeline?.pause("wait")
        XCTAssertFalse(run.matches(product, latest: diff))
        product.pipeline?.pause(nil)
        try stage("new content\n")
        let changed = try await ReviewSnapshot.read(folder: folder.path, scope: .staged)
        XCTAssertNil(run.saved("stale", in: product, latest: changed))
    }

    func testStandaloneReviewKeepsOtherStepsAndOnlyStoresDecision() async throws {
        let diff = try await ReviewSnapshot.read(folder: folder.path, scope: .commit)
        var product = ProductBook(name: "Test")
        product.folders = [folder.path]
        var run = ReviewHarness(product: product, goal: "Check", snapshot: diff)
        XCTAssertTrue(run.record("private answer", from: .team, input: try XCTUnwrap(run.request)))
        let saved = try XCTUnwrap(run.saved("Fix it", in: product, latest: diff))
        XCTAssertEqual(saved.notes.first?.text, "Fix it")
        XCTAssertTrue(saved.notes.first?.source.contains(diff.fingerprint.prefix(16)) == true)
        XCTAssertNil(saved.pipeline)
        product.folders = []
        XCTAssertFalse(run.matches(product, latest: diff))
    }

    func testExternalDiffAndTextConversionAreNeverInvoked() async throws {
        let marker = folder.appendingPathComponent("called")
        let tool = folder.appendingPathComponent("external")
        try "#!/bin/sh\ntouch called\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        try git("config", "diff.external", "./external")
        try git("config", "diff.sample.textconv", "./external")
        try "*.txt diff=sample\n".write(to: folder.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try stage("new content\n")
        let snapshot = try await ReviewSnapshot.read(folder: folder.path, scope: .staged)
        XCTAssertTrue(snapshot.patch.contains("+new content"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testStaleCommitOrDetachedReviewCannotBeAccepted() async throws {
        var product = ProductBook(name: "Billing")
        product.folders = [folder.path]
        let diff = try await ReviewSnapshot.read(folder: folder.path, scope: .commit)
        var run = ReviewHarness(product: product, goal: "Review", snapshot: diff)
        try stage("new content\n")
        try git("commit", "-qm", "next")
        let newer = try await ReviewSnapshot.read(folder: folder.path, scope: .commit)
        XCTAssertFalse(run.matches(product, latest: newer))
        XCTAssertFalse(run.matches(ProductBook(name: "Billing"), latest: diff))
        XCTAssertTrue(run.record(String(repeating: "a", count: 64000), from: .codex, input: try XCTUnwrap(run.request)))
        XCTAssertFalse(run.record("over limit", from: .team, input: try XCTUnwrap(run.request)))
        XCTAssertNil(run.saved(String(repeating: "a", count: 4001), in: product, latest: diff))
        XCTAssertNil(run.saved("Old", in: product, latest: newer))
    }

    func testNestedFolderDoesNotIncludeParentRepository() async throws {
        let child = folder.appendingPathComponent("child")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        do {
            _ = try await ReviewSnapshot.read(folder: child.path, scope: .commit)
            XCTFail("Parent repository should not have been read")
        } catch { XCTAssertEqual(error as? ReviewSnapshot.Failure, .root) }
    }
}
