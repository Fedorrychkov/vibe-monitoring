import Foundation

/// A linked worktree of a private bare repository. Only object reads go to
/// the source repository. No source refs, worktree registration or hooks.
public struct TaskWorktree: Sendable {
    public enum Failure: String, LocalizedError {
        case root = "Choose a local Git root with a commit on a branch."
        case busy = "A merge or rebase is in progress in this project. Finish it, or save the result as a branch."
        case overlap = "You changed the same files after this task started. Save the result as a branch and merge it."
        case branch = "The project is on another branch now. Switch back, or save the result as a branch."
        case stale = "The branch, commit or worktree changed. Keep this diff for reference and start again."
        case storage = "Could not verify the private worktree. Check its folder in Finder."
        case git = "Git could not complete this operation. Check space, repository permissions and the worktree."
        case large = "This change exceeds the 16 MiB local diff budget. Exclude generated files or split the task."
        case unchanged = "The agent made no new text changes. Inspect the summary or refine the task."
        case limit = "This request is too large. Shorten the task."
        case path = "Choose regular text files inside the repository. Links, submodules and special paths are excluded."
        case patch = "The agent changed something other than regular text files: a link, permissions, a submodule or a binary file."
        case conflict = "The changes do not fit the project folder. A file with the same name may already exist there. Save the result as a branch."
        case inspect = "Git wrote to the project, but the result could not be verified. Check git status there. The private copy was kept."
        case gate = "This task has no changes to use yet."
        public var errorDescription: String? { rawValue }
    }

    // A memory guard for Git output, independent of the model's context.
    static let diffBudget = 16 * 1024 * 1024
    private struct Record: Codable, Equatable, Sendable {
        let id: UUID
        let source: String
        let branch: String
        let base: String
        let goal: String
    }
    private let record: Record
    public let directory: URL
    public var checkout: URL { directory.appendingPathComponent("work") }
    public var source: String { record.source }
    public var branch: String { record.branch }
    public var base: String { record.base }
    public var goal: String { record.goal }
    public var id: UUID { record.id }
    private var metadata: URL { directory.appendingPathComponent("task.json") }
    private var repo: URL { directory.appendingPathComponent("repo.git") }

    private static func git(_ path: String, _ args: [String], index: String? = nil,
                            limit: Int = 64_000, extra: [String: String] = [:]) async throws -> String {
        try Task.checkCancellation()
        var environment = ["GIT_NO_LAZY_FETCH": "1", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C",
                           "GIT_ALLOW_PROTOCOL": "", "GIT_LITERAL_PATHSPECS": "1"]
        if let index { environment["GIT_INDEX_FILE"] = index }
        environment.merge(extra) { _, new in new }
        let result = await GitRunner.execute("/usr/bin/git", ["--no-pager", "--no-optional-locks", "-C", path,
            "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "core.untrackedCache=false",
            "-c", "core.protectHFS=true", "-c", "submodule.recurse=false", "-c", "gc.auto=0"] + args,
            timeout: 45, environment: environment, outputLimit: limit, isolated: true)
        guard result.status != -2 else { if limit >= diffBudget { throw Failure.large }; throw Failure.limit }
        guard result.status == 0, !result.timedOut else { throw Failure.git }
        guard !result.output.contains("\u{fffd}") else { throw Failure.path }
        return result.output
    }

    private static func origin(_ source: String) async throws -> (String, String) {
        guard source.hasPrefix("/"), source != "/", !source.contains("\n"),
              FileManager.default.fileExists(atPath: source + "/.git") else { throw Failure.root }
        do {
            let ref = try await git(source, ["symbolic-ref", "HEAD"])
            let hash = try await git(source, ["rev-parse", "--verify", "HEAD^{commit}"])
            guard ref.hasPrefix("refs/heads/"), hash.count == 41 else { throw Failure.root }
            return (String(ref.dropFirst(11).dropLast()), String(hash.dropLast()))
        } catch { throw Failure.root }
    }

    /// Discover checks against the snapshot used to create a task. Read only the
    /// small set of known markers, ignoring symlinks, submodules and directories.
    static func projectInfo(_ source: String) async throws -> (branch: String, checks: [String], commit: String) {
        let (branch, base) = try await origin(source)
        let listing = try await git(source, ["ls-tree", "-z", base, "--"] + TaskTests.markers)
        let files = Set(listing.split(separator: "\0").compactMap { entry -> String? in
            guard entry.hasPrefix("100"), let tab = entry.firstIndex(of: "\t") else { return nil }
            return String(entry[entry.index(after: tab)...])
        })
        func contents(_ name: String) async -> String? {
            guard files.contains(name) else { return nil }
            return try? await git(source, ["cat-file", "blob", base + ":" + name], limit: 1_048_576)
        }
        let package = await contents("package.json")
        let makefile = await contents("Makefile")
        try Task.checkCancellation()
        return (branch, TaskTests.commands(names: files, package: package, makefile: makefile), base)
    }

    public static func create(root: URL, id: UUID = UUID(), source: String, goal: String, expectedCommit: String? = nil, expectedBranch: String? = nil) async throws -> Self {
        guard !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, goal.utf8.count <= 8000 else { throw Failure.limit }
        let (branch, base) = try await origin(source)
        if let expectedCommit, base != expectedCommit { throw Failure.stale }
        if let expectedBranch, branch != expectedBranch { throw Failure.branch }
        let path = root.appendingPathComponent(id.uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard !path.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: source).resolvingSymlinksInPath().path + "/")
        else { throw Failure.root }
        let run = Self(record: Record(id: id, source: source, branch: branch, base: base, goal: goal),
                       directory: path)
        try fm.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let objects = try await git(source, ["rev-parse", "--path-format=absolute", "--git-path", "objects"])
            guard objects.first == "/", !objects.dropLast().contains("\n") else { throw Failure.root }
            _ = try await git(path.path, ["init", "--bare", "--template=", "-q", run.repo.path])
            try Data(objects.utf8).write(to: run.repo.appendingPathComponent("objects/info/alternates"))
            _ = try await git(run.repo.path, ["worktree", "add", "--detach", "-q", run.checkout.path, base])
            try JSONEncoder().encode(run.record).write(to: run.metadata, options: .atomic)
            try run.validate()
            return run
        } catch {
            try? fm.removeItem(at: path)
            throw error
        }
    }

    public static func resume(root: URL, id: UUID) throws -> Self {
        let path = root.appendingPathComponent(id.uuidString)
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: path.appendingPathComponent("task.json")))
        guard record.id == id else { throw Failure.storage }
        let run = Self(record: record, directory: path)
        try run.validate()
        // An interrupted run can leave a disposable checkout behind.
        for item in try FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil)
            where !["work", "repo.git", "task.json"].contains(item.lastPathComponent) {
            try? FileManager.default.removeItem(at: item)
        }
        return run
    }

    private func validate() throws {
        for url in [directory, repo, checkout, metadata] {
            guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw Failure.storage }
        }
        let marker = try String(contentsOf: checkout.appendingPathComponent(".git"), encoding: .utf8)
        let actual = String(marker.dropFirst(8).dropLast())
        guard try JSONDecoder().decode(Record.self, from: Data(contentsOf: metadata)) == record,
              marker.hasPrefix("gitdir: /"), marker.hasSuffix("\n"),
              URL(fileURLWithPath: actual).resolvingSymlinksInPath().path ==
                repo.appendingPathComponent("worktrees/work").resolvingSymlinksInPath().path else { throw Failure.storage }
    }

    public func discard() throws {
        try validate()
        try FileManager.default.removeItem(at: directory)
    }

    private func git(_ args: [String], index: String? = nil, limit: Int = 64_000) async throws -> String {
        try validate()
        return try await Self.git(checkout.path, args, index: index, limit: limit)
    }

    public static func allowed(_ path: String) -> Bool {
        guard path.utf8.count <= 512, !path.contains("\\"), path.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !["", ".", "..", ".git", ".gitmodules", ".gitattributes"].contains($0.lowercased())
        }
    }

    public func files() async throws -> [String] {
        let list = try await git(["ls-files", "-s", "-z"], limit: 8_000_000)
        return list.split(separator: "\0").compactMap {
            guard $0.hasPrefix("100"), let tab = $0.firstIndex(of: "\t") else { return nil }
            let file = String($0[$0.index(after: tab)...])
            return Self.allowed(file) ? file : nil
        }
    }

    private static func validateChanges(_ raw: String) throws {
        let fields = raw.split(separator: "\0")
        guard !fields.isEmpty, fields.count.isMultiple(of: 2) else { throw Failure.patch }
        for i in stride(from: 0, to: fields.count, by: 2) {
            let modes = fields[i].split(separator: " ")
            guard modes.count == 5, allowed(String(fields[i+1])),
                  [":100644 100644", ":100755 100755", ":000000 100644", ":100644 000000", ":100755 000000"]
                    .contains(modes.prefix(2).joined(separator: " ")) else { throw Failure.patch }
        }
    }

    public func snapshot() async throws -> ReviewSnapshot? {
        try await snapshot(allowIgnored: false)
    }

    private func snapshot(allowIgnored: Bool) async throws -> ReviewSnapshot? {
        let others = allowIgnored ? ["ls-files", "--others", "--exclude-standard", "-z"] : ["ls-files", "--others", "-z"]
        guard try await git(["rev-parse", "HEAD"]) == base + "\n",
              try await git(["diff", "--no-ext-diff", "--no-textconv", "--name-only", "-z"]).isEmpty,
              try await git(others).isEmpty else { throw Failure.stale }
        let raw = try await git(["diff", "--cached", "--no-ext-diff", "--no-textconv", "--no-renames", "--raw", "-z", base, "--"], limit: Self.diffBudget)
        if raw.isEmpty { return nil }
        try Self.validateChanges(raw)
        return try await ReviewSnapshot.read(folder: checkout.path, scope: .staged, task: true)
    }

    public func verify(_ expected: ReviewSnapshot?) async throws {
        let latest = try await snapshot()
        guard latest == expected, latest?.fingerprint == expected?.fingerprint else { throw Failure.stale }
    }

    /// Each agent gets a disposable worktree. Only validated Git text deltas
    /// enter the durable task. A stopped agent cannot corrupt a prior pass.
    func edit(previous: ReviewSnapshot?, operation: @Sendable (URL) async throws -> String) async throws -> (ReviewSnapshot, String) {
        try await verify(previous)
        let scratch = directory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: scratch) }
        let draft = try await Self.create(root: scratch, source: source, goal: goal)
        guard draft.base == base, draft.branch == branch else { throw Failure.stale }
        let patch = scratch.appendingPathComponent("proposal.diff")
        if let previous {
            try Data(previous.patch.utf8).write(to: patch)
            _ = try await draft.git(["apply", "--index", "--whitespace=nowarn", patch.path])
        }
        let before = try await draft.git(["write-tree"]).trimmingCharacters(in: .newlines)
        let reply = try await operation(draft.checkout)
        try Task.checkCancellation()
        guard try await draft.git(["rev-parse", "HEAD"]) == base + "\n" else { throw Failure.stale }
        _ = try await draft.git(["add", "--all", "--", "."])
        let args = ["diff", "--cached", "--no-ext-diff", "--no-textconv", "--no-renames", "--full-index"]
        let raw = try await draft.git(args + ["--raw", "-z", before, "--"], limit: Self.diffBudget)
        guard !raw.isEmpty else { throw Failure.unchanged }
        try Self.validateChanges(raw)
        guard let proposal = try await draft.snapshot(allowIgnored: true) else { throw Failure.unchanged }
        let delta = try await draft.git(args + ["-p", before, "--"], limit: 2 * Self.diffBudget)
        try Data(delta.utf8).write(to: patch, options: .atomic)
        try await verify(previous)
        _ = try await git(["apply", "--index", "--whitespace=nowarn", patch.path])
        // An applied result must be published even when Stop races with Git.
        return try await Task.detached(priority: .utility) {
            guard let actual = try await snapshot(), actual.fingerprint == proposal.fingerprint else { throw Failure.stale }
            return (actual, reply)
        }.value
    }

    func export(to location: URL, expected: ReviewSnapshot) async throws {
        try await verify(expected)
        _ = try await git(["checkout-index", "--all", "--prefix=" + location.path + "/"])
    }

    /// The project as it was before the task, to tell an old failure from a new one.
    func exportBase(to location: URL) async throws {
        let index = directory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: index) }
        _ = try await git(["read-tree", base], index: index.path)
        _ = try await git(["checkout-index", "--all", "--prefix=" + location.path + "/"], index: index.path)
    }

    private static func names(_ output: String) -> Set<String> { Set(output.split(separator: "\0").map(String.init)) }

    private func touched() async throws -> Set<String> {
        Self.names(try await git(["diff", "--cached", "--no-ext-diff", "--no-renames", "--name-only", "-z", base, "--"], limit: Self.diffBudget))
    }

    /// Puts the change into the project folder as ordinary unstaged edits. Other uncommitted work and the index stay
    /// as they are, so a file the user touched since the task's commit refuses the whole change.
    public func apply(_ expected: ReviewSnapshot) async throws {
        try await verify(expected)
        let file = directory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(expected.patch.utf8).write(to: file)
        let (ref, _) = try await Self.origin(source)
        guard ref == branch else { throw Failure.branch }
        let admin = try await Self.git(source, ["rev-parse", "--absolute-git-dir"]).trimmingCharacters(in: .newlines)
        let operations = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply", "sequencer", "index.lock"]
        guard !operations.contains(where: { FileManager.default.fileExists(atPath: admin + "/" + $0) }) else { throw Failure.busy }
        let paths = try await touched()
        for scope in [[], ["--cached"]] {
            let changed = try await Self.git(source, ["diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--name-only", "-z"] + scope + [base, "--"], limit: Self.diffBudget)
            guard Self.names(changed).isDisjoint(with: paths) else { throw Failure.overlap }
        }
        let apply = ["apply", "--whitespace=nowarn"]
        do { _ = try await Self.git(source, apply + ["--check", file.path]) } catch Failure.git { throw Failure.conflict }
        do {
            _ = try await Self.git(source, apply + [file.path])
            _ = try await Self.git(source, apply + ["--check", "--reverse", file.path])
        } catch { throw Failure.inspect }
    }

    /// One commit on a new branch. The folder, its index and the current branch are not touched, so this works
    /// with any uncommitted work. Returns the branch name.
    public func saveBranch(_ expected: ReviewSnapshot, message: String) async throws -> String {
        try await verify(expected)
        let file = directory.appendingPathComponent(UUID().uuidString)
        let index = directory.appendingPathComponent(UUID().uuidString)
        defer { for item in [file, index] { try? FileManager.default.removeItem(at: item) } }
        try Data(expected.patch.utf8).write(to: file)
        let tree = try await git(["write-tree"])
        _ = try await Self.git(source, ["read-tree", base], index: index.path)
        _ = try await Self.git(source, ["apply", "--cached", "--whitespace=nowarn", file.path], index: index.path)
        guard try await Self.git(source, ["write-tree"], index: index.path) == tree else { throw Failure.conflict }
        let commit = try await Self.git(source, ["commit-tree", tree.trimmingCharacters(in: .newlines), "-p", base, "-m", message],
                                        extra: await author()).trimmingCharacters(in: .newlines)
        let name = "agent/" + Self.slug(goal)
        for number in 1...50 {
            let candidate = number == 1 ? name : "\(name)-\(number)"
            // The zero hash means "create only": an existing branch is never moved.
            let created = try? await Self.git(source, ["update-ref", "refs/heads/" + candidate, commit, String(repeating: "0", count: 40)])
            if created != nil { return candidate }
            try Task.checkCancellation()
        }
        throw Failure.git
    }

    /// The commit carries the user's own Git identity, read from their configuration.
    private func author() async -> [String: String] {
        let git = GitRunner()
        func value(_ key: String, _ fallback: String) async -> String {
            let result = await git.run(["-C", source, "config", "--get", key])
            let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return result.status == 0 && !text.isEmpty ? text : fallback
        }
        let name = await value("user.name", "VibeMonitoring"), email = await value("user.email", "vibemonitoring@localhost")
        return ["GIT_AUTHOR_NAME": name, "GIT_AUTHOR_EMAIL": email, "GIT_COMMITTER_NAME": name, "GIT_COMMITTER_EMAIL": email]
    }

    static func slug(_ goal: String) -> String {
        let latin = goal.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? goal
        let words = latin.lowercased().unicodeScalars.map { scalar -> Character in
            scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : scalar.properties.isAlphabetic || scalar == "'" || scalar == "\u{2b9}" || scalar == "\u{2ba}" ? "\0" : " "
        }.filter { $0 != "\0" }
        var result = ""
        for word in String(words).split(separator: " ") {
            guard result.count + word.count < 40 else { break }
            result += (result.isEmpty ? "" : "-") + word
        }
        return result.isEmpty ? "task" : result
    }
}
