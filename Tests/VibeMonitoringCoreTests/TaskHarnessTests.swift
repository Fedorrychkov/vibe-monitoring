import XCTest
@testable import VibeMonitoringCore

final class TaskHarnessTests: XCTestCase {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Task sample " + UUID().uuidString)
    var source: URL { tmp.appendingPathComponent("original") }
    var file: URL { source.appendingPathComponent("name.txt") }
    var root: URL { tmp.appendingPathComponent("jobs") }
    var book = ProductBook(name: "Profile")
    let patch = """
    diff --git a/name.txt b/name.txt
    --- a/name.txt
    +++ b/name.txt
    @@ -1 +1 @@
    -before
    +after
    """
    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        book.folders = [source.path]
        try git("init", "-q")
        try "before\n".write(to: file, atomically: true, encoding: .utf8)
        try "grep -qx after name.txt || exit 1\necho passed\n".write(to: source.appendingPathComponent("test.sh"), atomically: true, encoding: .utf8)
        try git("add", ".")
        try git("commit", "-qm", "start")
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: tmp) }

    @discardableResult private func git(_ args: String...) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", source.path, "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid"] + args
        p.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
    }

    private func start() async throws -> TaskHarness {
        let work = try await TaskWorktree.create(root: root, product: book.id, source: source.path, goal: "Change the name")
        return try await TaskHarness(work: work)
    }
    private func reviewed() async throws -> TaskHarness {
        var task = try await start()
        try await task.implement(patch, paths: ["name.txt"])
        try await task.check(command: "sh test.sh", product: book)
        XCTAssertTrue(task.test?.passed == true, task.test?.log ?? "")
        let request = try XCTUnwrap(task.review?.request)
        try await task.recordReview("Checked", agent: .claude, request: request)
        return task
    }

    func testIsolatedThroughReviewAndExplicitAcceptance() async throws {
        let list = try git("worktree", "list")
        var task = try await start()
        let prompt = try await task.work.request(paths: ["name.txt"], feedback: "")
        XCTAssertTrue(prompt.contains("before"))
        XCTAssertFalse(prompt.contains("grep"))
        try await task.implement(patch, paths: ["name.txt"])
        XCTAssertTrue(try git("status", "--porcelain").isEmpty)
        XCTAssertEqual(try git("worktree", "list"), list)
        do { _ = try await task.accept(product: book, decision: "Go"); XCTFail() }
        catch { XCTAssertEqual(error as? TaskWorktree.Failure, .gate) }
        try await task.check(command: "sh test.sh", product: book)
        XCTAssertEqual(task.test?.log, "passed\n")
        XCTAssertFalse(task.ready)
        let request = try XCTUnwrap(task.review?.request)
        XCTAssertTrue(request.contains("+after"))
        try await task.recordReview("Looks good", agent: .codex, request: request)
        XCTAssertTrue(task.ready)
        let restored = try await TaskHarness(work: TaskWorktree.resume(root: root, product: book.id))
        XCTAssertEqual(restored.changes, task.changes)
        XCTAssertFalse(restored.ready)
        XCTAssertEqual(try String(contentsOf: file), "before\n")
        let note = try await task.accept(product: book, decision: "Name verified")
        XCTAssertEqual(note.text, "Name verified")
        XCTAssertEqual(try git("show", ":name.txt"), "after\n")
        XCTAssertEqual(try git("show", "HEAD:name.txt"), "before\n")
        try task.work.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: task.work.directory.path))
        XCTAssertEqual(try String(contentsOf: file), "after\n")
    }

    func testRejectsUnexpectedPathsAndLinksThenAddsTextFile() async throws {
        var task = try await start()
        let addition = """
        diff --git a/other.txt b/other.txt
        new file mode 100644
        --- /dev/null
        +++ b/other.txt
        @@ -0,0 +1 @@
        +value
        """
        for invalid in [patch, "No diff", addition.replacingOccurrences(of: "100644", with: "120000")] {
            do { try await task.implement(invalid, paths: ["other.txt"]); XCTFail() }
            catch { XCTAssertEqual(error as? TaskWorktree.Failure, .patch) }
            try await task.work.verify(nil)
        }
        try await task.implement(addition, paths: ["other.txt"])
        try await task.implement(patch, paths: ["name.txt"])
        XCTAssertTrue(task.changes?.patch.contains("+value") == true)
        XCTAssertTrue(task.changes?.patch.contains("+after") == true)
        XCTAssertFalse(TaskWorktree.allowed("../file"))
        XCTAssertFalse(TaskWorktree.allowed("sub/.GiT/config"))
    }

    func testDirtyBranchAndStalePatchCannotBeAccepted() async throws {
        let task = try await reviewed()
        try "human\n".write(to: file, atomically: true, encoding: .utf8)
        do { _ = try await task.accept(product: book, decision: "Reviewed"); XCTFail() }
        catch { XCTAssertEqual(error as? TaskWorktree.Failure, .dirty) }
        XCTAssertEqual(try String(contentsOf: file), "human\n")
        try "before\n".write(to: file, atomically: true, encoding: .utf8)
        try git("checkout", "-qb", "another")
        do { _ = try await task.accept(product: book, decision: "Reviewed"); XCTFail() }
        catch { XCTAssertEqual(error as? TaskWorktree.Failure, .stale) }
        try git("checkout", "-q", task.work.branch)
        try "changed\n".write(to: task.work.checkout.appendingPathComponent("name.txt"), atomically: true, encoding: .utf8)
        do { _ = try await task.accept(product: book, decision: "Reviewed"); XCTFail() }
        catch { XCTAssertEqual(error as? TaskWorktree.Failure, .stale) }
        XCTAssertTrue(try git("status", "--porcelain").isEmpty)
    }

    func testFailureTimeoutAndRetryInvalidateReview() async throws {
        var task = try await reviewed()
        try await task.check(command: "grep missing name.txt", product: book)
        XCTAssertEqual(task.test?.status, 1)
        XCTAssertFalse(task.ready)
        XCTAssertNil(task.review)
        try await task.check(command: "sleep 5", product: book, timeout: 0.1)
        XCTAssertNil(task.test?.status)
        try await task.check(command: "sh test.sh", product: book)
        XCTAssertNotNil(task.review)
        try await task.implement(patch.replacingOccurrences(of: "-before", with: "-after").replacingOccurrences(of: "+after", with: "+fixed"), paths: ["name.txt"])
        XCTAssertNil(task.test)
        XCTAssertNil(task.review)
    }

    func testChecksCannotWriteToDestinationOrPersistBuildOutput() async throws {
        var task = try await start()
        try await task.implement(patch, paths: ["name.txt"])
        try await task.check(command: "touch generated", product: book)
        XCTAssertTrue(task.test?.passed == true, task.test?.log ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: task.work.checkout.appendingPathComponent("generated").path))
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: target) }
        try await task.check(command: "touch \(target.path)", product: book)
        XCTAssertFalse(task.test?.passed == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testWrongProductAndMovedHeadBlockStaging() async throws {
        let task = try await reviewed()
        var other = ProductBook(name: "Other")
        other.folders = book.folders
        do { _ = try await task.accept(product: other, decision: "Go"); XCTFail() }
        catch { XCTAssertEqual(error as? TaskWorktree.Failure, .gate) }
        try git("commit", "--allow-empty", "-qm", "changed head")
        do { _ = try await task.accept(product: book, decision: "Go"); XCTFail() }
        catch { XCTAssertEqual(error as? TaskWorktree.Failure, .stale) }
        XCTAssertEqual(try String(contentsOf: file), "before\n")
    }

    func testIgnoredDestinationCollisionDoesNotReplaceUserFile() async throws {
        try "extra.txt\n".write(to: source.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try git("add", ".gitignore")
        try git("commit", "-qm", "ignore")
        let ignored = source.appendingPathComponent("extra.txt")
        try "private\n".write(to: ignored, atomically: true, encoding: .utf8)
        var task = try await start()
        let addition = """
        diff --git a/extra.txt b/extra.txt
        new file mode 100644
        --- /dev/null
        +++ b/extra.txt
        @@ -0,0 +1 @@
        +generated
        """
        try await task.implement(addition, paths: ["extra.txt"])
        try await task.check(command: "grep generated extra.txt", product: book)
        let request = try XCTUnwrap(task.review?.request)
        try await task.recordReview("Checked", agent: .codex, request: request)
        do { _ = try await task.accept(product: book, decision: "Go"); XCTFail() }
        catch { XCTAssertEqual(error as? TaskWorktree.Failure, .conflict) }
        XCTAssertEqual(try String(contentsOf: ignored), "private\n")
        XCTAssertTrue(try git("status", "--porcelain").isEmpty)
    }

    func testCancellationLeavesNoReviewAndCanRetry() async throws {
        var task = try await start()
        try await task.implement(patch, paths: ["name.txt"])
        let draft = task, product = book
        let job = Task {
            var run = draft
            try await run.check(command: "sleep 20", product: product)
        }
        try await Task.sleep(nanoseconds: 700_000_000)
        job.cancel()
        do { try await job.value; XCTFail() } catch is CancellationError {}
        try await task.check(command: "sh test.sh", product: book)
        XCTAssertTrue(task.test?.passed == true)
        XCTAssertFalse(task.ready)
    }

    func testPrivateWorktreeFromLinkedCheckoutAndStaleDiscard() async throws {
        let linked = tmp.appendingPathComponent("linked")
        try git("worktree", "add", "-qb", "feature", linked.path)
        let run = try await TaskWorktree.create(root: root, product: book.id, source: linked.path, goal: "Change label")
        XCTAssertEqual(run.branch, "feature")
        let before = try git("worktree", "list")
        try run.discard()
        let next = try await TaskWorktree.create(root: root, product: book.id, source: linked.path, goal: "New task")
        XCTAssertThrowsError(try run.discard())
        try await next.verify(nil)
        XCTAssertEqual(try git("worktree", "list"), before)
        try next.discard()
    }
}
