import XCTest
@testable import VibeMonitoringCore

final class ProcessWatchTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 20_000)
    func session(_ phase: SessionPhase = .completed) -> CodexSession {
        var s = CodexSession(id: "turn")
        s.projectPath = "/demo/app"
        s.phase = phase
        s.lastActivity = now.addingTimeInterval(phase == .running ? -300 : 0)
        s.stateChangedAt = s.lastActivity
        return s
    }
    func process(_ pid: Int32 = 10, parent: Int32 = 1, cpu: Double? = 0, memory: UInt64 = 0) -> ProcessSample {
        ProcessSample(pid: pid, parent: parent, name: pid == 10 ? "codex" : "build",
                      directory: pid == 10 ? "/demo/app" : nil, agent: pid == 10 ? .codex : nil,
                      cpu: cpu, memory: memory, startedAt: now.addingTimeInterval(-800))
    }
    func sample(_ watch: inout ProcessWatch, _ offset: Int, _ sessions: [CodexSession], _ processes: [ProcessSample],
                ignoring: Set<String> = []) -> [ProcessFinding] {
        let snapshot = ProcessLoadSnapshot(sampledAt: now.addingTimeInterval(Double(offset)), processes: processes, unreadable: 0)
        return watch.update(ProcessLoadReport(snapshot: snapshot, sessions: sessions), sessions: sessions, ignoring: ignoring)
    }

    func testQuietTurnRequiresSustainedLowTreeCPUAndOldJournal() {
        var watch = ProcessWatch()
        var s = session(.running)
        for t in stride(from: 0, to: 300, by: 10) { XCTAssertTrue(sample(&watch, t, [s], [process()]).isEmpty) }
        XCTAssertEqual(sample(&watch, 300, [s], [process()]).first?.reason, .quietTurn)
        s.lastActivity = now.addingTimeInterval(302)
        XCTAssertTrue(sample(&watch, 305, [s], [process()]).isEmpty)
        for t in stride(from: 310, through: 950, by: 10) {
            XCTAssertTrue(sample(&watch, t, [s], [process(), process(11, parent: 10, cpu: 55)]).isEmpty)
        }
    }

    func testSustainedBusyChildWithSilentJournalAndNewRootProtection() {
        var watch = ProcessWatch()
        let s = session(.running)
        let busy = process(11, parent: 10, cpu: 101)
        for t in stride(from: 0, to: 300, by: 10) { XCTAssertTrue(sample(&watch, t, [s], [process(), busy]).isEmpty) }
        let found = sample(&watch, 300, [s], [process(), busy])
        XCTAssertEqual(found.map(\.id), [11])
        XCTAssertEqual(found.first?.reason, .busyWithoutUpdates)
        var newRoot = process(cpu: 0)
        newRoot.startedAt = now
        for t in stride(from: 310, through: 650, by: 10) {
            XCTAssertTrue(sample(&watch, t, [s], [newRoot]).isEmpty)
        }
    }

    func testUnassignedDesktopWorkersNeverBorrowAProjectOrTurn() throws {
        var watch = ProcessWatch()
        var desktop = process()
        desktop.directory = "/"
        let workers = [desktop, process(11, parent: 10, cpu: 98)]
        for t in stride(from: 0, to: 600, by: 10) {
            XCTAssertTrue(sample(&watch, t, [session()], workers).isEmpty)
        }
        let result = try XCTUnwrap(sample(&watch, 600, [session()], workers).first)
        XCTAssertEqual(result.reason, .sustainedCPU)
        XCTAssertEqual(result.match, .unassigned)
        XCTAssertEqual(result.id, 11)
        XCTAssertNil(result.sessionID)
        XCTAssertNil(result.folder)
        let snapshot = ProcessLoadSnapshot(sampledAt: now.addingTimeInterval(605), processes: workers, unreadable: 0)
        let report = ProcessLoadReport(snapshot: snapshot, sessions: [session()])
        XCTAssertEqual(report.unmatched.first?.members.count, 2)
        XCTAssertTrue(watch.update(report, sessions: [session()], enabled: []).isEmpty)
        XCTAssertTrue(sample(&watch, 610, [session()], workers).isEmpty)
    }

    func testFinishedTurnTracksIndividualHeavyWorkersEvenOutsideTopSix() {
        var watch = ProcessWatch()
        let sessions = [session(.interrupted)]
        let workers = [process(), process(11, parent: 10, cpu: 35), process(12, parent: 10, memory: 2 << 30)]
        let all = workers + (20...28).map { process(Int32($0), cpu: 90) }
        for t in stride(from: 0, to: 120, by: 10) { XCTAssertTrue(sample(&watch, t, sessions, all).isEmpty) }
        let result = sample(&watch, 120, sessions, all)
        XCTAssertEqual(result.map(\.id), [11, 12])
        XCTAssertEqual(result.map(\.reason), [.cpuAfterTurn, .memoryAfterTurn])
        XCTAssertTrue(result.allSatisfy { $0.match == .child })
        XCTAssertTrue(sample(&watch, 123, sessions, [process()]).isEmpty)
    }

    func testReparentedChildKeepsEvidenceButReusedPIDDoesNot() {
        var watch = ProcessWatch()
        let s = session()
        let child = process(11, cpu: 80)
        _ = sample(&watch, 0, [s], [process(), process(11, parent: 10, cpu: 80)])
        for t in stride(from: 10, to: 120, by: 10) { _ = sample(&watch, t, [s], [child]) }
        XCTAssertEqual(sample(&watch, 120, [s], [child]).first?.match, .formerChild)
        var reused = child
        reused.startedAt = now.addingTimeInterval(121)
        XCTAssertTrue(sample(&watch, 122, [s], [reused]).isEmpty)
    }

    func testNoWarningForAmbiguityPromptsSubagentsNewProcessesOrSamplingGaps() {
        let normal = session()
        var other = normal
        other.id = "other"
        var background = normal
        background.backgroundAgents = 1
        var recent = process(cpu: 90)
        recent.startedAt = now.addingTimeInterval(1)
        for sessions in [[normal, other], [background], [session(.attention)], [session(.unknown)], [normal]] {
            var watch = ProcessWatch()
            for t in stride(from: 0, through: 330, by: 10) {
                let excluded: Set<String> = sessions.count == 1 && sessions.first?.phase == .completed && sessions.first?.backgroundAgents == 0 ? [normal.identity] : []
                XCTAssertTrue(sample(&watch, t, sessions, [process(cpu: 90)], ignoring: excluded).isEmpty)
            }
        }
        var watch = ProcessWatch()
        for t in stride(from: 10, through: 180, by: 10) { XCTAssertTrue(sample(&watch, t, [normal], [recent]).isEmpty) }
        for t in [200, 320, 440] { XCTAssertTrue(sample(&watch, t, [normal], [process(cpu: 90)]).isEmpty) }
        for t in stride(from: 450, through: 550, by: 10) { _ = sample(&watch, t, [normal], [process(cpu: 90)]) }
        var reused = process(cpu: 90)
        reused.startedAt = now.addingTimeInterval(-400)
        XCTAssertTrue(sample(&watch, 560, [normal], [reused]).isEmpty)
    }
}
