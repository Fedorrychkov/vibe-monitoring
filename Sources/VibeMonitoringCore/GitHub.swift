import Foundation

/// Only canonical github.com origins are eligible. No credential-bearing URL,
/// path, branch name or raw Git config value reaches the GitHub client.
public struct GitHubRepository: Hashable, Sendable {
    public let owner: String
    public let name: String
    public var slug: String { "\(owner)/\(name)" }

    public init?(origin: String) {
        let prefixes = ["https://github.com/", "git@github.com:", "ssh://git@github.com/"]
        guard let prefix = prefixes.first(where: { origin.lowercased().hasPrefix($0) }) else { return nil }
        var path = String(origin.dropFirst(prefix.count))
        if path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix(".git") { path.removeLast(4) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 100 }),
              parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) })
        else { return nil }
        owner = String(parts[0])
        name = String(parts[1])
    }
}

public struct GitHubCommit: Hashable, Sendable {
    public let repository: GitHubRepository
    public let sha: String

    public init?(repository: GitHubRepository, sha: String) {
        guard sha.utf8.count == 40, sha.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              sha.contains(where: { $0 != "0" }) else { return nil }
        self.repository = repository
        self.sha = sha.lowercased()
    }

    public var checksURL: URL? { URL(string: "https://github.com/\(repository.slug)/commit/\(sha)/checks") }
    public func pullURL(_ number: Int) -> URL? { URL(string: "https://github.com/\(repository.slug)/pull/\(number)") }
}

public struct GitHubReport: Sendable {
    public enum Checks: String, Sendable {
        case success = "SUCCESS", failure = "FAILURE", error = "ERROR", pending = "PENDING", expected = "EXPECTED"
        case none, unknown
    }
    public struct Pull: Identifiable, Sendable {
        public let id: Int
        public let state: String
        public let review: String?
    }
    public let checked: Date
    public let checks: Checks
    public let count: Int
    public let pulls: [Pull]
    public let truncated: Bool

    public func isStale(at now: Date) -> Bool { now.timeIntervalSince(checked) >= 300 || now < checked }

    public static func demo(pending: Bool) -> Self {
        Self(checked: Date(), checks: pending ? .pending : .success, count: 3,
             pulls: pending ? [Pull(id: 42, state: "Open", review: "Review required")] : [], truncated: false)
    }
}

public enum GitHubIssue: Error, Sendable, Equatable {
    case missingCLI, unavailable, missingCommit, timeout, invalidResponse
}

public enum GitHubClient {
    // All values are sent as GraphQL variables. No interpolated query text.
    static let query = """
    query VibeChecks($owner: String!, $name: String!, $oid: GitObjectID!) {
      repository(owner: $owner, name: $name) {
        nameWithOwner
        object(oid: $oid) {
          ... on Commit {
            oid
            statusCheckRollup { state contexts(first: 1) { totalCount } }
            associatedPullRequests(first: 20) {
              pageInfo { hasNextPage }
              nodes {
                number state isDraft reviewDecision headRefOid
                baseRepository { nameWithOwner }
                mergeCommit { oid }
              }
            }
          }
        }
      }
    }
    """

    public static func fetch(_ commit: GitHubCommit) async throws -> GitHubReport {
        let paths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/opt/local/bin/gh", "/usr/bin/gh"]
        guard let executable = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw GitHubIssue.missingCLI
        }
        try Task.checkCancellation()
        let result = await GitRunner.execute(executable, ["api", "graphql", "--hostname", "github.com",
            "-f", "query=" + query, "-f", "owner=" + commit.repository.owner, "-f", "name=" + commit.repository.name,
            "-f", "oid=" + commit.sha], timeout: 15, environment: [
                "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1",
                "GH_NO_ANALYTICS": "1", "GH_PAGER": "cat"
            ])
        try Task.checkCancellation()
        guard !result.timedOut else { throw GitHubIssue.timeout }
        guard result.status == 0 else { throw GitHubIssue.unavailable }
        return try parse(Data(result.output.utf8), for: commit)
    }

    private struct Response: Decodable {
        struct DataField: Decodable { let repository: Repository? }
        struct Repository: Decodable { let nameWithOwner: String; let object: Commit? }
        struct Commit: Decodable {
            let oid: String
            let statusCheckRollup: Rollup?
            let associatedPullRequests: Connection
        }
        struct Rollup: Decodable {
            struct Contexts: Decodable { let totalCount: Int }
            let state: String
            let contexts: Contexts
        }
        struct Connection: Decodable {
            struct Page: Decodable { let hasNextPage: Bool }
            let nodes: [Pull]
            let pageInfo: Page
        }
        struct Pull: Decodable {
            struct Base: Decodable { let nameWithOwner: String }
            struct Merge: Decodable { let oid: String }
            let number: Int
            let state, headRefOid: String
            let isDraft: Bool
            let reviewDecision: String?
            let baseRepository: Base?
            let mergeCommit: Merge?
        }
        struct Failure: Decodable {}
        let errors: [Failure]?
        let data: DataField?
    }

    static func parse(_ data: Data, for target: GitHubCommit, now: Date = Date()) throws -> GitHubReport {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw GitHubIssue.invalidResponse }
        guard response.errors?.isEmpty != false, let repository = response.data?.repository else { throw GitHubIssue.unavailable }
        let slug = target.repository.slug.lowercased()
        guard repository.nameWithOwner.lowercased() == slug else { throw GitHubIssue.invalidResponse }
        guard let commit = repository.object else { throw GitHubIssue.missingCommit }
        guard commit.oid == target.sha else { throw GitHubIssue.invalidResponse }
        let rollup = commit.statusCheckRollup
        let count = rollup?.contexts.totalCount ?? 0
        let checks = count == 0 ? GitHubReport.Checks.none : GitHubReport.Checks(rawValue: rollup?.state ?? "") ?? .unknown
        let connection = commit.associatedPullRequests
        let pulls = connection.nodes.compactMap { pr -> GitHubReport.Pull? in
            guard pr.number > 0, pr.baseRepository?.nameWithOwner.lowercased() == slug,
                  pr.headRefOid == target.sha || (pr.state == "MERGED" && pr.mergeCommit?.oid == target.sha)
            else { return nil }
            let state: String
            switch pr.state {
            case "OPEN": state = pr.isDraft ? "Draft" : "Open"
            case "MERGED": state = "Merged"
            case "CLOSED": state = "Closed"
            default: state = "Unknown"
            }
            let review: String?
            switch pr.reviewDecision {
            case "APPROVED": review = "Approved"
            case "CHANGES_REQUESTED": review = "Changes requested"
            case "REVIEW_REQUIRED": review = "Review required"
            default: review = nil
            }
            return GitHubReport.Pull(id: pr.number, state: state, review: review)
        }
        return GitHubReport(checked: now, checks: checks, count: count, pulls: pulls, truncated: connection.pageInfo.hasNextPage)
    }
}

/// One entry per origin and full SHA. Keep the last reading on transient errors.
public struct GitHubReading: Sendable {
    public private(set) var report: GitHubReport?
    public private(set) var issue: GitHubIssue?
    public private(set) var attempted: Date?
    public init() {}

    public mutating func record(_ result: Result<GitHubReport, GitHubIssue>, at now: Date = Date()) {
        attempted = now
        switch result {
        case .success(let value): report = value; issue = nil
        case .failure(let failure): issue = failure
        }
    }

    public func due(at now: Date) -> Bool {
        guard let attempted, attempted <= now else { return true }
        let seconds: TimeInterval
        if issue != nil { seconds = 300 }
        else if report?.checks == .pending || report?.checks == .expected { seconds = 120 }
        else { seconds = 240 }
        return now.timeIntervalSince(attempted) >= seconds
    }
}
