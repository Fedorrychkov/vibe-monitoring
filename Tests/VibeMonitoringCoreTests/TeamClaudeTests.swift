import Foundation
import SQLite3
import XCTest
@testable import VibeMonitoringCore

final class TeamClaudeTests: XCTestCase {
    private let fixture = """
    Example → demo.invalid

    ▶ Work account    5h   4% ↻10m    7d  59% ↻2d   fable 100%  1 reset 2d left, not usable yet
      Missing         5h    -        7d   0%
      Offline         5h    -        7d    -        disabled
      Backup          5h  90% ↻2h    7d  64% ↻10h   fable   2%  reserved
      Other           5h   0%        7d  90% ↻44h   7d spent
      Busy            5h  70% ↻now   7d  20% ↻13h   limited ↻1h

    over 7d you used 732 requests, 12.4M tokens — 3.2% of the pool
    """

    func testPoolParsesMeterResetsFlagsAndOwnUsage() throws {
        let now = Date()
        let report = try XCTUnwrap(TeamClaudeReport(output: Data(fixture.utf8), now: now))
        XCTAssertEqual(report.accounts.count, 6)
        XCTAssertEqual(report.unflagged, 2)
        XCTAssertTrue(report.low)
        let first = report.accounts[0]
        XCTAssertTrue(first.current)
        XCTAssertEqual(first.name, "Work account")
        XCTAssertEqual(first.hourly.percent, 4)
        XCTAssertEqual(first.hourly.reset, "↻10m")
        XCTAssertEqual(first.weekly.percent, 59)
        XCTAssertEqual(first.weekly.reset, "↻2d")
        XCTAssertEqual(first.fable, 100)
        XCTAssertNil(first.status)
        XCTAssertNil(report.accounts[1].hourly.percent)
        XCTAssertEqual(report.accounts[1].weekly.percent, 0)
        XCTAssertEqual(report.accounts.compactMap(\.status), ["disabled", "reserved", "7d spent", "limited ↻1h"])
        XCTAssertEqual(report.requests, 732)
        XCTAssertEqual(report.tokens, "12.4M")
        XCTAssertEqual(report.share, 3.2)
        XCTAssertFalse(report.stale(at: now.addingTimeInterval(60)))
        XCTAssertTrue(report.stale(at: now.addingTimeInterval(150)))
    }

    func testNoUsageAndNoCurrentAccount() throws {
        let input = """
        Example → demo.invalid
          First  5h   0%  7d  41% ↻4d
          Second  5h  12%  7d  33% ↻2d
          Third  5h  60%  7d  76% ↻1d
        over 7d you used nothing from the pool
        """
        let report = try XCTUnwrap(TeamClaudeReport(output: Data(input.utf8)))
        XCTAssertEqual(report.requests, 0)
        XCTAssertEqual(report.share, 0)
        XCTAssertFalse(report.low)
        XCTAssertFalse(report.accounts.contains { $0.current })
    }

    func testRejectsBrokenResponsesAndPartialAccountLists() {
        for input in ["", "server error", String(fixture.dropLast(10)),
                      fixture.replacingOccurrences(of: "Missing         5h", with: "broken"),
                      fixture.replacingOccurrences(of: "3.2%", with: "130%")] {
            XCTAssertNil(TeamClaudeReport(output: Data(input.utf8)))
        }
    }

    func testT3MappingUsesNativeIDAndEnabledInstanceOnly() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let userdata = home.appendingPathComponent(".t3/userdata")
        let bin = home.appendingPathComponent(".nvm/versions/node/v23/bin/tcclaude")
        let target = home.appendingPathComponent("lib/node_modules/teamclaude-client/bin/tcclaude.js")
        for dir in [userdata, bin.deletingLastPathComponent(), target.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data().write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: bin, withDestinationURL: target)
        func configure(_ path: String, enabled: Bool = true) throws {
            let config = ["providerInstances": ["team": ["driver": "claudeAgent", "enabled": enabled, "config": ["binaryPath": path]]]]
            try JSONSerialization.data(withJSONObject: config).write(to: userdata.appendingPathComponent("settings.json"))
        }
        try configure(bin.path, enabled: false)
        XCTAssertNil(TeamClaudeClient.detect(home: home))
        try configure("/tmp/tcclaude")
        XCTAssertNil(TeamClaudeClient.detect(home: home))
        try configure(bin.path)
        let client = try XCTUnwrap(TeamClaudeClient.detect(home: home))
        XCTAssertEqual(client.executable, bin.path)
        XCTAssertThrowsError(try client.sessionIDs())
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(userdata.appendingPathComponent("statev2.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE orchestration_v2_projection_provider_threads(driver TEXT, provider_instance_id TEXT, payload_json TEXT, updated_at TEXT);
        INSERT INTO orchestration_v2_projection_provider_threads VALUES
        ('claudeAgent','team','{"nativeThreadRef":{"nativeId":"match"}}','1'),
        ('claudeAgent','personal','{"nativeThreadRef":{"nativeId":"other"}}','2'),
        ('otherDriver','team','{"nativeThreadRef":{"nativeId":"ignored"}}','3');
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(try client.sessionIDs(), ["match"])
    }

    func testTerminalUsesConfiguredNodeAndForwardsOnlyTheResumeArguments() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("TC test '\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let node = home.appendingPathComponent("node"), client = home.appendingPathComponent("tcclaude")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\"\n".write(to: node, atomically: true, encoding: .utf8)
        try "#!/usr/bin/env node\n".write(to: client, atomically: true, encoding: .utf8)
        for file in [node, client] {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        var session = CodexSession(id: "test-id", agent: .claude)
        session.projectPath = home.path
        session.claudeRoute = .team
        let script = try XCTUnwrap(AgentActions.resumeScript(for: session, executable: client.path))
        let file = home.appendingPathComponent("run.command")
        try script.write(to: file, atomically: true, encoding: .utf8)
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [file.path]
        process.standardOutput = pipe
        try process.run()
        let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(String(decoding: output, as: UTF8.self), "\(client.path)\n--resume\ntest-id\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testResumeScriptUsesTeamClientWithMatchingNodeAndNeverFallsBack() throws {
        var session = CodexSession(id: "example", agent: .claude)
        session.projectPath = "/test folder"
        session.claudeRoute = .team
        XCTAssertNil(AgentActions.resumeScript(for: session, executable: "/bin/claude"))
        let script = try XCTUnwrap(AgentActions.resumeScript(for: session, executable: "/node version/bin/tcclaude"))
        XCTAssertTrue(script.contains("PATH='/node version/bin':"))
        XCTAssertTrue(script.contains("exec '/node version/bin/tcclaude' '--resume' 'example'"))
        session.claudeRoute = .unavailable
        XCTAssertNil(AgentActions.resumeScript(for: session, executable: "/bin/claude"))
    }
}
