import Foundation
import XCTest
@testable import VibeMonitoringCore

final class ScannerTests: XCTestCase {
    var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("sessions/2026/01/01"),
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    func record(_ type: String, _ payload: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: ["timestamp": "2026-01-01T12:00:00Z",
                                                               "type": type, "payload": payload])
        data.append(10)
        return data
    }

    var journal: URL { directory.appendingPathComponent("sessions/2026/01/01/sample.jsonl") }

    func testPartialAppendsAreNotReadUntilTheLineIsComplete() async throws {
        var data = try record("session_meta", ["id": "sample", "cwd": "/demo/project"])
        data.append(try record("event_msg", ["type": "task_started", "turn_id": "first"]))
        try data.write(to: journal)
        let scanner = CodexScanner()
        let first = await scanner.scan(home: directory)
        XCTAssertEqual(first.sessions.first?.phase, .running)

        let completed = try record("event_msg", ["type": "task_complete", "turn_id": "first"])
        let handle = try FileHandle(forWritingTo: journal)
        try handle.seekToEnd()
        try handle.write(contentsOf: completed.dropLast())
        let partial = await scanner.scan(home: directory)
        XCTAssertEqual(partial.sessions.first?.phase, .running)
        try handle.write(contentsOf: Data([10]))
        try handle.close()
        let finished = await scanner.scan(home: directory)
        XCTAssertEqual(finished.sessions.first?.phase, .completed)
    }

    func testBoundedTailStillReadsHeaderAndLastUsage() async throws {
        var data = try record("session_meta", ["id": "sample", "cwd": "/demo/project"])
        data.append(try record("response_item", ["ignored": String(repeating: "x", count: 12_000)]))
        data.append(try record("event_msg", ["type": "task_complete", "turn_id": "first"]))
        data.append(try record("event_msg", ["type": "token_count", "info": ["total_token_usage": ["total_tokens": 42]]]))
        try data.write(to: journal)
        let snapshot = await CodexScanner(tailBytes: 1024).scan(home: directory)
        XCTAssertEqual(snapshot.sessions.first?.projectName, "project")
        XCTAssertEqual(snapshot.sessions.first?.phase, .completed)
        XCTAssertEqual(snapshot.sessions.first?.usage?.total, 42)
        XCTAssertEqual(snapshot.sessions.first?.isPartialHistory, true)
    }

    func testTruncatedOrAtomicallyReplacedFileIsReadAgain() async throws {
        try record("event_msg", ["type": "task_started", "turn_id": "long-first-turn"]).write(to: journal)
        let scanner = CodexScanner()
        _ = await scanner.scan(home: directory)
        try record("event_msg", ["type": "task_complete", "turn_id": "x"]).write(to: journal, options: .atomic)
        let snapshot = await scanner.scan(home: directory)
        XCTAssertEqual(snapshot.sessions.first?.phase, .completed)
    }

    func testLongActiveTurnIsRecoveredOutsideTailAndAfterLargeAppend() async throws {
        var data = try record("session_meta", ["id": "sample", "cwd": "/demo/project"])
        data.append(try record("event_msg", ["type": "task_started", "turn_id": "first"]))
        data.append(try record("response_item", ["ignored": String(repeating: "x", count: 150_000)]))
        data.append(try record("event_msg", ["type": "token_count", "info": ["total_token_usage": ["total_tokens": 42]]]))
        try data.write(to: journal)
        let scanner = CodexScanner(tailBytes: 1024)
        let initial = await scanner.scan(home: directory)
        XCTAssertEqual(initial.sessions.first?.phase, .running)
        XCTAssertEqual(initial.sessions.first?.activeTurnID, "first")
        XCTAssertEqual(initial.sessions.first?.usage?.total, 42)

        let handle = try FileHandle(forWritingTo: journal)
        try handle.seekToEnd()
        try handle.write(contentsOf: record("event_msg", ["type": "task_complete", "turn_id": "first"]))
        try handle.write(contentsOf: record("event_msg", ["type": "task_started", "turn_id": "second"]))
        try handle.write(contentsOf: record("response_item", ["ignored": String(repeating: "x", count: 150_000)]))
        try handle.write(contentsOf: record("event_msg", ["type": "token_count"]))
        try handle.close()
        let next = await scanner.scan(home: directory)
        XCTAssertEqual(next.sessions.first?.phase, .running)
        XCTAssertEqual(next.sessions.first?.activeTurnID, "second")
    }

    func testReverseReaderHandlesBoundariesOversizedAndUnfinishedLines() throws {
        try Data("first\nsecond\n\(String(repeating: "x", count: 100))\nthird\nunfinished".utf8).write(to: journal)
        let handle = try FileHandle(forReadingFrom: journal)
        defer { try? handle.close() }
        var lines: [String] = []
        try ReverseJournalReader.read(in: handle, before: handle.seekToEnd(), blockBytes: 7, maximumLineBytes: 10) {
            lines.append(String(decoding: $0, as: UTF8.self))
            return true
        }
        XCTAssertEqual(lines, ["third", "second", "first"])
    }

    func testSymlinkedJournalsAreNotRead() async throws {
        let outside = directory.appendingPathComponent("outside.jsonl")
        try record("session_meta", ["id": "outside"]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: journal, withDestinationURL: outside)
        let snapshot = await CodexScanner().scan(home: directory)
        XCTAssertTrue(snapshot.sessions.isEmpty)
    }

    func testFramerRecoversAfterOversizedRecord() {
        var framer = LineFramer(maximumLineBytes: 8)
        var lines: [String] = []
        framer.consume(Data("123456789\nnext".utf8)) { lines.append(String(decoding: $0, as: UTF8.self)) }
        XCTAssertTrue(lines.isEmpty)
        framer.consume(Data("\nlast\n".utf8)) { lines.append(String(decoding: $0, as: UTF8.self)) }
        XCTAssertEqual(lines, ["next", "last"])
    }

    func testMissingHomeIsReportedWithoutReadingOtherDirectories() async {
        let snapshot = await CodexScanner().scan(home: directory.appendingPathComponent("missing"))
        XCTAssertTrue(snapshot.sessions.isEmpty)
        XCTAssertNotNil(snapshot.issue)
    }

    private func journal(_ name: String, in home: URL, turn: String = "task_started") throws -> URL {
        let folder = home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(name).jsonl")
        try Data("""
        {"timestamp":"2026-12-01T10:00:00Z","type":"session_meta","payload":{"id":"\(name)","cwd":"/work/\(name)"}}
        {"timestamp":"2026-12-01T10:00:01Z","type":"event_msg","payload":{"type":"\(turn)"}}

        """.utf8).write(to: url)
        return url
    }

    func testCachedListingReadsKnownJournalsAndFindsNewOnesAfterTheInterval() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let first = try journal("one", in: home)
        let scanner = CodexScanner(listingInterval: 10)
        let start = Date()
        _ = await scanner.scan(home: home, now: start)

        _ = try journal("two", in: home)
        let handle = try FileHandle(forWritingTo: first)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"timestamp\":\"2026-12-01T10:05:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\"}}\n".utf8))
        try handle.close()

        let cached = await scanner.scan(home: home, now: start.addingTimeInterval(2))
        XCTAssertEqual(cached.sessions.map(\.id), ["one"])
        XCTAssertEqual(cached.sessions.first?.phase, .completed)
        let explicit = await scanner.scan(home: home, now: start.addingTimeInterval(3), relist: true)
        XCTAssertEqual(Set(explicit.sessions.map(\.id)), ["one", "two"])
        _ = try journal("three", in: home)
        let later = await scanner.scan(home: home, now: start.addingTimeInterval(14))
        XCTAssertEqual(later.sessions.count, 3)
    }

    func testCachedListingNoticesDeletedAndLinkedJournals() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let first = try journal("one", in: home), second = try journal("two", in: home)
        let scanner = CodexScanner(listingInterval: 10)
        let start = Date()
        _ = await scanner.scan(home: home, now: start)
        try FileManager.default.removeItem(at: first)
        let deleted = await scanner.scan(home: home, now: start.addingTimeInterval(1))
        XCTAssertEqual(deleted.sessions.map(\.id), ["two"])
        XCTAssertNil(deleted.issue)

        let outside = home.appendingPathComponent("outside.jsonl")
        try FileManager.default.moveItem(at: second, to: outside)
        try FileManager.default.createSymbolicLink(at: second, withDestinationURL: outside)
        let linked = await scanner.scan(home: home, now: start.addingTimeInterval(2))
        XCTAssertTrue(linked.sessions.isEmpty)
    }
}
