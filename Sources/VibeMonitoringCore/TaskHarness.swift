import Foundation
import Darwin

/// A result belongs to one exact patch. Re-running any stage drops everything after it, even on failure or cancellation.
public struct TaskHarness: Sendable {
    public let work: TaskWorktree
    public private(set) var changes: ReviewSnapshot?
    public private(set) var test: Check?
    public private(set) var review: ReviewHarness?
    public struct Check: Codable, Equatable, Sendable {
        public enum Outcome: String, Codable, Sendable {
            case passed, failed, timedOut
            /// The command itself could not work here: a missing tool, or something the sandbox refuses.
            case blocked
            /// The same command fails without the change too, so it says nothing about the change.
            case failedBefore
        }
        public let command: String
        public let status: Int32?
        public let log: String
        public internal(set) var outcome: Outcome
        public var passed: Bool { outcome == .passed }
    }

    public init(work: TaskWorktree) async throws {
        self.work = work
        changes = try await work.snapshot()
    }

    mutating func adopt(_ verified: ReviewSnapshot) {
        changes = verified
        invalidate()
    }

    mutating func invalidate() {
        test = nil
        review = nil
    }

    mutating func check(command: String, timeout: TimeInterval = 600) async throws {
        invalidate()
        guard let changes else { throw TaskWorktree.Failure.gate }
        let result = try await run(command, timeout: timeout) { try await work.export(to: $0, expected: changes) }
        try await work.verify(changes)
        test = result
    }

    /// Only for a failed check: runs the command on the code from before the task.
    mutating func compareWithBase(timeout: TimeInterval = 600) async throws {
        guard let test, test.outcome == .failed else { return }
        let before = try await run(test.command, timeout: timeout) { try await work.exportBase(to: $0) }
        if before.outcome == .failed { self.test?.outcome = .failedBefore }
    }

    private func run(_ command: String, timeout: TimeInterval, export: (URL) async throws -> Void) async throws -> Check {
        let scratch = work.directory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        let copy = scratch.appendingPathComponent("source")
        try fm.createDirectory(at: copy, withIntermediateDirectories: false)
        try await export(copy)
        TaskTests.linkDependencies(from: work.source, to: copy, files: try await work.files())
        return try await Self.run(command, at: copy, path: TaskTests.searchPath(for: work.source), timeout: timeout)
    }

    mutating func openReview() throws {
        guard let changes else { throw TaskWorktree.Failure.gate }
        review = ReviewHarness(task: work.id, goal: work.goal, snapshot: changes)
    }

    mutating func recordReview(_ answer: String, agent: LocalAssistant, request: String) async throws {
        guard let changes, review?.snapshot.fingerprint == changes.fingerprint, answer.utf8.count <= 64_000 else { throw TaskWorktree.Failure.gate }
        try await work.verify(changes)
        guard review?.record(answer, from: agent, input: request) == true else { throw TaskWorktree.Failure.gate }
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
    private static func run(_ command: String, at cwd: URL, path: String, timeout: TimeInterval) async throws -> Check {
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
        if command == TaskTests.swift {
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
            "PWD": cwd.path, "PATH": tools + ":" + path,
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
        let status = expired ? nil : child.terminationStatus
        let outcome: Check.Outcome
        switch status {
        case nil: outcome = .timedOut
        case 0: outcome = .passed
        case 126, 127: outcome = .blocked
        // The sandbox refuses network and outside writes; no edit by the agent can fix that.
        default: outcome = ["Operation not permitted", "EPERM", "ENOTFOUND"].contains(where: log.contains) ? .blocked : .failed
        }
        return Check(command: command, status: status, log: log, outcome: outcome)
    }
}
