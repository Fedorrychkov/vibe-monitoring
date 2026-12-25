import Foundation
import VibeMonitoringCore

@main
struct ScanCommand {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.contains("--help") {
            print("Usage: vibe-monitoring-scan [--home CODEX_HOME] [--claude-home DIR] [--cursor-home DIR] [--gemini-home DIR] [--qwen-home DIR] [--opencode-home DIR] [--worktrees] [--processes] [--benchmark N] [--demo]")
            print("--worktrees adds aggregate git worktree counts by owner (read-only).")
            print("--processes adds CPU and memory of agent sessions, agent apps and heavy processes (names only, no arguments).")
            print("--benchmark N repeats each warm scanner N times and prints milliseconds per scan, as the app polls.")
            print("Prints aggregate local status counts for Codex, Claude Code, Grok Build (Cursor), Gemini CLI, Qwen Code, OpenCode, Cline and Roo Code. No prompts, paths, IDs or credentials are printed.")
            return
        }
        let directory = { (flag: String, fallback: URL) -> URL in
            guard let index = arguments.firstIndex(of: flag) else { return fallback }
            guard arguments.indices.contains(index + 1) else {
                fputs("\(flag) requires a directory\n", stderr)
                exit(2)
            }
            return URL(fileURLWithPath: NSString(string: arguments[index + 1]).expandingTildeInPath)
        }
        let codexHome = directory("--home", CodexScanner.defaultHome())
        if let index = arguments.firstIndex(of: "--benchmark") {
            let rounds = arguments.indices.contains(index + 1) ? max(1, Int(arguments[index + 1]) ?? 20) : 20
            await benchmark(rounds: rounds, codexHome: codexHome, directory: directory)
            return
        }
        var snapshot: ScanSnapshot
        if arguments.contains("--demo") {
            snapshot = DemoData.snapshot()
        } else {
            let parts = [
                await CodexScanner().scan(home: codexHome),
                await ClaudeScanner(format: ClaudeJournalFormat()).scan(home: directory("--claude-home", ClaudeJournalFormat.defaultHome())),
                await CursorScanner(format: CursorJournalFormat()).scan(home: directory("--cursor-home", CursorJournalFormat.defaultHome())),
                await GeminiScanner(format: GeminiJournalFormat()).scan(home: directory("--gemini-home", GeminiJournalFormat.defaultHome())),
                await QwenScanner(format: QwenJournalFormat()).scan(home: directory("--qwen-home", QwenJournalFormat.defaultHome())),
                await OpenCodeScanner().scan(home: directory("--opencode-home", OpenCodeScanner.defaultHome())),
                await ClineTaskScanner(format: ClineTaskFormat()).scan(home: FileManager.default.homeDirectoryForCurrentUser),
                await ClineSessionScanner().scan(home: FileManager.default.homeDirectoryForCurrentUser),
            ]
            // An explicit --home keeps reporting a missing Codex directory as an issue.
            snapshot = ScanSnapshot.merged(parts, reportMissing: arguments.contains("--home") ? [.codex] : [])
            let names = await CodexThreadNames().read(home: codexHome)
            for i in snapshot.sessions.indices where snapshot.sessions[i].agent == .codex { snapshot.sessions[i].title = names[snapshot.sessions[i].id] }
        }
        let byAgent = Dictionary(grouping: snapshot.sessions, by: \.agent.rawValue).mapValues { sessions -> [String: Any] in
            let backgroundAgents = sessions.reduce(0) { $0 + $1.backgroundAgents }
            let foregroundAgents = sessions.reduce(0) { $0 + $1.foregroundAgents }
            return [
                "sessions": sessions.count,
                "phaseCounts": Dictionary(grouping: sessions, by: { $0.displayPhase().rawValue }).mapValues(\.count),
                "tokenSnapshots": sessions.filter { $0.usage != nil }.count,
                "titled": sessions.filter { $0.title != nil }.count,
                "mayNeedPermission": sessions.filter { $0.mayNeedPermission(load: nil) }.count,
                "backgroundAgents": backgroundAgents,
                "foregroundAgents": foregroundAgents,
                "activeSubagents": backgroundAgents + foregroundAgents,
            ]
        }
        var worktrees: Any = NSNull()
        if arguments.contains("--worktrees"), !arguments.contains("--demo") {
            let started = Date()
            let found = await WorktreeScanner().scan(sessions: snapshot.sessions)
            let linked = found.linked
            worktrees = [
                "repositories": found.repositories.count,
                "linked": linked.count,
                "byOwner": Dictionary(grouping: linked, by: \.owner.rawValue).mapValues(\.count),
                "dirty": found.dirtyCount,
                "prunable": found.prunableCount,
                "looksFinished": found.finishedCount,
                "withActiveSession": linked.filter { $0.activeSessions > 0 }.count,
                "unreadable": found.repositories.filter { $0.issue != nil }.count,
                "scanSeconds": (Date().timeIntervalSince(started) * 10).rounded() / 10,
            ] as [String: Any]
        }
        var load: Any = NSNull()
        if arguments.contains("--processes"), !arguments.contains("--demo") {
            let sampler = ProcessSampler(window: 3)
            _ = await sampler.sample()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let clock = ContinuousClock()
            var sample: ProcessLoadSnapshot?
            let elapsed = await clock.measure { sample = await sampler.sample() }
            let report = ProcessLoadReport(snapshot: sample!, sessions: snapshot.sessions)
            func describe(_ group: LoadGroup) -> [String: Any] {
                var kind: String
                switch group.kind {
                case .session(let identity): kind = "session:" + (identity.split(separator: ":").first.map(String.init) ?? "")
                case .agent(let agent): kind = "agent:" + agent.rawValue
                case .agentApp: kind = "app:" + group.title
                case .other: kind = "other:" + group.title
                }
                return ["kind": kind, "approximate": group.isApproximate, "cpu": (group.cpu * 10).rounded() / 10, "memoryMB": group.memory >> 20,
                        "processes": group.processCount, "busiest": group.busiest]
            }
            load = [
                "readable": report.snapshot.processes.count,
                "unreadable": report.snapshot.unreadable,
                "systemCPU": report.snapshot.systemCPU.map { ($0 * 1000).rounded() / 10 } as Any? ?? NSNull(),
                "memoryUsedGB": report.snapshot.memoryUsed.map { (Double($0) / 1e8).rounded() / 10 } as Any? ?? NSNull(),
                "pressure": report.snapshot.pressure.map { "\($0)" } as Any? ?? NSNull(),
                "sessions": report.sessions.values.sorted { $0.cpu > $1.cpu }.map(describe),
                "listed": report.groups.map(describe),
                "sampleMilliseconds": (Double(elapsed.components.attoseconds) / 1e14).rounded() / 10,
            ] as [String: Any]
        }
        let counts = Dictionary(grouping: snapshot.sessions, by: { $0.displayPhase().rawValue }).mapValues(\.count)
        let result: [String: Any] = [
            "sessions": snapshot.sessions.count,
            "phaseCounts": counts,
            "agents": byAgent,
            "unavailableAgents": snapshot.unavailable.map(\.rawValue).sorted(),
            "tokenSnapshots": snapshot.sessions.filter { $0.usage != nil }.count,
            "quotaSnapshots": snapshot.sessions.filter { $0.limitsObservedAt != nil }.count,
            "issue": snapshot.issue as Any? ?? NSNull(),
            "demo": arguments.contains("--demo"),
            "worktrees": worktrees,
            "processLoad": load,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) { print(text) }
        if snapshot.issue != nil { exit(1) }
    }
}

/// Include the periodic directory walks even when the entire benchmark takes less than one listing interval.
func benchmark(rounds: Int, codexHome: URL, directory: @escaping (String, URL) -> URL) async {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let walk = JournalPolling.listingInterval
    let codex = CodexScanner(listingInterval: walk), claude = ClaudeScanner(format: ClaudeJournalFormat(), listingInterval: walk)
    let cursor = CursorScanner(format: CursorJournalFormat(), listingInterval: walk), gemini = GeminiScanner(format: GeminiJournalFormat())
    let qwen = QwenScanner(format: QwenJournalFormat()), openCode = OpenCodeScanner()
    let clineTasks = ClineTaskScanner(format: ClineTaskFormat()), clineSessions = ClineSessionScanner()
    let scans: [(String, (Date) async -> Void)] = [
        ("codex", { _ = await codex.scan(home: codexHome, now: $0) }),
        ("claude", { _ = await claude.scan(home: directory("--claude-home", ClaudeJournalFormat.defaultHome()), now: $0) }),
        ("cursor", { _ = await cursor.scan(home: directory("--cursor-home", CursorJournalFormat.defaultHome()), now: $0) }),
        ("gemini", { _ in _ = await gemini.scan(home: directory("--gemini-home", GeminiJournalFormat.defaultHome())) }),
        ("qwen", { _ in _ = await qwen.scan(home: directory("--qwen-home", QwenJournalFormat.defaultHome())) }),
        ("opencode", { _ in _ = await openCode.scan(home: directory("--opencode-home", OpenCodeScanner.defaultHome())) }),
        ("cline-tasks", { _ in _ = await clineTasks.scan(home: home) }),
        ("cline-sessions", { _ in _ = await clineSessions.scan(home: home) }),
    ]
    let clock = ContinuousClock()
    for (name, scan) in scans {
        let start = Date()
        let first = await clock.measure { await scan(start) }
        let warm = await clock.measure {
            for poll in 1...rounds { await scan(start.addingTimeInterval(Double(poll) * JournalPolling.interval)) }
        }
        let perScan = Double(warm.components.attoseconds) / 1e15 / Double(rounds) + Double(warm.components.seconds) * 1000 / Double(rounds)
        print(String(format: "%-15@ first %7.1f ms  warm %7.2f ms", name as NSString,
                     Double(first.components.seconds) * 1000 + Double(first.components.attoseconds) / 1e15, perScan))
    }
}
