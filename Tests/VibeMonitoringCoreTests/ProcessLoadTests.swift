import Foundation
import XCTest
@testable import VibeMonitoringCore

final class ProcessLoadTests: XCTestCase {
    private let megabyte: UInt64 = 1 << 20

    func testMacCPUUsesActiveCoresAndKeepsActivityMonitorScale() {
        var group = LoadGroup(id: "app", title: "App", kind: .other, cpu: 102,
                              memory: 0, processCount: 1, busiest: [])
        XCTAssertEqual(group.macCPUPercent(cores: 12), 8.5)
        XCTAssertEqual(group.cpu, 102)
        XCTAssertNil(group.macCPUPercent(cores: 0))
        group.cpu = 1200.1
        XCTAssertEqual(group.macCPUPercent(cores: 12), 100)
        group.cpu = 0
        XCTAssertEqual(group.macCPUPercent(cores: 12), 0)
    }

    private func session(_ id: String, _ agent: AgentKind, _ path: String, _ phase: SessionPhase, active: TimeInterval = 0) -> CodexSession {
        var session = CodexSession(id: id, agent: agent)
        session.projectPath = path
        session.phase = phase
        session.lastActivity = Date(timeIntervalSince1970: 1_000 + active)
        return session
    }

    func testAgentRecognitionUsesPathsAndInterpreterPackagesOnly() {
        XCTAssertEqual(ProcessLoadReport.agent(path: "/Users/demo/.local/share/claude/versions/2.1.0"), .claude)
        XCTAssertEqual(ProcessLoadReport.agent(path: "/opt/homebrew/bin/codex"), .codex)
        XCTAssertEqual(ProcessLoadReport.agent(path: "/usr/local/bin/cursor-agent"), .cursor)
        XCTAssertEqual(ProcessLoadReport.agent(path: "/usr/local/bin/node", arguments: ["/lib/node_modules/@google/gemini-cli/dist/index.js"]), .gemini)
        XCTAssertEqual(ProcessLoadReport.agent(path: "/usr/local/bin/node", arguments: ["/lib/node_modules/@anthropic-ai/claude-code/cli.js"]), .claude)
        XCTAssertNil(ProcessLoadReport.agent(path: "/usr/local/bin/node", arguments: ["server.js"]))
        // Arguments only matter for interpreters.
        XCTAssertNil(ProcessLoadReport.agent(path: "/usr/bin/python3", arguments: ["@google/gemini-cli"]))
    }

    func testDisplayNameUsesOutermostAppBundle() {
        XCTAssertEqual(ProcessLoadReport.displayName(
            path: "/Applications/Google Chrome.app/Contents/Frameworks/G.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper",
            fallback: "x"), "Google Chrome")
        XCTAssertEqual(ProcessLoadReport.displayName(path: "/Applications/Demo.app", fallback: "x"), "Demo")
        XCTAssertEqual(ProcessLoadReport.displayName(path: "/usr/bin/xcodebuild", fallback: "x"), "xcodebuild")
        XCTAssertEqual(ProcessLoadReport.displayName(path: "", fallback: "launchd"), "launchd")
    }

    func testAgentTreesMatchSessionsAndHeavyProcessesAreListed() {
        let processes = [
            // A wrapper node starts the agent; the agent runs a build with a compiler below it.
            ProcessSample(pid: 10, parent: 1, name: "node", cpu: 0, memory: 5 * megabyte),
            ProcessSample(pid: 11, parent: 10, name: "claude", directory: "/private/tmp/demo/api", agent: .claude, cpu: 2, memory: 300 * megabyte),
            ProcessSample(pid: 12, parent: 11, name: "xcodebuild", cpu: 40, memory: 600 * megabyte),
            ProcessSample(pid: 13, parent: 12, name: "swift-frontend", cpu: 180, memory: 900 * megabyte),
            // A nested agent of another kind is its own root, not part of Claude's load.
            ProcessSample(pid: 14, parent: 11, name: "codex", directory: "/tmp/demo/api", agent: .codex, cpu: 50, memory: 100 * megabyte),
            // A second Claude process in the same project: the busier one goes to the running session.
            ProcessSample(pid: 20, parent: 1, name: "claude", directory: "/tmp/demo/api", agent: .claude, cpu: 1, memory: 200 * megabyte),
            // An agent without a listed session.
            ProcessSample(pid: 30, parent: 1, name: "claude", directory: "/tmp/demo/other", agent: .claude, cpu: 7, memory: 150 * megabyte),
            ProcessSample(pid: 40, parent: 1, name: "Google Chrome", cpu: 10, memory: 1_000 * megabyte),
            ProcessSample(pid: 41, parent: 40, name: "Google Chrome", executable: "Google Chrome Helper", cpu: 20, memory: 800 * megabyte),
            ProcessSample(pid: 50, parent: 1, name: "T3 Code (Beta)", cpu: 6, memory: 200 * megabyte),
            ProcessSample(pid: 60, parent: 1, name: "Finder", cpu: 3, memory: 90 * megabyte),
            ProcessSample(pid: 70, parent: 1, name: "Virtual machine", cpu: 1, memory: 6_000 * megabyte),
            ProcessSample(pid: 80, parent: 1, name: "mdworker", cpu: nil, memory: 10 * megabyte),
        ]
        let sessions = [
            session("old", .claude, "/tmp/demo/api", .completed, active: 100),
            session("live", .claude, "/tmp/demo/api/", .running, active: 50),
            session("codex", .codex, "/tmp/demo/api", .running),
        ]
        let report = ProcessLoadReport(snapshot: ProcessLoadSnapshot(processes: processes), sessions: sessions)

        let live = report.sessions["claude:live"]
        XCTAssertEqual(live?.cpu, 222)
        XCTAssertEqual(live?.processCount, 3)
        XCTAssertEqual(live?.memory, 1_800 * megabyte)
        XCTAssertEqual(live?.busiest, ["swift-frontend", "xcodebuild"])
        XCTAssertEqual(report.sessions["claude:old"]?.cpu, 1)
        XCTAssertEqual(report.sessions["codex:codex"]?.cpu, 50)

        let titles = report.groups.map(\.title)
        XCTAssertEqual(titles.first, "Claude Code · api")
        XCTAssertTrue(titles.contains("Claude Code · other"), "unmatched agent above the agent threshold")
        XCTAssertTrue(titles.contains("Google Chrome"), "30% sustained CPU is heavy")
        XCTAssertTrue(titles.contains("T3 Code (Beta)"), "agent apps use the lower threshold")
        XCTAssertTrue(titles.contains("Virtual machine"), "heavy memory")
        XCTAssertFalse(titles.contains("Finder"))
        XCTAssertFalse(titles.contains("node"), "the wrapper is light and not part of the agent")
        XCTAssertEqual(report.groups.first { $0.title == "Google Chrome" }?.busiest, ["Google Chrome Helper"])
        XCTAssertLessThanOrEqual(report.groups.count, ProcessLoadReport.maximumGroups)
    }

    func testSamplerReadsOwnProcessAndAveragesCPU() async throws {
        let sampler = ProcessSampler(window: 0.2)
        let first = await sampler.sample()
        let me = getpid()
        let own = try XCTUnwrap(first.processes.first { $0.pid == me })
        XCTAssertNil(own.cpu, "no earlier reading")
        XCTAssertGreaterThan(own.memory, 0)
        XCTAssertGreaterThan(first.memoryTotal, 0)

        // Busy for about 300 ms so the next reading sees CPU time.
        let deadline = Date().addingTimeInterval(0.3)
        var spin = 0.0
        while Date() < deadline { spin += sin(spin) + 1 }
        XCTAssertGreaterThan(spin, 0)
        let second = await sampler.sample()
        let cpu = try XCTUnwrap(second.processes.first { $0.pid == me }?.cpu)
        XCTAssertGreaterThan(cpu, 20)
        XCTAssertNotNil(second.systemCPU)
    }

    func testFreshUnambiguousBuildUsesSamePhaseAndActiveCount() {
        let now = Date(timeIntervalSince1970: 2_000)
        let live = session("live", .claude, "/tmp/demo", .running)
        let old = session("old", .claude, "/tmp/demo", .completed)
        let report = ProcessLoadReport(snapshot: ProcessLoadSnapshot(sampledAt: now, processes: [
            ProcessSample(pid: 10, parent: 1, name: "claude", directory: "/tmp/demo", agent: .claude, cpu: 1, memory: megabyte),
            ProcessSample(pid: 11, parent: 10, name: "swift-frontend", cpu: 90, memory: megabyte),
        ]), sessions: [old, live])
        XCTAssertEqual(live.displayPhase(at: now), .stale)
        XCTAssertEqual(report.sessions[live.identity]?.isApproximate, false, "historical finished sessions are not competing active turns")
        XCTAssertEqual(report.displayPhase(for: live, at: now), .running)
        let snapshot = ScanSnapshot(sessions: [live, old])
        XCTAssertEqual(snapshot.activeCount(at: now), 0)
        XCTAssertEqual(snapshot.activeCount(at: now, load: report), 1)
        XCTAssertEqual(report.displayPhase(for: old, at: now), .completed)
    }

    func testCompetingLiveSessionsExposeEstimateAndDoNotInventRunningStatus() {
        let now = Date(timeIntervalSince1970: 2_000)
        let first = session("first", .claude, "/tmp/demo", .running, active: 10)
        let second = session("second", .claude, "/tmp/demo", .running)
        let report = ProcessLoadReport(snapshot: ProcessLoadSnapshot(sampledAt: now, processes: [
            ProcessSample(pid: 10, parent: 1, name: "claude", directory: "/tmp/demo", agent: .claude, cpu: 100, memory: megabyte),
        ]), sessions: [first, second])
        XCTAssertEqual(report.sessions[first.identity]?.isApproximate, true)
        XCTAssertNil(report.sessions[second.identity])
        XCTAssertEqual(report.displayPhase(for: first, at: now), .stale)
        XCTAssertEqual(ScanSnapshot(sessions: [first, second]).activeCount(at: now, load: report), 0)
    }

    func testCompetingAgentRootsAreApproximateWithoutDoubleCounting() {
        let live = session("live", .claude, "/tmp/demo", .running)
        let report = ProcessLoadReport(snapshot: ProcessLoadSnapshot(processes: [
            ProcessSample(pid: 10, parent: 1, name: "claude", directory: "/tmp/demo", agent: .claude, cpu: 100, memory: megabyte),
            ProcessSample(pid: 20, parent: 1, name: "claude", directory: "/tmp/demo", agent: .claude, cpu: 20, memory: megabyte),
        ]), sessions: [live])
        XCTAssertEqual(report.sessions[live.identity]?.isApproximate, true)
        XCTAssertEqual(report.groups.reduce(0) { $0 + $1.cpu }, 120)
        XCTAssertEqual(report.groups.reduce(0) { $0 + $1.processCount }, 2)
    }

    func testLoadCannotOverrideAttentionCompletionOrOldAndMissingSamples() {
        let now = Date(timeIntervalSince1970: 2_000)
        for phase in [SessionPhase.running, .attention, .completed, .interrupted] {
            let value = session("live", .claude, "/tmp/demo", phase)
            let processes = [ProcessSample(pid: 10, parent: 1, name: "claude", directory: "/tmp/demo", agent: .claude, cpu: 100, memory: megabyte)]
            let fresh = ProcessLoadReport(snapshot: ProcessLoadSnapshot(sampledAt: now, processes: processes), sessions: [value])
            XCTAssertEqual(fresh.displayPhase(for: value, at: now), phase == .running ? .running : value.displayPhase(at: now))
            for timestamp in [now.addingTimeInterval(-16), now.addingTimeInterval(60)] {
                let expired = ProcessLoadReport(snapshot: ProcessLoadSnapshot(sampledAt: timestamp, processes: processes), sessions: [value])
                XCTAssertEqual(expired.displayPhase(for: value, at: now), value.displayPhase(at: now))
            }
            let missing = ProcessLoadReport(snapshot: ProcessLoadSnapshot(sampledAt: now, processes: []), sessions: [value])
            XCTAssertEqual(missing.displayPhase(for: value, at: now), value.displayPhase(at: now))
        }
    }
}
