import XCTest
@testable import VibeMonitoringCore

final class TaskHarnessTests: XCTestCase {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Task sample " + UUID().uuidString)
    var source: URL { tmp.appendingPathComponent("original") }
    var file: URL { source.appendingPathComponent("name.txt") }
    var root: URL { tmp.appendingPathComponent("jobs") }
    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try git("init", "-q")
        try "before\n".write(to: file, atomically: true, encoding: .utf8)
        try "grep -q before name.txt && exit 0\ngrep -qx after name.txt || exit 1\necho passed\n".write(to: source.appendingPathComponent("test.sh"), atomically: true, encoding: .utf8)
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
        try await TaskHarness(work: TaskWorktree.create(root: root, source: source.path, goal: "Change the name"))
    }
    private func write(_ text: String, _ name: String = "name.txt", in folder: URL) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    private func edited(_ text: String = "after\n", _ name: String = "name.txt") async throws -> TaskHarness {
        var task = try await start()
        let result = try await task.work.edit(previous: nil) { folder in
            try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            return ""
        }
        task.adopt(result.0)
        return task
    }
    private func failure(_ action: () async throws -> Void) async -> TaskWorktree.Failure? {
        do { try await action(); return nil } catch { return error as? TaskWorktree.Failure }
    }

    func testPrivateCopyLeavesTheProjectAloneUntilApplied() async throws {
        let list = try git("worktree", "list")
        var task = try await edited()
        XCTAssertTrue(try git("status", "--porcelain").isEmpty)
        XCTAssertEqual(try git("worktree", "list"), list)
        try await task.check(command: "sh test.sh")
        XCTAssertEqual(task.test?.log, "passed\n")
        XCTAssertEqual(task.test?.outcome, .passed)
        let restored = try await TaskHarness(work: TaskWorktree.resume(root: root, id: task.work.id))
        XCTAssertEqual(restored.changes, task.changes)
        XCTAssertNil(restored.test)
        try await task.work.apply(XCTUnwrap(task.changes))
        XCTAssertEqual(try String(contentsOf: file), "after\n")
        XCTAssertTrue(try git("diff", "--cached").isEmpty)
        try task.work.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: task.work.directory.path))
    }

    func testApplyKeepsOtherUncommittedWorkAndRefusesTheSameFile() async throws {
        let task = try await edited(), changes = try XCTUnwrap(task.changes)
        try write("mine\n", "notes.txt", in: source)
        try write("echo changed\n", "test.sh", in: source)
        try git("add", "test.sh")
        try write("human\n", in: source)
        var problem = await failure { try await task.work.apply(changes) }
        XCTAssertEqual(problem, .overlap)
        XCTAssertEqual(try String(contentsOf: file), "human\n")
        try write("before\n", in: source)
        try await task.work.apply(changes)
        XCTAssertEqual(try String(contentsOf: file), "after\n")
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("notes.txt")), "mine\n")
        XCTAssertEqual(try git("diff", "--cached", "--name-only"), "test.sh\n")
        problem = await failure { try await task.work.apply(changes) }
        XCTAssertEqual(problem, .overlap)
    }

    func testApplyAfterUnrelatedCommitAndNotOnAnotherBranch() async throws {
        let task = try await edited(), changes = try XCTUnwrap(task.changes)
        try git("checkout", "-qb", "another")
        let problem = await failure { try await task.work.apply(changes) }
        XCTAssertEqual(problem, .branch)
        XCTAssertEqual(try String(contentsOf: file), "before\n")
        try git("checkout", "-q", task.work.branch)
        try write("new\n", "other.txt", in: source)
        try git("add", "."); try git("commit", "-qm", "unrelated")
        try await task.work.apply(changes)
        XCTAssertEqual(try git("status", "--porcelain"), " M name.txt\n")
    }

    func testBranchWorksWithAnyLocalWorkAndNeverMovesAnExistingOne() async throws {
        let task = try await edited(), changes = try XCTUnwrap(task.changes)
        try write("human\n", in: source)
        try git("add", "name.txt")
        let head = try git("rev-parse", "HEAD"), status = try git("status", "--porcelain")
        let name = try await task.work.saveBranch(changes, message: "Change the name")
        XCTAssertEqual(name, "agent/change-the-name")
        XCTAssertEqual(try git("show", name + ":name.txt"), "after\n")
        XCTAssertEqual(try git("rev-parse", name + "~1"), head)
        XCTAssertEqual(try git("log", "-1", "--format=%s", name), "Change the name\n")
        XCTAssertEqual(try git("status", "--porcelain"), status)
        XCTAssertEqual(try git("rev-parse", "HEAD"), head)
        let first = try git("rev-parse", name)
        let second = try await task.work.saveBranch(changes, message: "Again")
        XCTAssertEqual(second, name + "-2")
        XCTAssertEqual(try git("rev-parse", name), first)
    }

    func testBranchNames() {
        XCTAssertEqual(TaskWorktree.slug("Почини фильтр: проекты пропадают"), "pocini-filtr-proekty-propadaut")
        XCTAssertEqual(TaskWorktree.slug("Fix user's login (again)!"), "fix-users-login-again")
        XCTAssertEqual(TaskWorktree.slug("../.. ~^:"), "task")
        XCTAssertLessThanOrEqual(TaskWorktree.slug(String(repeating: "word ", count: 50)).count, 40)
    }

    func testLinksAndSubmodulesAreRejected() async throws {
        let task = try await start()
        let problem = await failure {
            _ = try await task.work.edit(previous: nil) { folder in
                try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("link").path, withDestinationPath: "/etc/hosts")
                return ""
            }
        }
        XCTAssertEqual(problem, .patch)
        try await task.work.verify(nil)
        XCTAssertFalse(TaskWorktree.allowed("../file"))
        XCTAssertFalse(TaskWorktree.allowed("sub/.GiT/config"))
    }

    func testChecksReportWhyTheyDidNotPass() async throws {
        var task = try await edited()
        try await task.check(command: "grep missing name.txt")
        XCTAssertEqual(task.test?.outcome, .failed)
        try await task.check(command: "sleep 5", timeout: 0.1)
        XCTAssertEqual(task.test?.outcome, .timedOut)
        try await task.check(command: "no-such-tool-here")
        XCTAssertEqual(task.test?.outcome, .blocked)
    }

    func testAnOldFailureIsNotBlamedOnTheChange() async throws {
        var task = try await edited()
        try await task.check(command: "grep missing name.txt")
        try await task.compareWithBase()
        XCTAssertEqual(task.test?.outcome, .failedBefore)
        try await task.check(command: "grep before name.txt")
        try await task.compareWithBase()
        XCTAssertEqual(task.test?.outcome, .failed)
    }

    func testPipedDiffUsesOnlyPrivateScratchAndPreservesExitStatus() async throws {
        try write("printf '%s\\n' \"$1\" | diff -u - name.txt\n", "test.sh", in: source)
        try git("commit", "-qam", "stdin regression")
        var task = try await edited()
        try await task.check(command: "sh test.sh after")
        XCTAssertEqual(task.test?.status, 0, task.test?.log ?? "")
        try await task.check(command: "sh test.sh before")
        XCTAssertEqual(task.test?.status, 1, task.test?.log ?? "")
        XCTAssertTrue(task.test?.log.contains("+after") == true)
    }

    func testChecksCannotWriteOutsideOrPersistBuildOutput() async throws {
        var task = try await edited()
        try await task.check(command: "touch generated")
        XCTAssertTrue(task.test?.passed == true, task.test?.log ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: task.work.checkout.appendingPathComponent("generated").path))
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: target) }
        try await task.check(command: "touch \(target.path)")
        XCTAssertEqual(task.test?.outcome, .blocked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    /// Installed packages are used read-only, tool caches land in the copy, workspace packages use the edited code.
    func testInstalledPackagesWithoutTouchingThem() async throws {
        let fm = FileManager.default, modules = source.appendingPathComponent("node_modules")
        try fm.createDirectory(at: modules.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try fm.createDirectory(at: modules.appendingPathComponent("@own"), withIntermediateDirectories: true)
        try fm.createDirectory(at: source.appendingPathComponent("packages/core"), withIntermediateDirectories: true)
        try write("library\n", "lib/value.txt", in: modules)
        try write("before\n", "packages/core/value.txt", in: source)
        try fm.createSymbolicLink(atPath: modules.appendingPathComponent("@own/core").path, withDestinationPath: "../../packages/core")
        try write("{}", "package.json", in: source)
        try write("node_modules\n", ".gitignore", in: source)
        try write("""
            grep -q library node_modules/lib/value.txt || exit 3
            grep -q after node_modules/@own/core/value.txt || exit 4
            mkdir node_modules/.vite || exit 5
            touch node_modules/lib/new 2>/dev/null && exit 6
            exit 0
            """, "test.sh", in: source)
        try git("add", "."); try git("commit", "-qm", "packages")
        var task = try await edited("after\n", "packages/core/value.txt")
        try await task.check(command: "sh test.sh")
        XCTAssertEqual(task.test?.status, 0, task.test?.log ?? "")
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: modules.path)), ["lib", "@own"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: modules.appendingPathComponent("lib").path), ["value.txt"])
    }

    func testDetectsChecksAndNodeFromNvm() async throws {
        func commitChecks() async throws -> [String] {
            try git("add", ".")
            try git("commit", "-qm", "check configuration")
            return try await TaskWorktree.projectInfo(source.path).checks
        }
        try write(#"{"scripts":{"test":"echo \"Error: no test specified\" && exit 1","typecheck":"tsc","start":"x"}}"#, "package.json", in: source)
        let initial = try await commitChecks()
        XCTAssertEqual(initial, ["npm run typecheck", "sh test.sh"])
        try write(#"{"scripts":{"test":"vitest"}}"#, "package.json", in: source)
        let changed = try await commitChecks()
        XCTAssertEqual(changed.first, "npm test")
        try write("lint:\n\ttrue\n", "Makefile", in: source)
        let withMake = try await commitChecks()
        XCTAssertFalse(withMake.contains("make -j 2 test"))

        let home = tmp.appendingPathComponent("home")
        for version in ["v18.20.8", "v22.14.0", "v9.1.0"] {
            let bin = home.appendingPathComponent(".nvm/versions/node/\(version)/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            XCTAssertTrue(FileManager.default.createFile(atPath: bin.appendingPathComponent("node").path, contents: nil, attributes: [.posixPermissions: 0o755]))
        }
        XCTAssertTrue(TaskTests.nodeFolder(for: source.path, home: home)?.contains("v22.14.0") == true)
        try write("18\n", ".nvmrc", in: source)
        XCTAssertTrue(TaskTests.searchPath(for: source.path, home: home).hasPrefix(home.path + "/.nvm/versions/node/v18.20.8/bin:"))
        XCTAssertNil(TaskTests.nodeFolder(for: source.path, home: tmp.appendingPathComponent("nobody")))
    }

    func testNewFileDoesNotReplaceAnIgnoredOne() async throws {
        try write("extra.txt\n", ".gitignore", in: source)
        try git("add", "."); try git("commit", "-qm", "ignore")
        let ignored = source.appendingPathComponent("extra.txt")
        var task = try await start()
        let result = try await task.work.edit(previous: nil) { folder in
            try "".write(to: folder.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
            try "generated\n".write(to: folder.appendingPathComponent("extra.txt"), atomically: true, encoding: .utf8)
            return ""
        }
        task.adopt(result.0)
        try "private\n".write(to: ignored, atomically: true, encoding: .utf8)
        let work = task.work
        let problem = await failure { try await work.apply(result.0) }
        XCTAssertEqual(problem, .conflict)
        XCTAssertEqual(try String(contentsOf: ignored), "private\n")
        XCTAssertTrue(try git("status", "--porcelain").isEmpty)
    }

    func testCancellationLeavesNoResultAndCanRetry() async throws {
        var task = try await edited()
        let draft = task
        let job = Task {
            var run = draft
            try await run.check(command: "sleep 20")
        }
        try await Task.sleep(nanoseconds: 700_000_000)
        job.cancel()
        do { try await job.value; XCTFail() } catch is CancellationError {}
        try await task.check(command: "sh test.sh")
        XCTAssertTrue(task.test?.passed == true)
    }

    func testTwoTasksInOneProjectAndCleanup() async throws {
        let linked = tmp.appendingPathComponent("linked")
        try git("worktree", "add", "-qb", "feature", linked.path)
        let run = try await TaskWorktree.create(root: root, source: linked.path, goal: "Change label")
        XCTAssertEqual(run.branch, "feature")
        let before = try git("worktree", "list")
        let next = try await TaskWorktree.create(root: root, source: linked.path, goal: "New task")
        let leftover = next.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: false)
        try run.discard()
        XCTAssertThrowsError(try run.discard())
        _ = try TaskWorktree.resume(root: root, id: next.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
        try await next.verify(nil)
        XCTAssertEqual(try git("worktree", "list"), before)
    }

    func testRecordsSurviveRestartAndAnInterruptedRunKeepsItsEdits() async throws {
        let files = AgentTaskFiles(root: root), task = try await edited()
        var first = AgentTask(folder: source.path, goal: "Change the name\nMore detail", agent: .codex, command: "")
        first.state = .running
        first.record(.init(task: task, phase: .testing, attempt: 1, message: "No check to run", summary: "Renamed"))
        var second = AgentTask(folder: source.path, goal: "Other", agent: .claude, command: "")
        second.state = .running
        try files.save(first); try files.save(second)
        try Data("broken".utf8).write(to: root.appendingPathComponent("x.json"))
        let loaded = files.load()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.first { $0.id == first.id }?.state, .ready)
        XCTAssertEqual(loaded.first { $0.id == first.id }?.summary, "Renamed")
        XCTAssertEqual(loaded.first { $0.id == second.id }?.state, .failed)
        XCTAssertEqual(first.commitMessage, "Change the name\n\nChange the name\nMore detail")
        files.remove(first.id)
        XCTAssertEqual(files.load().count, 1)
    }

    func testChecksMatchCommittedCopyEvenWithStagedAndUntrackedScripts() async throws {
        try write(#"{"scripts":{"typecheck":"tsc --noEmit"}}"#, "package.json", in: source)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("scripts"), withIntermediateDirectories: false)
        try write("true", "scripts/test.sh", in: source)
        try git("add", ".")
        try git("commit", "-qm", "add committed checks")
        try write(#"{"scripts":{"test":"node --test"}}"#, "package.json", in: source)
        try git("add", "package.json")
        try git("rm", "-q", "scripts/test.sh")
        try write("test: all", "Makefile", in: source)
        try write("untracked", "Package.swift", in: source)
        let info = await TaskProject.read(source.path)
        XCTAssertEqual(info?.checks, ["npm run typecheck", "sh scripts/test.sh", "sh test.sh"])
    }

    func testFolderSummaryBeforeStart() async throws {
        try write("mine\n", "notes.txt", in: source)
        let info = await TaskProject.read(source.path)
        XCTAssertEqual(info?.uncommitted, 1)
        XCTAssertEqual(info?.checks, ["sh test.sh"])
        let none = await TaskProject.read(tmp.path)
        XCTAssertNil(none)
    }

    private actor Progress {
        var events: [TaskAutomation.Update] = []
        func record(_ event: TaskAutomation.Update) { events.append(event) }
        var task: TaskHarness? { events.last?.task }
    }

    func testAutomationExploresManyFilesFixesTestsAndReviewsLargePatch() async throws {
        let task = try await start()
        let plan = TaskAutomation(agent: .codex, command: "sh test.sh", repairs: 2)
        let history = Progress()
        try await plan.run(task: task, authorize: {}, update: { await history.record($0) }) { input, directory, reviewing in
            let cwd = try XCTUnwrap(directory)
            if reviewing {
                XCTAssertTrue(input.contains("changes.diff"))
                let diff = try String(contentsOf: cwd.appendingPathComponent("changes.diff"))
                XCTAssertTrue(diff.contains("+after"))
                XCTAssertGreaterThan(diff.utf8.count, 42_000)
                XCTAssertFalse(FileManager.default.fileExists(atPath: cwd.appendingPathComponent(".git").path))
                return "REVIEWED\nLooks good."
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: cwd.appendingPathComponent(".git").path))
            let file = cwd.appendingPathComponent("name.txt")
            let retry = input.contains("Tests failed")
            XCTAssertEqual(try String(contentsOf: file), retry ? "almost\n" : "before\n")
            try (retry ? "after\n" : "almost\n").write(to: file, atomically: true, encoding: .utf8)
            if !retry {
                for n in 0..<18 {
                    try String(repeating: "text\n", count: 750).write(to: cwd.appendingPathComponent("data-\(n).txt"), atomically: true, encoding: .utf8)
                }
            }
            return "Updated files"
        }
        let latest = await history.task
        let result = try XCTUnwrap(latest)
        XCTAssertEqual(result.test?.outcome, .passed)
        XCTAssertEqual(result.review?.verdict, .clear)
        XCTAssertEqual(try String(contentsOf: file), "before\n")
        XCTAssertTrue(try git("status", "--porcelain").isEmpty)
        let events = await history.events
        XCTAssertEqual(events.last?.attempt, 2)
        try await result.work.apply(XCTUnwrap(result.changes))
        XCTAssertEqual(try git("status", "--porcelain").split(separator: "\n").count, 19)
    }

    func testAutomationRepairAfterReviewAndNoImplicitAcceptance() async throws {
        let history = Progress()
        let plan = TaskAutomation(agent: .claude, command: "sh test.sh", repairs: 1)
        try await plan.run(task: start(), authorize: {}, update: { await history.record($0) }) { input, directory, reviewing in
            if reviewing {
                return input.contains("+more coverage") ? "REVIEWED" : "REQUEST_CHANGES\nMissing test"
            }
            let cwd = try XCTUnwrap(directory)
            try "after\n".write(to: cwd.appendingPathComponent("name.txt"), atomically: true, encoding: .utf8)
            if input.contains("Missing test") {
                try "more coverage\n".write(to: cwd.appendingPathComponent("test.txt"), atomically: true, encoding: .utf8)
            }
            return "Implemented"
        }
        let events = await history.events
        XCTAssertEqual(events.filter { $0.phase == .reviewing && $0.task.test?.passed == true && $0.task.review == nil }.count, 2)
        XCTAssertEqual(events.last?.task.review?.verdict, .clear)
        XCTAssertTrue(try git("status", "--porcelain").isEmpty)
    }

    func testUnclearReviewKeepsTheResultWithoutAGreenSign() async throws {
        let history = Progress()
        let plan = TaskAutomation(agent: .codex, command: "sh test.sh", repairs: 1)
        try await plan.run(task: start(), authorize: {}, update: { await history.record($0) }) { _, directory, reviewing in
            if reviewing { return "Review incomplete. Unable to read patch." }
            try "after\n".write(to: XCTUnwrap(directory).appendingPathComponent("name.txt"), atomically: true, encoding: .utf8)
            return "Changed label"
        }
        let events = await history.events
        XCTAssertEqual(events.last?.phase, .finished)
        XCTAssertEqual(events.last?.task.review?.verdict, .unclear)
        var record = AgentTask(folder: source.path, goal: "Change the name", agent: .codex, command: "sh test.sh")
        for event in events { record.record(event) }
        XCTAssertFalse(record.isClean)
        XCTAssertEqual(record.summary, "Changed label")
    }

    func testWithoutACheckTheChangeIsStillReviewed() async throws {
        let history = Progress()
        try await TaskAutomation(agent: .claude, command: "", repairs: 2).run(task: start(), authorize: {}, update: { await history.record($0) }) { input, directory, reviewing in
            if reviewing { return "**REVIEWED**\nFine" }
            XCTAssertTrue(input.contains("no automatic check"))
            try "after\n".write(to: XCTUnwrap(directory).appendingPathComponent("name.txt"), atomically: true, encoding: .utf8)
            return "Done"
        }
        let task = await history.task
        XCTAssertNil(task?.test)
        XCTAssertEqual(task?.review?.verdict, .clear)
    }

    func testSendingBackContinuesFromTheEarlierEdits() async throws {
        let task = try await edited("after\nextra\n"), history = Progress()
        let plan = TaskAutomation(agent: .codex, command: "sh test.sh", repairs: 0, instructions: "Drop the extra line")
        try await plan.run(task: task, authorize: {}, update: { await history.record($0) }) { input, directory, reviewing in
            if reviewing { return "REVIEWED" }
            let file = try XCTUnwrap(directory).appendingPathComponent("name.txt")
            XCTAssertTrue(input.contains("Drop the extra line"))
            XCTAssertEqual(try String(contentsOf: file), "after\nextra\n")
            try "after\n".write(to: file, atomically: true, encoding: .utf8)
            return "Dropped"
        }
        let result = await history.task
        XCTAssertEqual(result?.test?.outcome, .passed)
        XCTAssertFalse(result?.changes?.patch.contains("extra") == true)
    }

    func testAbortedEditingPreservesPriorSnapshot() async throws {
        let task = try await edited()
        let plan = TaskAutomation(agent: .team, command: "sh test.sh", repairs: 2)
        do {
            try await plan.run(task: task, authorize: {}, update: { _ in }) { _, directory, _ in
                let cwd = try XCTUnwrap(directory)
                try "interrupted".write(to: cwd.appendingPathComponent("name.txt"), atomically: true, encoding: .utf8)
                throw CancellationError()
            }
            XCTFail()
        } catch is CancellationError {}
        try await task.work.verify(task.changes)
        XCTAssertTrue(try git("status", "--porcelain").isEmpty)
    }

    /// A refused write cannot be repaired by editing code, so no attempt is spent on it.
    func testSandboxRefusalGoesToReviewWithoutRepairs() async throws {
        let history = Progress()
        let plan = TaskAutomation(agent: .codex, command: "sh test.sh", repairs: 2)
        try await plan.run(task: start(), authorize: {}, update: { await history.record($0) }) { _, directory, reviewing in
            if reviewing { return "REVIEWED" }
            try "echo 'diff: -: Operation not permitted'\nexit 2\n".write(
                to: XCTUnwrap(directory).appendingPathComponent("test.sh"), atomically: true, encoding: .utf8)
            return "Updated"
        }
        let events = await history.events
        XCTAssertEqual(events.last?.attempt, 1)
        XCTAssertEqual(events.last?.task.test?.outcome, .blocked)
    }

    func testRepeatedFailureStopsAndCLIUsesRestrictedModes() async throws {
        let history = Progress()
        let plan = TaskAutomation(agent: .codex, command: "sh test.sh", repairs: 99)
        XCTAssertEqual(plan.repairs, 3)
        try await plan.run(task: start(), authorize: {}, update: { await history.record($0) }) { input, directory, reviewing in
            XCTAssertFalse(reviewing)
            let file = try XCTUnwrap(directory).appendingPathComponent("name.txt")
            let prior = try String(contentsOf: file)
            if input.contains("Repair") { XCTAssertTrue(prior.contains("broken")) }
            try ((prior == "before\n" ? "" : prior) + "broken\n").write(to: file, atomically: true, encoding: .utf8)
            return "Attempt"
        }
        let events = await history.events
        XCTAssertEqual(events.last?.attempt, 2)
        XCTAssertEqual(events.last?.task.test?.outcome, .failed)
        XCTAssertTrue(LocalAssistant.codex.workspaceArguments(reviewing: false).contains("workspace-write"))
        XCTAssertTrue(LocalAssistant.codex.workspaceArguments(reviewing: true).contains("read-only"))
        for agent in [LocalAssistant.claude, .team] {
            XCTAssertTrue(agent.workspaceArguments(reviewing: false).contains("--restricted"))
            XCTAssertFalse(agent.workspaceArguments(reviewing: true).joined().contains("Edit"))
        }
    }
}

extension TaskHarnessTests {
    func testRemoteTaskPinsReviewedHead() async throws {
        let info = try await TaskWorktree.projectInfo(source.path)
        try git("commit", "--allow-empty", "-qm", "changed after preview")
        let result = await failure {
            _ = try await TaskWorktree.create(root: root, source: source.path, goal: "test", expectedCommit: info.commit, expectedBranch: info.branch)
        }
        XCTAssertEqual(result, .stale)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}

extension TaskHarnessTests {
    /// Real private Git checkout, project check, review handoff and branch. Only the agent replies are fixtures.
    @MainActor func testTelegramVoiceDraftThroughHarnessToBranch() async throws {
        var c = TelegramDesk.Context()
        c.manage = true; c.branch = true; c.voice = true
        c.folders = [source.path]; c.agents = [.codex]
        let desk = TelegramDesk()
        func show(_ action: TelegramDesk.Output) throws -> TelegramPage {
            guard case .show(let p) = action else { throw TelegramAPI.Failure.unavailable }
            return p
        }
        let first = try show(desk.input("Change", reply: nil, dictated: true, context: c))
        _ = try show(desk.tap(first.rows.last![0].key, c))
        let draft = try show(desk.input("the name", reply: nil, dictated: true, context: c))
        let projects = try show(desk.tap(draft.rows[1][0].key, c))
        let agents = try show(desk.tap(projects.rows[0][0].key, c))
        guard case .prepare(let folder, let agent, let goal) = desk.tap(agents.rows[0][0].key, c) else { return XCTFail() }
        XCTAssertEqual(goal, "Change\nthe name")
        let info = try await TaskWorktree.projectInfo(folder)
        let plan = TelegramDesk.Plan(folder: folder, agent: agent, goal: goal, command: try XCTUnwrap(info.checks.first),
                                     branch: info.branch, commit: info.commit)
        let preview = try show(desk.prepared(plan, context: c))
        guard case .start(let approved) = desk.tap(preview.rows[0][0].key, c) else { return XCTFail() }
        var task = AgentTask(folder: approved.folder, goal: approved.goal, agent: approved.agent, command: approved.command)
        let work = try await TaskWorktree.create(root: root, id: task.id, source: task.folder, goal: task.goal,
                                                 expectedCommit: approved.commit, expectedBranch: approved.branch)
        let history = Progress()
        let automation = TaskAutomation(agent: task.agent, command: task.command, repairs: 1)
        try await automation.run(task: TaskHarness(work: work), authorize: {}, update: { await history.record($0) }) { _, cwd, reviewing in
            if reviewing { return "REVIEWED\nChecked." }
            try "after\n".write(to: XCTUnwrap(cwd).appendingPathComponent("name.txt"), atomically: true, encoding: .utf8)
            return "Updated."
        }
        let events = await history.events
        for event in events { task.record(event) }
        task.end(nil)
        XCTAssertTrue(task.isClean)
        c.tasks = [task]
        let alert = desk.alert(task: task, canReply: true)
        let card = try show(desk.tap(alert.rows[0][0].key, c))
        let save = try show(desk.tap(card.rows[1][0].key, c))
        guard case .save(task.id) = desk.tap(save.rows[0][0].key, c) else { return XCTFail() }
        let changes = try XCTUnwrap(events.last?.task.changes)
        let branch = try await work.saveBranch(changes, message: task.commitMessage)
        XCTAssertEqual(try git("show", branch + ":name.txt"), "after\n")
        XCTAssertEqual(try String(contentsOf: file), "before\n")
        XCTAssertTrue(try git("status", "--porcelain").isEmpty)
    }
}
