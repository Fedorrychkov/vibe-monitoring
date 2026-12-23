import Foundation

/// Evidence for inspection only. A long build, an idle CLI or a development server
/// can be intentional. This never changes the session phase or controls a process.
public struct ProcessFinding: Identifiable, Sendable {
    public enum Reason: Sendable { case quietTurn, busyWithoutUpdates, cpuAfterTurn, memoryAfterTurn, sustainedCPU }
    public enum Match: Sendable { case agentFolder, child, formerChild, unassigned }

    public let sessionID: String?
    public let label: String
    public let folder: String?
    public let process: ProcessSample
    public let reason: Reason
    public let match: Match
    public let since: Date
    public let lastSignal: Date?
    public var id: Int32 { process.pid }
}

public struct ProcessWatch: Sendable {
    public init() {}

    private struct Observation: Sendable {
        let sessionID: String
        let folder: String
        let started: Date
        let root: Int32
        var reason: ProcessFinding.Reason?
        var since: Date
        var signal: Date
    }
    private var observed: [Int32: Observation] = [:]
    private struct Unassigned: Hashable {
        let pid: Int32
        let started: Date
        let root: Int32
        let agent: AgentKind
    }
    private var busySince: [Unassigned: Date] = [:]
    private var lastSample: Date?

    public mutating func update(_ report: ProcessLoadReport, sessions: [CodexSession],
                                ignoring: Set<String> = [], enabled: Set<AgentKind> = Set(AgentKind.allCases)) -> [ProcessFinding] {
        let now = report.snapshot.sampledAt
        // Sleep, a stopped sampler or a clock change breaks continuous observation.
        if let lastSample, !(0...15).contains(now.timeIntervalSince(lastSample)) {
            observed.removeAll()
            busySince.removeAll()
        }
        lastSample = now
        let bySession = Dictionary(sessions.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
        var next: [Int32: Observation] = [:]
        var findings: [ProcessFinding] = []

        func observe(_ process: ProcessSample, session: CodexSession, root: Int32, match: ProcessFinding.Match,
                     quietTree: Bool = false, rootStarted: Date? = nil) {
            guard enabled.contains(session.agent), !ignoring.contains(session.identity), session.activeSubagentCount == 0,
                  let folder = session.projectPath, folder.hasPrefix("/"),
                  let started = process.startedAt, started <= now,
                  let signal = [session.lastActivity, session.stateChangedAt].compactMap({ $0 }).max(),
                  signal <= now else { return }
            var observation = Observation(sessionID: session.identity, folder: folder, started: started,
                                          root: root, since: now, signal: signal)
            let delay: TimeInterval
            switch session.phase {
            case .running:
                // Keep child provenance even while a turn is busy. A quiet turn is
                // interesting only if the entire measured tree is quiet.
                if let rootStarted, rootStarted <= signal {
                    if match == .agentFolder, quietTree { observation.reason = .quietTurn }
                    else if let cpu = process.cpu, cpu >= 90 { observation.reason = .busyWithoutUpdates }
                }
                delay = 300
            case .completed, .interrupted:
                guard let end = session.stateChangedAt, started <= end else { return }
                if let cpu = process.cpu, cpu >= ProcessLoadReport.heavyCPU { observation.reason = .cpuAfterTurn }
                else if process.memory >= ProcessLoadReport.heavyMemory { observation.reason = .memoryAfterTurn }
                delay = 120
            case .attention, .stale, .unknown: return
            }
            if let old = observed[process.pid], old.started == started, old.sessionID == session.identity,
               old.folder == folder, old.root == root, old.signal == signal, old.reason == observation.reason {
                observation.since = old.since
            }
            next[process.pid] = observation
            guard let reason = observation.reason, now.timeIntervalSince(observation.since) >= delay,
                  session.phase != .running || now.timeIntervalSince(signal) >= 600 else { return }
            findings.append(ProcessFinding(sessionID: session.identity, label: session.projectName, folder: folder,
                                           process: process, reason: reason, match: match,
                                           since: observation.since, lastSignal: signal))
        }

        for (id, members) in report.sessionProcesses {
            guard let session = bySession[id], let root = members.first, let load = report.sessions[id],
                  !load.isApproximate else { continue }
            let quiet = load.cpu < 1 && members.allSatisfy { $0.cpu != nil }
            for process in members {
                observe(process, session: session, root: root.pid,
                        match: process.pid == root.pid ? .agentFolder : .child, quietTree: quiet, rootStarted: root.startedAt)
            }
        }

        // Only carry a former child across reparenting to launchd if we saw it
        // in a matched tree, its start time is unchanged and the root is gone.
        let live = Set(report.snapshot.processes.map(\.pid))
        for process in report.snapshot.processes where process.parent == 1 && next[process.pid] == nil {
            guard let prior = observed[process.pid], prior.started == process.startedAt,
                  prior.root != process.pid, !live.contains(prior.root),
                  let session = bySession[prior.sessionID], session.projectPath == prior.folder,
                  report.sessionProcesses[prior.sessionID] == nil else { continue }
            observe(process, session: session, root: prior.root, match: .formerChild)
        }
        // Desktop app servers often run outside any project. Flag only sustained
        // individual CPU use, without guessing a session, folder or turn state.
        var busy: [Unassigned: Date] = [:]
        for tree in report.unmatched where enabled.contains(tree.agent) {
            for process in tree.members where next[process.pid] == nil {
                guard let started = process.startedAt, started <= now, let cpu = process.cpu, cpu >= 90 else { continue }
                let key = Unassigned(pid: process.pid, started: started, root: tree.id, agent: tree.agent)
                let since = busySince[key] ?? now
                busy[key] = since
                if now.timeIntervalSince(since) >= 600 {
                    findings.append(ProcessFinding(sessionID: nil, label: tree.agent.title, folder: nil,
                                                   process: process, reason: .sustainedCPU, match: .unassigned,
                                                   since: since, lastSignal: nil))
                }
            }
        }
        busySince = busy
        observed = next
        return findings.sorted { $0.since != $1.since ? $0.since < $1.since : $0.id < $1.id }
    }
}

public extension DemoData {
    static func processFinding(at now: Date = Date()) -> ProcessFinding {
        ProcessFinding(sessionID: "codex:demo-finished", label: "studio-web", folder: "/demo/projects/studio-web",
                       process: ProcessSample(pid: 9421, parent: 1, name: "node", cpu: 47, memory: 430 << 20,
                                              startedAt: now.addingTimeInterval(-1200)),
                       reason: .cpuAfterTurn, match: .formerChild, since: now.addingTimeInterval(-245),
                       lastSignal: now.addingTimeInterval(-270))
    }
}
