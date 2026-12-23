import Darwin
import Foundation

/// Commands and links that continue an existing session. Building them has no side effects.
public enum AgentActions {
    /// Session ids go into a shell script and a URL.
    static func isSafeID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && !id.hasPrefix("-") && id.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D || $0 == 0x5F
        }
    }

    /// Name of the CLI that can resume this agent's sessions.
    public static func executable(for agent: AgentKind) -> String? {
        switch agent {
        case .claude: return "claude"
        case .codex: return "codex"
        case .cursor: return "cursor-agent"
        case .gemini, .qwen, .opencode, .cline: return nil
        }
    }

    /// Only the fallback that starts a new process needs this check. Opening an existing host is safe.
    public static func canResumeInTerminal(_ session: CodexSession, load: ProcessLoadReport?, now: Date = Date()) -> Bool {
        let phase = load?.displayPhase(for: session, at: now) ?? session.displayPhase(at: now)
        return phase != .running && phase != .attention && !SessionSections.isWaiting(session, at: now)
    }

    public static func resumeArguments(for session: CodexSession) -> [String]? {
        guard isSafeID(session.id) else { return nil }
        switch session.agent {
        case .claude, .cursor: return ["--resume", session.id]
        case .codex: return ["resume", session.id]
        case .gemini, .qwen, .opencode, .cline: return nil
        }
    }

    /// Opened by a terminal; it deletes itself first, so the command does not stay on disk.
    public static func resumeScript(for session: CodexSession, executable: String, codexHome: String? = nil) -> String? {
        guard let arguments = resumeArguments(for: session), let path = session.projectPath, !path.isEmpty else { return nil }
        let quote = ClaudeStatusLineBridge.shellQuoted
        var environment = session.agent == .codex ? codexHome.map { "CODEX_HOME=\(quote($0)) " } ?? "" : ""
        if session.agent == .claude {
            guard session.claudeRoute != .unavailable else { return nil }
            if session.claudeRoute == .team {
                let client = URL(fileURLWithPath: executable)
                guard client.lastPathComponent == "tcclaude", executable.hasPrefix("/") else { return nil }
                // The npm wrapper needs the matching Node on PATH and launches claude by name.
                environment = "PATH=\(quote(client.deletingLastPathComponent().path)):\"$HOME/.local/bin:$PATH\" "
            }
        }
        return """
        #!/bin/sh
        rm -f -- "$0"
        cd -- \(quote(path)) || exit 1
        \(environment)exec \(([executable] + arguments).map(quote).joined(separator: " "))

        """
    }

    public static func codexLink(for session: CodexSession) -> URL? {
        guard session.agent == .codex, UUID(uuidString: session.id) != nil else { return nil }
        return URL(string: "codex://threads/\(session.id)")
    }

    public static let maximumMessage = 20_000

    /// `resume` also asks Codex to continue an idle thread; a running one takes the message by itself.
    public static func codexQueueArguments(for session: CodexSession, message: String, resume: Bool) -> [String]? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard session.agent == .codex, UUID(uuidString: session.id) != nil, !text.isEmpty, text.count <= maximumMessage,
              !text.contains("\0") else { return nil }
        // One argument, so a message that starts with a dash is not read as an option.
        return ["queue", "--thread", session.id, "--message=\(text)"] + (resume ? ["--resume"] : [])
    }

    /// GUI apps do not get the shell's PATH.
    public static func find(_ name: String, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)) -> String? {
        ["\(home.path)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home.path)/.bun/bin", "\(home.path)/.npm-global/bin"]
            .map { "\($0)/\(name)" }.first(where: isExecutable)
    }

    /// Ids in `claude agents --json`. Nil when the output is not understood: an unknown state is not "closed".
    public static func openClaudeSessions(_ data: Data) -> Set<String>? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        let ids = list.compactMap { $0["sessionId"] as? String }
        return ids.count == list.count ? Set(ids) : nil
    }
}

public extension ProcessLoadSnapshot {
    /// The agent processes working in this session's project; workers of the same agent are not counted separately.
    func agentRoots(for session: CodexSession) -> [Int32] {
        guard let path = session.projectPath.map(ProcessLoadReport.normalized) else { return [] }
        let agents = Dictionary(processes.map { ($0.pid, $0.agent) }, uniquingKeysWith: { first, _ in first })
        return processes.filter {
            $0.agent == session.agent && $0.directory.map(ProcessLoadReport.normalized) == path
                && agents[$0.parent].flatMap { $0 } != session.agent
        }.map(\.pid)
    }

    /// Also works for root's processes: a terminal starts shells through `login`.
    static func parent(of pid: Int32) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
