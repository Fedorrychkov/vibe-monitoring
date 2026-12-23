import Foundation
import XCTest
@testable import VibeMonitoringCore

final class GitHubTests: XCTestCase {
    let sha = String(repeating: "a", count: 40)
    let other = String(repeating: "b", count: 40)
    let origin = GitHubRepository(origin: "git@github.com:Org/project.git")!
    var target: GitHubCommit { GitHubCommit(repository: origin, sha: sha)! }

    func testOnlyCanonicalOriginsAndFullCommitIDs() {
        for url in ["https://github.com/Org/project/", "git@github.com:Org/project.git", "ssh://git@github.com/Org/project.git"] {
            XCTAssertEqual(GitHubRepository(origin: url), origin)
        }
        for url in ["https://github.com.evil.example/o/r", "git@other.example:Org/project", "https://github.com/a/b/c",
                    "https://github.com/../project", "https://user@github.com/Org/project", "https://github.com/o/p?test",
                    "https://github.com/o/p#bad", "file:///tmp/checkout", "https://github.com/o/p\nextra"] {
            XCTAssertNil(GitHubRepository(origin: url))
        }
        for invalid in ["main", "deadbeef", String(repeating: "0", count: 40), String(repeating: "z", count: 40)] {
            XCTAssertNil(GitHubCommit(repository: origin, sha: invalid))
        }
        XCTAssertEqual(target.pullURL(42)?.absoluteString, "https://github.com/Org/project/pull/42")
        XCTAssertEqual(target.checksURL?.absoluteString, "https://github.com/Org/project/commit/\(sha)/checks")
        XCTAssertNotEqual(target, GitHubCommit(repository: origin, sha: other))
        XCTAssertNotEqual(target, GitHubCommit(repository: GitHubRepository(origin: "git@github.com:other/project")!, sha: sha))
    }

    private func payload(_ state: String? = "FAILURE", repo: String = "org/PROJECT", oid: String? = nil,
                         pulls: [[String: Any]] = [], partial: Bool = false) throws -> Data {
        var object: [String: Any] = ["oid": oid ?? sha,
            "associatedPullRequests": ["nodes": pulls, "pageInfo": ["hasNextPage": partial]]]
        if let state { object["statusCheckRollup"] = ["state": state, "contexts": ["totalCount": 3]] }
        return try JSONSerialization.data(withJSONObject: ["data": ["repository": ["nameWithOwner": repo, "object": object]]])
    }

    func testOnlyMatchingHeadOrMergedCommitCanShowPR() throws {
        func pull(_ number: Int, _ head: String, _ repository: String, _ state: String) -> [String: Any] {
            ["number": number, "headRefOid": head, "baseRepository": ["nameWithOwner": repository],
             "state": state, "mergeCommit": ["oid": sha], "isDraft": false, "reviewDecision": "APPROVED"]
        }
        let data = try payload(pulls: [pull(1, sha, "Org/project", "OPEN"), pull(2, other, "Org/project", "OPEN"),
                                       pull(3, sha, "Fork/project", "OPEN"), pull(4, other, "Org/project", "MERGED")], partial: true)
        let result = try GitHubClient.parse(data, for: target)
        XCTAssertEqual(result.checks, .failure)
        XCTAssertEqual(result.pulls.map(\.id), [1, 4])
        XCTAssertEqual(result.pulls.first?.review, "Approved")
        XCTAssertEqual(result.pulls.last?.state, "Merged")
        XCTAssertTrue(result.truncated)
    }

    func testAbsentChecksWrongCommitAndPartialGraphQLNeverAppearGreen() throws {
        XCTAssertEqual(try GitHubClient.parse(payload(nil), for: target).checks, .none)
        XCTAssertEqual(try GitHubClient.parse(payload("SOMETHING_NEW"), for: target).checks, .unknown)
        XCTAssertThrowsError(try GitHubClient.parse(payload("SUCCESS", repo: "other/project"), for: target))
        XCTAssertThrowsError(try GitHubClient.parse(payload("SUCCESS", oid: other), for: target))
        let missing = Data(#"{"data":{"repository":{"nameWithOwner":"Org/project","object":null}}}"#.utf8)
        XCTAssertThrowsError(try GitHubClient.parse(missing, for: target)) { XCTAssertEqual($0 as? GitHubIssue, .missingCommit) }
        let denied = Data(#"{"errors":[{"message":"denied"}],"data":{"repository":null}}"#.utf8)
        XCTAssertThrowsError(try GitHubClient.parse(denied, for: target)) { XCTAssertEqual($0 as? GitHubIssue, .unavailable) }
    }

    func testRefreshCadenceAndStaleResultsAfterFailure() throws {
        let start = Date()
        var reading = GitHubReading()
        XCTAssertTrue(reading.due(at: start))
        let pending = try GitHubClient.parse(payload("PENDING"), for: target, now: start)
        reading.record(.success(pending), at: start)
        XCTAssertFalse(reading.due(at: start.addingTimeInterval(119)))
        XCTAssertTrue(reading.due(at: start.addingTimeInterval(120)))
        reading.record(.failure(.timeout), at: start.addingTimeInterval(120))
        XCTAssertEqual(reading.report?.checks, .pending)
        XCTAssertEqual(reading.issue, .timeout)
        XCTAssertTrue(pending.isStale(at: start.addingTimeInterval(300)))
        XCTAssertFalse(reading.due(at: start.addingTimeInterval(419)))
        XCTAssertTrue(reading.due(at: start.addingTimeInterval(420)))
        let recovered = try GitHubClient.parse(payload("SUCCESS"), for: target, now: start.addingTimeInterval(420))
        reading.record(.success(recovered), at: recovered.checked)
        XCTAssertNil(reading.issue)
        XCTAssertEqual(reading.report?.checks, .success)
        XCTAssertFalse(reading.due(at: recovered.checked.addingTimeInterval(239)))
        XCTAssertTrue(reading.due(at: recovered.checked.addingTimeInterval(240)))
    }
}
