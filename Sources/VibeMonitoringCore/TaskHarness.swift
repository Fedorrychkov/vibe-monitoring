import Foundation
import Darwin

/// A green result belongs to one exact patch. Re-running any stage
/// invalidates all downstream decisions, even on failure or cancellation.
public struct TaskHarness: Sendable {
    public let work: TaskWorktree
    public private(set) var changes: ReviewSnapshot?
    public private(set) var test: Check?
    public private(set) var review: ReviewHarness?
    public var ready: Bool { test?.passed == true && review?.replies.isEmpty == false && review?.requestsChanges == false }
    public struct Check: Sendable {
        public let command: String
        public let status: Int32?
        public let log: String
        public var passed: Bool { status == 0 }
    }

    public init(work: TaskWorktree) async throws {
        self.work = work
        changes = try await work.snapshot()
    }

    mutating func adopt(_ verified: ReviewSnapshot) {
        changes = verified
        invalidate()
    }

    public mutating func invalidate() {
        test = nil
        review = nil
    }

    public mutating func implement(_ answer: String, paths: Set<String>) async throws {
        invalidate()
        changes = try await work.implement(answer, paths: paths, previous: changes)
    }

    public mutating func check(command: String, product: ProductBook, timeout: TimeInterval = 300) async throws {
        invalidate()
        guard let changes, product.id == work.product else { throw TaskWorktree.Failure.gate }
        let scratch = work.directory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        let export = scratch.appendingPathComponent("source")
        try fm.createDirectory(at: export, withIntermediateDirectories: false)
        try await work.export(to: export, expected: changes)
        let result = try await Self.run(command, at: export, timeout: timeout)
        try await work.verify(changes)
        test = result
        // Implementation is separate from the pipeline's read-only review.
        // Never auto-advance a manual gate or claim hosted CI success.
        if result.passed {
            review = ReviewHarness(product: product, goal: work.goal, snapshot: changes)
        }
    }

    public mutating func recordReview(_ answer: String, agent: LocalAssistant, request: String) async throws {
        guard let changes, test?.passed == true, review?.snapshot.fingerprint == changes.fingerprint,
              answer.utf8.count <= 64_000 else { throw TaskWorktree.Failure.gate }
        try await work.verify(changes)
        guard review?.record(answer, from: agent, input: request) == true else { throw TaskWorktree.Failure.gate }
    }

    public func accept(product: ProductBook, decision: String) async throws -> ProductBook.Note {
        let text = decision.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready, let changes, let review, !text.isEmpty, text.utf8.count <= 4000,
              product.id == work.product, product.folders.contains(work.source),
              changes.fingerprint == review.snapshot.fingerprint else { throw TaskWorktree.Failure.gate }
        try await work.stage(changes)
        return .init(kind: .decision, text: text,
                     source: "\(URL(fileURLWithPath: work.source).lastPathComponent) · \(work.branch) · staged on \(work.base.prefix(12)) · patch \(changes.fingerprint.prefix(16)) · local exit 0 · \(review.replies.map { $0.agent.rawValue }.joined(separator: " + "))")
    }

    // A nested sandbox-exec in SwiftPM fails inside our outer policy.
    // SwiftPM's native builder can run under that outer policy by itself.
    public static let swiftTest = "swift test -j 2 --disable-automatic-resolution --build-system native --disable-sandbox"

    public static func suggestions(_ files: [String]) -> [String] {
        let names = Set(files)
        var commands: [String] = []
        if names.contains("Package.swift") { commands.append(swiftTest) }
        if names.contains("package.json") {
            if names.contains("pnpm-lock.yaml") { commands.append("pnpm test") }
            else if names.contains("yarn.lock") { commands.append("yarn test") }
            else { commands.append("npm test --offline") }
        }
        if names.contains("scripts/test.sh") { commands.append("sh scripts/test.sh") }
        if names.contains("test.sh") { commands.append("sh test.sh") }
        if names.contains("gradlew") { commands.append("sh gradlew test --offline --max-workers=2") }
        if names.contains("pom.xml") { commands.append("mvn -o test") }
        if names.contains("pytest.ini") || names.contains("pyproject.toml") { commands.append("python3 -m pytest") }
        if names.contains("Cargo.toml") { commands.append("cargo test --offline -j 2") }
        if names.contains("go.mod") { commands.append("go test -p 2 ./...") }
        if names.contains("Makefile") { commands.append("make -j 2 test") }
        if files.contains(where: { $0.hasSuffix(".py") }) { commands.append("python3 -m unittest discover") }
        return commands
    }

    // macOS diff copies piped stdin to a hard-coded /tmp/diff.XXXXXXXX,
    // ignoring TMPDIR. Feed it the same bytes via a regular file in this run.
    // Keep the sandbox intact, including its ban on shared /tmp writes.
    private static func testTools(in scratch: String) throws -> String {
        let directory = URL(fileURLWithPath: scratch).appendingPathComponent("bin")
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let script = #"""
        #!/bin/sh
        set -eu
        prev= last=
        for arg do prev=$last; last=$arg; done
        if { [ "$prev" = - ] || [ "$last" = - ]; } && [ -p /dev/stdin ]; then
            input=$(/usr/bin/mktemp "$TMPDIR/diff.XXXXXXXX")
            trap '/bin/rm "$input"' EXIT
            /bin/cat > "$input"
            /usr/bin/diff "$@" < "$input"
        else
            exec /usr/bin/diff "$@"
        fi
        """#
        let path = directory.appendingPathComponent("diff")
        try Data(script.utf8).write(to: path)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        return directory.path
    }

    /// Direct argv from the user only. Never run model output as a command.
    /// This constrains writes and sockets, not reads. Only test trusted projects.
    private static func run(_ command: String, at cwd: URL, timeout: TimeInterval) async throws -> Check {
        let words = command.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first, command.utf8.count <= 1024, !command.contains("\0"), !first.hasPrefix("-"), !first.contains("=")
        else { throw TaskWorktree.Failure.gate }
        guard let canonical = realpath(cwd.deletingLastPathComponent().path, nil) else { throw TaskWorktree.Failure.storage }
        defer { free(canonical) }
        let scratch = String(cString: canonical)
        let child = Process()
        child.currentDirectoryURL = cwd
        child.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        var policy = """
            (version 1)
            (allow default)
            (deny network*)
            (deny file-write*)
            (allow file-write* (subpath (param "RUN")) (literal "/dev/null"))
            """
        var parameters = ["-D", "RUN=" + scratch]
        if command == swiftTest {
            // Foundation creates ephemeral replacement directories here even
            // with a private TMPDIR. Never grant writes to the whole temp root.
            guard let tmp = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw TaskWorktree.Failure.storage }
            defer { free(tmp) }
            parameters += ["-D", "TMP=" + String(cString: tmp)]
            policy += #"(allow file-write* (require-all (subpath (param "TMP")) (regex #"/T/TemporaryItems/NSIRD_swift-test_[A-Za-z0-9]+(/|$)")))"#
        }
        child.arguments = parameters + ["-p", policy, "/usr/bin/env"] + words
        child.qualityOfService = .utility
        let tools = try testTools(in: scratch)
        child.environment = ["HOME": scratch, "TMPDIR": scratch + "/", "CFFIXED_USER_HOME": scratch,
            "PWD": cwd.path, "PATH": tools + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "CI": "1", "LANG": "en_US.UTF-8", "GOMAXPROCS": "2", "SWIFTPM_MAXIMUM_CONCURRENT_OPERATIONS": "2"]
        let pipe = Pipe()
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = pipe
        child.standardError = pipe
        let reader = pipe.fileHandleForReading
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw TaskWorktree.Failure.git }
        let exited = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in exited.signal() }
        try Task.checkCancellation()
        try child.run()
        let pid = child.processIdentifier
        let group = getpgid(pid) == pid
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var data = Data(), buffer = [UInt8](repeating: 0, count: 8192)
        var truncated = false
        func drain() {
            for _ in 0..<32 {
                let count = read(fd, &buffer, 8192)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
                if data.count > 64_000 { data.removeFirst(data.count - 64_000); truncated = true }
            }
        }
        var expired = false
        // Avoid waitUntilExit on the cooperative pool. After an await it can
        // run a different thread's run loop and miss the exit notification.
        while exited.wait(timeout: .now()) != .success {
            drain()
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline {
                expired = true
                if child.isRunning { kill(group ? -pid : pid, SIGKILL) }
                break
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        drain()
        try Task.checkCancellation()
        let log = (truncated ? "… last 64 KB\n" : "") + String(decoding: data, as: UTF8.self)
        return Check(command: command, status: expired ? nil : child.terminationStatus, log: log)
    }
}
