import Darwin
import Foundation

// MARK: - Samples

/// One readable process of the current user. Command arguments are never stored: `agent` is derived from them for
/// `node`/`bun` interpreters and the arguments are discarded.
public struct ProcessSample: Sendable, Equatable {
    public var pid: Int32
    public var parent: Int32
    /// From proc_bsdinfo. A reused PID must start a new observation.
    public var startedAt: Date?
    /// Outermost app bundle name (`Google Chrome` for its helpers) or the executable name.
    public var name: String
    /// Executable name, used to list what an agent is running (`xcodebuild`, `swift-frontend`).
    public var executable: String
    public var directory: String?
    public var agent: AgentKind?
    /// Percent of one core, averaged over the sampling window. Nil on the first sample of a process.
    public var cpu: Double?
    /// Physical footprint, the "Memory" column of Activity Monitor.
    public var memory: UInt64

    public init(pid: Int32, parent: Int32, name: String, executable: String? = nil, directory: String? = nil,
                agent: AgentKind? = nil, cpu: Double?, memory: UInt64, startedAt: Date? = nil) {
        self.pid = pid
        self.parent = parent
        self.startedAt = startedAt
        self.name = name
        self.executable = executable ?? name
        self.directory = directory
        self.agent = agent
        self.cpu = cpu
        self.memory = memory
    }
}

public enum MemoryPressure: Int, Sendable { case normal = 1, warning = 2, critical = 4 }

public struct ProcessLoadSnapshot: Sendable {
    public var sampledAt: Date
    public var processes: [ProcessSample]
    /// Processes of other users (system daemons) that macOS does not let an unprivileged app read.
    public var unreadable: Int
    /// Busy share of all cores, 0…1, over the sampling window.
    public var systemCPU: Double?
    public var cores: Int
    public var memoryUsed: UInt64?
    public var memoryTotal: UInt64
    public var pressure: MemoryPressure?

    public init(sampledAt: Date = Date(), processes: [ProcessSample], unreadable: Int = 0, systemCPU: Double? = nil,
                cores: Int = ProcessInfo.processInfo.activeProcessorCount, memoryUsed: UInt64? = nil,
                memoryTotal: UInt64 = ProcessInfo.processInfo.physicalMemory, pressure: MemoryPressure? = nil) {
        self.sampledAt = sampledAt
        self.processes = processes
        self.unreadable = unreadable
        self.systemCPU = systemCPU
        self.cores = cores
        self.memoryUsed = memoryUsed
        self.memoryTotal = memoryTotal
        self.pressure = pressure
    }
}

// MARK: - Grouping

public struct LoadGroup: Sendable, Identifiable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// An agent CLI matched to a session in the list, with everything it started.
        case session(String)
        /// An agent CLI whose session is not in the list.
        case agent(AgentKind)
        /// An app known to host agents (T3 Code, Claude, Codex, Cursor …).
        case agentApp
        case other
    }

    public var id: String
    public var title: String
    public var kind: Kind
    public var cpu: Double
    public var memory: UInt64
    public var processCount: Int
    /// The busiest processes inside the group other than the agent itself, by name.
    public var busiest: [String]
    /// Multiple sessions or agent processes share this project; the session attribution is a guess.
    public var isApproximate: Bool = false

    public var isAgent: Bool { if case .other = kind { return false } else { return true } }

    /// Share of available CPU time across the active logical cores, in percent.
    public func macCPUPercent(cores: Int) -> Double? {
        guard cores > 0 else { return nil }
        return min(100, max(0, cpu / Double(cores)))
    }
}

public struct ProcessLoadReport: Sendable {
    public struct UnmatchedTree: Sendable, Identifiable {
        public let agent: AgentKind
        public let root: ProcessSample
        public let members: [ProcessSample]
        public let load: LoadGroup
        public var id: Int32 { root.pid }
    }

    public private(set) var unmatched: [UnmatchedTree] = []
    /// Load per session identity (`CodexSession.identity`).
    public var sessions: [String: LoadGroup]
    /// The matched CLI followed by its children, including groups below the display threshold.
    public private(set) var sessionProcesses: [String: [ProcessSample]] = [:]
    /// Busy agent sessions, agent apps, unmatched agent CLIs and heavy processes, busiest first.
    public var groups: [LoadGroup]
    public var snapshot: ProcessLoadSnapshot

    /// Agent apps and unmatched agent CLIs are listed from this load …
    public static let agentCPU = 5.0
    public static let agentMemory: UInt64 = 500 << 20
    /// … everything else only when it is heavy.
    public static let heavyCPU = 25.0
    public static let heavyMemory: UInt64 = 1536 << 20
    public static let maximumGroups = 6

    /// Agent processes are matched to sessions of the same agent by working directory. When several processes share a
    /// project, the busiest goes to the session that is running or was active last.
    public init(snapshot: ProcessLoadSnapshot, sessions: [CodexSession]) {
        self.snapshot = snapshot
        let byPID = Dictionary(snapshot.processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var children: [Int32: [Int32]] = [:]
        for process in snapshot.processes where process.parent != process.pid { children[process.parent, default: []].append(process.pid) }

        // An agent root is an agent process whose parent is not the same agent (wrappers and workers collapse).
        let roots = snapshot.processes.filter { process in
            guard let agent = process.agent else { return false }
            return byPID[process.parent]?.agent != agent
        }
        let rootPIDs = Set(roots.map(\.pid))
        var owned: [Int32: [ProcessSample]] = [:]
        for root in roots {
            var members: [ProcessSample] = []
            var stack = [root.pid]
            while let pid = stack.popLast() {
                guard let process = byPID[pid] else { continue }
                members.append(process)
                stack += (children[pid] ?? []).filter { !rootPIDs.contains($0) }
            }
            owned[root.pid] = members
        }
        let claimed = Set(owned.values.flatMap { $0.map(\.pid) })

        func group(_ id: String, _ title: String, _ kind: LoadGroup.Kind, _ members: [ProcessSample], root: Int32?) -> LoadGroup {
            var busiest: [String: Double] = [:]
            for member in members where members.count > 1 && member.pid != root && member.executable != title { busiest[member.executable, default: 0] += member.cpu ?? 0 }
            return LoadGroup(
                id: id, title: title, kind: kind,
                cpu: members.reduce(0) { $0 + ($1.cpu ?? 0) },
                memory: members.reduce(0) { $0 &+ $1.memory },
                processCount: members.count,
                busiest: busiest.filter { $0.value >= 1 }.sorted { $0.value > $1.value }.prefix(3).map(\.key)
            )
        }

        var sessionLoads: [String: LoadGroup] = [:]
        var listed: [LoadGroup] = []
        let ordered = roots.map { root in (root, owned[root.pid] ?? [root]) }
            .sorted { $0.1.reduce(0) { $0 + ($1.cpu ?? 0) } > $1.1.reduce(0) { $0 + ($1.cpu ?? 0) } }
        var available = sessions.sorted { lhs, rhs in
            let left = lhs.phase == .running || lhs.phase == .attention, right = rhs.phase == .running || rhs.phase == .attention
            if left != right { return left }
            return (lhs.lastActivity ?? .distantPast) > (rhs.lastActivity ?? .distantPast)
        }
        for (root, members) in ordered {
            guard let agent = root.agent else { continue }
            let directory = root.directory.map(Self.normalized)
            if let directory, let index = available.firstIndex(where: {
                $0.agent == agent && $0.projectPath.map(Self.normalized) == directory
            }) {
                let session = available.remove(at: index)
                var load = group(session.identity, "\(agent.title) · \(session.projectName)",
                                 .session(session.identity), members, root: root.pid)
                let candidates = sessions.filter {
                    $0.agent == agent && $0.projectPath.map(Self.normalized) == directory
                }
                let activeCandidates = candidates.filter { $0.phase == .running || $0.phase == .attention }
                load.isApproximate = (activeCandidates.isEmpty ? candidates : activeCandidates).count != 1 || roots.filter {
                    $0.agent == agent && $0.directory.map(Self.normalized) == directory
                }.count != 1
                sessionLoads[session.identity] = load
                sessionProcesses[session.identity] = members
                listed.append(load)
                continue
            }
            let place = directory.map { URL(fileURLWithPath: $0).lastPathComponent }.flatMap { $0.isEmpty || $0 == "/" ? nil : $0 }
            let load = group("agent:\(root.pid)", place.map { "\(agent.title) · \($0)" } ?? agent.title,
                             .agent(agent), members, root: root.pid)
            unmatched.append(UnmatchedTree(agent: agent, root: root, members: members, load: load))
            listed.append(load)
        }

        var byName: [String: [ProcessSample]] = [:]
        for process in snapshot.processes where !claimed.contains(process.pid) { byName[process.name, default: []].append(process) }
        for (name, members) in byName {
            let kind: LoadGroup.Kind = Self.agentApps.contains { name.hasPrefix($0) } ? .agentApp : .other
            listed.append(group("app:\(name)", name, kind, members, root: nil))
        }

        groups = listed.filter { group in
            let (cpu, memory) = group.isAgent ? (Self.agentCPU, Self.agentMemory) : (Self.heavyCPU, Self.heavyMemory)
            return group.cpu >= cpu || group.memory >= memory
        }
        .sorted { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.memory > $1.memory }
        .prefix(Self.maximumGroups).map { $0 }
        self.sessions = sessionLoads
    }

    /// Only a fresh, unambiguous process match can extend a running turn's journal signal.
    public func displayPhase(for session: CodexSession, at now: Date = Date()) -> SessionPhase {
        let phase = session.displayPhase(at: now)
        let age = now.timeIntervalSince(snapshot.sampledAt)
        guard phase == .stale, session.phase == .running, (0...15).contains(age),
              let load = sessions[session.identity], !load.isApproximate, load.cpu >= 10 else { return phase }
        return .running
    }

    /// App bundles that host coding agents; their helpers are summed under the app name.
    public static let agentApps = ["T3 Code", "Claude", "Codex", "ChatGPT", "Cursor", "Windsurf", "Antigravity", "Kiro",
                                   "Trae", "Visual Studio Code", "Code - Insiders", "VSCodium", "Zed", "Warp", "Ollama", "LM Studio"]

    static func normalized(_ path: String) -> String {
        var path = (path as NSString).standardizingPath
        if path.hasPrefix("/private/"), !path.hasPrefix("/private/var/db") { path.removeFirst("/private".count) }
        return path
    }

    /// The agent an executable belongs to. `arguments` is only consulted for interpreters and never kept.
    public static func agent(path: String, arguments: [String] = []) -> AgentKind? {
        let executable = (path as NSString).lastPathComponent
        if path.contains("/claude/versions/") || executable == "claude" { return .claude }
        switch executable {
        case "codex": return .codex
        case "cursor-agent": return .cursor
        case "gemini": return .gemini
        case "qwen": return .qwen
        case "opencode": return .opencode
        case "cline": return .cline
        case "node", "bun":
            for argument in arguments.prefix(3) {
                if argument.contains("@anthropic-ai/claude-code") { return .claude }
                if argument.contains("@openai/codex") { return .codex }
                if argument.contains("@google/gemini-cli") { return .gemini }
                if argument.contains("@qwen-code/") { return .qwen }
                if argument.contains("opencode-ai") { return .opencode }
                if argument.contains("cursor-agent") { return .cursor }
                if argument.contains("@cline/") || argument.hasSuffix("/cline") { return .cline }
            }
            return nil
        default: return nil
        }
    }

    /// `/Applications/Google Chrome.app/Contents/Frameworks/…/Helper.app/…/Helper` → `Google Chrome`.
    public static func displayName(path: String, fallback: String) -> String {
        if let range = path.range(of: ".app/") ?? (path.hasSuffix(".app") ? path.range(of: ".app", options: .backwards) : nil) {
            let bundle = path[..<range.lowerBound]
            if let slash = bundle.lastIndex(of: "/") { return String(bundle[bundle.index(after: slash)...]) }
        }
        let executable = (path as NSString).lastPathComponent
        if executable == "com.apple.Virtualization.VirtualMachine" { return "Virtual machine" }
        return executable.isEmpty ? fallback : executable
    }
}

// MARK: - Sampling

/// Reads the current user's processes with libproc. No privileges: other users' processes are only counted.
public actor ProcessSampler {
    private struct Identity: Hashable { let pid: Int32; let started: UInt64 }
    private struct Static { let name: String; let executable: String; let agent: AgentKind? }
    private struct Reading { let wall: UInt64; let times: [Identity: UInt64]; let ticks: (busy: UInt64, total: UInt64)? }

    /// CPU is averaged over at least this long, so one busy second does not mark a process heavy.
    private let window: UInt64
    private var readings: [Reading] = []
    private var statics: [Identity: Static] = [:]
    private let timebase: (numer: UInt64, denom: UInt64)
    private let user = getuid()

    public init(window: TimeInterval = 9) {
        self.window = UInt64(window * 1e9)
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebase = (UInt64(max(info.numer, 1)), UInt64(max(info.denom, 1)))
    }

    public func sample(now: Date = Date()) -> ProcessLoadSnapshot {
        let wall = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var pids = [Int32](repeating: 0, count: 4096)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        // The newest reading at least one window old, or the oldest one we have.
        let baseReading = readings.last { wall - $0.wall >= window } ?? readings.first
        let base = baseReading?.times ?? [:]
        let elapsed = baseReading.map { Double(wall - $0.wall) } ?? 0

        var processes: [ProcessSample] = []
        var times: [Identity: UInt64] = [:]
        var unreadable = 0
        var seen = Set<Identity>()
        for pid in pids.prefix(max(0, count)) where pid > 0 {
            var bsd = proc_bsdinfo()
            // Other users' processes refuse task information to an unprivileged app.
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { unreadable += 1; continue }
            guard bsd.pbi_uid == user else { unreadable += 1; continue }
            var usage = rusage_info_v4()
            let read = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard read == 0 else { unreadable += 1; continue }
            let identity = Identity(pid: pid, started: bsd.pbi_start_tvsec &* 1_000_000 &+ bsd.pbi_start_tvusec)
            seen.insert(identity)
            let static_ = statics[identity] ?? describe(pid: pid, bsd: bsd)
            statics[identity] = static_
            let time = (usage.ri_user_time &+ usage.ri_system_time) &* timebase.numer / timebase.denom
            times[identity] = time
            var cpu: Double?
            if let previous = base[identity], elapsed > 0, time >= previous { cpu = Double(time - previous) / elapsed * 100 }
            processes.append(ProcessSample(
                pid: pid, parent: Int32(bsd.pbi_ppid), name: static_.name, executable: static_.executable,
                directory: static_.agent == nil ? nil : Self.directory(pid: pid), agent: static_.agent, cpu: cpu, memory: usage.ri_phys_footprint,
                startedAt: Date(timeIntervalSince1970: Double(identity.started) / 1_000_000)
            ))
        }
        statics = statics.filter { seen.contains($0.key) }
        let ticks = Self.cpuTicks()
        var systemCPU: Double?
        if let ticks, let previous = baseReading?.ticks, ticks.total > previous.total {
            systemCPU = min(1, max(0, Double(ticks.busy &- previous.busy) / Double(ticks.total - previous.total)))
        }
        readings.append(Reading(wall: wall, times: times, ticks: ticks))
        // Drop readings that a newer one, itself at least a window old, already replaces.
        while readings.count > 2, wall - readings[1].wall >= window { readings.removeFirst() }
        let (used, pressure) = Self.memory()
        return ProcessLoadSnapshot(sampledAt: now, processes: processes, unreadable: unreadable, systemCPU: systemCPU,
                                   memoryUsed: used, pressure: pressure)
    }

    private func describe(pid: Int32, bsd: proc_bsdinfo) -> Static {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : ""
        let fallback = withUnsafeBytes(of: bsd.pbi_name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let executable = path.isEmpty ? fallback : (path as NSString).lastPathComponent
        let interpreter = executable == "node" || executable == "bun"
        return Static(name: ProcessLoadReport.displayName(path: path, fallback: fallback), executable: executable,
                      agent: ProcessLoadReport.agent(path: path, arguments: interpreter ? Self.arguments(pid: pid) : []))
    }

    private static func directory(pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        return path.isEmpty ? nil : path
    }

    /// The first arguments after the executable path; only used to recognise an agent package.
    private static func arguments(pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var data = [UInt8](repeating: 0, count: min(size, 64 * 1024))
        size = data.count
        guard sysctl(&mib, 3, &data, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let argc = data.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, data[index] != 0 { index += 1 }   // executable path
        while index < size, data[index] == 0 { index += 1 }   // padding
        var result: [String] = []
        while index < size, result.count < min(Int(argc), 4) {
            let start = index
            while index < size, data[index] != 0 { index += 1 }
            result.append(String(decoding: data[start..<index], as: UTF8.self))
            index += 1
        }
        return Array(result.dropFirst())
    }

    /// Busy and total ticks over all cores.
    private static func cpuTicks() -> (busy: UInt64, total: UInt64)? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        var busy: UInt64 = 0, total: UInt64 = 0
        for core in 0..<Int(count) {
            let base = core * Int(CPU_STATE_MAX)
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            busy += user + system + nice
            total += user + system + nice + idle
        }
        return (busy, total)
    }

    /// "Memory Used" as in Activity Monitor: app memory, wired and compressed.
    private static func memory() -> (UInt64?, MemoryPressure?) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        var used: UInt64?
        if result == KERN_SUCCESS {
            let page = UInt64(vm_kernel_page_size)
            let app = UInt64(stats.internal_page_count) &- min(UInt64(stats.internal_page_count), UInt64(stats.purgeable_count))
            used = (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
        }
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let pressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0
            ? MemoryPressure(rawValue: Int(level)) : nil
        return (used, pressure)
    }
}
