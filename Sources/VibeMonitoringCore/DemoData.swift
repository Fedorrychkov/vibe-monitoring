import Foundation

public enum DemoData {
    public static func quickpingSnapshot(at now: Date = Date()) -> QuickpingSnapshot {
        QuickpingSnapshot(sampledAt: now.addingTimeInterval(-12), services: [
            QuickpingService(id: "demo-api", name: "Orbit API", status: "operational", lastCheckedAt: now.addingTimeInterval(-20), latencyMs: 142, openIncidents: []),
            QuickpingService(id: "demo-assets", name: "Asset service", status: "degraded", lastCheckedAt: now.addingTimeInterval(-18), latencyMs: 1_900,
                             openIncidents: [QuickpingIncident(id: "demo-slow", reason: "slow", openedAt: now.addingTimeInterval(-600))]),
        ], truncated: false)
    }

    public static func snapshot(at now: Date = Date()) -> ScanSnapshot {
        var active = CodexSession(id: "demo-active")
        active.projectPath = "/demo/projects/orbit-api"
        active.title = "Speed up the test build"
        active.origin = "Codex Desktop"
        active.model = "example-model"
        active.phase = .running
        active.stateChangedAt = now.addingTimeInterval(-740)
        active.lastActivity = now.addingTimeInterval(-8)
        active.usage = TokenUsage(input: 124_000, cachedInput: 90_000, output: 12_400,
                                  reasoningOutput: 8_000, total: 136_400)
        active.primaryWindow = UsageWindow(usedPercent: 38, minutes: 300,
                                           resetsAt: now.addingTimeInterval(7_200))
        active.secondaryWindow = UsageWindow(usedPercent: 24, minutes: 10_080,
                                             resetsAt: now.addingTimeInterval(172_800))
        active.limitsObservedAt = active.lastActivity

        var finished = CodexSession(id: "demo-finished")
        finished.projectPath = "/demo/projects/studio-web"
        finished.title = "Retry failed webhooks"
        finished.origin = "Codex CLI"
        finished.model = "example-model"
        finished.phase = .completed
        finished.lastActivity = now.addingTimeInterval(-74)
        finished.stateChangedAt = finished.lastActivity
        finished.turnDuration = 125
        finished.usage = TokenUsage(input: 48_000, cachedInput: 30_000, output: 4_800, total: 52_800)

        var stale = CodexSession(id: "demo-stale")
        stale.projectPath = "/demo/projects/asset-kit"
        stale.title = "Resize app icons"
        stale.origin = "Codex Desktop"
        stale.phase = .running
        stale.lastActivity = now.addingTimeInterval(-900)

        var claude = CodexSession(id: "demo-claude", agent: .claude)
        claude.projectPath = "/demo/projects/billing-core"
        claude.title = "Add CSV export"
        claude.origin = "Claude Code · cli"
        claude.model = "example-model"
        claude.phase = .running
        claude.stateChangedAt = now.addingTimeInterval(-190)
        claude.backgroundAgents = 1
        claude.lastActivity = now.addingTimeInterval(-4)
        claude.usage = TokenUsage(input: 210_000, cachedInput: 180_000, cacheWriteInput: 20_000, output: 9_600, total: 219_600)
        claude.isPartialHistory = false

        var cursor = CodexSession(id: "demo-cursor", agent: .cursor)
        cursor.projectPath = "/demo/projects/landing"
        cursor.origin = "Cursor agent"
        cursor.phase = .completed
        cursor.lastActivity = now.addingTimeInterval(-300)
        cursor.stateChangedAt = cursor.lastActivity

        var waiting = CodexSession(id: "demo-waiting", agent: .claude)
        waiting.projectPath = "/demo/projects/docs-site"
        waiting.title = "Publish docs for 0.5"
        waiting.origin = "Claude Code · cli"
        waiting.model = "example-model"
        waiting.phase = .attention
        waiting.attention = .command
        waiting.lastActivity = now.addingTimeInterval(-420)
        waiting.stateChangedAt = waiting.lastActivity

        var question = CodexSession(id: "demo-question", agent: .claude)
        question.projectPath = "/demo/home/.codex/worktrees/invoices/orbit-api"
        question.title = "Fix invoice rounding"
        question.origin = "Claude Code · cli"
        question.model = "example-model"
        question.phase = .attention
        question.attention = .question
        question.lastActivity = now.addingTimeInterval(-60)
        question.stateChangedAt = question.lastActivity

        return ScanSnapshot(sessions: [active, claude, finished, cursor, stale, waiting, question], updatedAt: now)
    }

    /// Twelve waiting and twenty working sessions, for checking the panel under load.
    public static func manySessions(at now: Date = Date()) -> [CodexSession] {
        let names = ["Fix invoice rounding", "Move settings to tabs", "Add CSV export", "Clean up old migrations", "Update the login copy", "Cache project icons"]
        let projects = ["orbit-api", "billing-core", "studio-web", "landing"]
        return (0..<32).map { index in
            var value = CodexSession(id: "many-\(index)", agent: index.isMultiple(of: 2) ? .claude : .codex)
            value.projectPath = "/demo/projects/\(projects[index % 4])"
            value.title = names[index % names.count]
            value.phase = index < 12 ? .attention : .running
            value.attention = index < 12 ? [.question, .command, .lengthLimit][index % 3] : nil
            value.lastActivity = now.addingTimeInterval(-Double(index + 1) * (index < 12 ? 60 : 3))
            value.stateChangedAt = now.addingTimeInterval(-Double(index + 1) * 60)
            return value
        }
    }

    public static func worktrees(at now: Date = Date()) -> WorktreeSnapshot {
        func worktree(_ path: String, branch: String?, owner: WorktreeOwner, isMain: Bool = false,
                      status: WorktreeStatus? = WorktreeStatus(), merged: Bool? = false, age: TimeInterval,
                      prunable: Bool = false, active: Int = 0) -> AgentWorktree {
            var entry = WorktreeEntry(path: path)
            entry.branch = branch
            entry.head = String(repeating: isMain ? "01234567" : "9abcdef0", count: 5)
            entry.isPrunable = prunable
            var value = AgentWorktree(entry: entry, owner: owner, isMain: isMain)
            value.status = prunable ? nil : status
            value.mergedIntoDefault = prunable ? nil : merged
            value.lastCommitAt = now.addingTimeInterval(-age)
            value.activeSessions = active
            value.sessionIdentities = active > 0 ? ["demo"] : []
            return value
        }
        let dirty = WorktreeStatus.parse("## feat/invoices...origin/feat/invoices\n M src/api.swift\n M src/invoice.swift\nA  src/total.swift\n M tests/api.swift\n?? tests/fixtures/")
        var ahead = WorktreeStatus(); ahead.ahead = 2; ahead.upstream = "origin/fix/retry"
        var gone = WorktreeStatus(); gone.upstreamGone = true; gone.upstream = "origin/docs/readme"
        var orbit = WorktreeRepository(commonDir: "/demo/projects/orbit-api/.git", mainPath: "/demo/projects/orbit-api",
                                       defaultBranch: "origin/main", worktrees: [
            worktree("/demo/projects/orbit-api", branch: "main", owner: .main, isMain: true, age: 600),
            worktree("/demo/home/.codex/worktrees/invoices/orbit-api", branch: "feat/invoices", owner: .codex, status: dirty, age: 40, active: 1),
            worktree("/demo/home/.codex/worktrees/retry/orbit-api", branch: "fix/retry", owner: .codex, status: ahead, age: 7_200),
            worktree("/demo/home/.codex/worktrees/readme/orbit-api", branch: "docs/readme", owner: .codex, status: gone, age: 260_000),
            worktree("/demo/tmp/orbit-review-42", branch: nil, owner: .other, age: 900_000, prunable: true),
        ])
        orbit.github = GitHubRepository(origin: "https://github.com/example/orbit-api.git")
        let billing = WorktreeRepository(commonDir: "/demo/projects/billing-core/.git", mainPath: "/demo/projects/billing-core",
                                         defaultBranch: "origin/main", worktrees: [
            worktree("/demo/projects/billing-core", branch: "main", owner: .main, isMain: true, age: 3_000),
            worktree("/demo/projects/billing-core/.claude/worktrees/ledger", branch: "worktree-ledger", owner: .claude, merged: true, age: 90_000),
            worktree("/demo/tmp/claude-501/billing/scratchpad/wt-export", branch: "feat/export", owner: .claude, age: 1_200_000, prunable: true),
        ])
        return WorktreeSnapshot(repositories: [orbit, billing], updatedAt: now)
    }

    public static func worktreeSizes() -> [String: Int64] {
        ["/demo/home/.codex/worktrees/invoices/orbit-api": 412_000_000,
         "/demo/home/.codex/worktrees/retry/orbit-api": 398_000_000,
         "/demo/home/.codex/worktrees/readme/orbit-api": 401_000_000,
         "/demo/projects/billing-core/.claude/worktrees/ledger": 96_000_000]
    }

    public static func limits(at now: Date = Date()) -> [AgentLimitReport] {
        [AgentLimitReport(agent: .codex, windows: [
            UsageWindow(usedPercent: 38, minutes: 300, resetsAt: now.addingTimeInterval(7_200)),
            UsageWindow(usedPercent: 24, minutes: 10_080, resetsAt: now.addingTimeInterval(172_800)),
         ], observedAt: now.addingTimeInterval(-8), plan: "pro"),
         AgentLimitReport(agent: .claude, windows: [
            UsageWindow(usedPercent: 72, minutes: 300, resetsAt: now.addingTimeInterval(3_600)),
            UsageWindow(usedPercent: 41, minutes: 10_080, resetsAt: now.addingTimeInterval(400_000)),
         ], observedAt: now.addingTimeInterval(-30))]
    }

    public static let vpnServers: [(id: String, name: String)] = [
        ("demo-nl", "Netherlands · Amsterdam"), ("demo-de", "Germany · Frankfurt"), ("demo-fi", "Finland · Helsinki"),
    ]

    /// Fictional sites and servers for the routing and history previews.
    public static func routing(at now: Date = Date()) -> (VPNRoutingRules, [VPNTrafficEvent], [VPNTabVisit], VPNHealthHistory) {
        let id = { (n: Int) in UUID(uuidString: "00000000-0000-4000-8000-00000000000\(n)")! }
        let rules = VPNRoutingRules(defaultRoute: .vpn, entries: [
            VPNRoutingEntry(id: id(1), kind: .site, value: "bank.example", related: ["bank-id.example"], route: .direct),
            VPNRoutingEntry(id: id(2), kind: .site, value: "gov-services.example", route: .direct),
            VPNRoutingEntry(id: id(3), kind: .site, value: "video.example", route: .vpn, enabled: false),
            VPNRoutingEntry(id: id(4), kind: .network, value: "192.168.0.0/16", route: .direct),
        ])
        var events: [VPNTrafficEvent] = []
        var visits: [VPNTabVisit] = []
        for (offset, start) in [-900.0, -400].enumerated() {
            visits.append(VPNTabVisit(time: now.addingTimeInterval(start), host: "online.bank.example"))
            events += [VPNTrafficEvent(time: now.addingTimeInterval(start + 1), domain: "online.bank.example", route: .direct),
                       VPNTrafficEvent(time: now.addingTimeInterval(start + 2), domain: "api.bank-payments.example", route: .vpn),
                       VPNTrafficEvent(time: now.addingTimeInterval(start + 2), domain: "static.bankcdn.example", route: .vpn),
                       VPNTrafficEvent(time: now.addingTimeInterval(start + 3), domain: "metrics.analytics.example", route: .vpn)]
            if offset == 0 { events.append(VPNTrafficEvent(time: now.addingTimeInterval(start + 4), domain: "chat-widget.example", route: .vpn)) }
            for (step, other) in ["news.example", "shop.example", "mail.example"].enumerated() {
                let time = now.addingTimeInterval(start + 60 + Double(step) * 60)
                visits.append(VPNTabVisit(time: time, host: other))
                events.append(VPNTrafficEvent(time: time.addingTimeInterval(1), domain: "metrics.analytics.example", route: .vpn))
            }
        }
        var history = VPNHealthHistory()
        for minute in stride(from: 180, to: 0, by: -1) {
            let time = now.addingTimeInterval(-Double(minute) * 60)
            let node = minute > 95 ? "demo-fi" : "demo-nl"
            let failed = (minute >= 96 && minute <= 99) || minute <= 3 || minute == 40 || minute == 41
            history.append(VPNHealthEvent(time: time, kind: failed ? .checkFailed : .checkPassed, nodeID: node,
                                          milliseconds: failed ? nil : 80 + (minute * 37) % 90, detail: failed ? "Timeout" : nil), now: now)
            if minute == 95 { history.append(VPNHealthEvent(time: time.addingTimeInterval(5), kind: .autoSwitch, nodeID: "demo-nl", detail: "Netherlands · Amsterdam"), now: now) }
            if minute == 41 { history.append(VPNHealthEvent(time: time.addingTimeInterval(10), kind: .tunnelRestart, nodeID: "demo-nl", detail: "pathChanged"), now: now) }
            if minute == 60 { history.append(VPNHealthEvent(time: time.addingTimeInterval(20), kind: .networkChanged, detail: "Network available"), now: now) }
        }
        return (rules, events, visits, history)
    }

    /// Fictional process load matching the demo sessions.
    public static func processLoad(at now: Date = Date()) -> ProcessLoadReport {
        let gigabyte: UInt64 = 1 << 30, megabyte: UInt64 = 1 << 20
        let processes = [
            ProcessSample(pid: 100, parent: 1, name: "codex", directory: "/demo/projects/orbit-api", agent: .codex, cpu: 3, memory: 180 * megabyte),
            ProcessSample(pid: 101, parent: 100, name: "xcodebuild", cpu: 96, memory: 1_200 * megabyte),
            ProcessSample(pid: 102, parent: 101, name: "swift-frontend", cpu: 210, memory: 900 * megabyte),
            ProcessSample(pid: 200, parent: 1, name: "claude", directory: "/demo/projects/billing-core", agent: .claude, cpu: 4, memory: 300 * megabyte),
            ProcessSample(pid: 201, parent: 200, name: "node", cpu: 35, memory: 420 * megabyte),
            ProcessSample(pid: 250, parent: 1, name: "codex", directory: "/", agent: .codex, cpu: 1, memory: 120 * megabyte),
            ProcessSample(pid: 251, parent: 250, name: "node", cpu: 0, memory: 60 * megabyte),
            ProcessSample(pid: 300, parent: 1, name: "Google Chrome", cpu: 31, memory: 2_400 * megabyte),
            ProcessSample(pid: 400, parent: 1, name: "T3 Code", cpu: 6, memory: 700 * megabyte),
            ProcessSample(pid: 500, parent: 1, name: "Virtual machine", cpu: 2, memory: 6 * gigabyte),
            ProcessSample(pid: 600, parent: 1, name: "Finder", cpu: 1, memory: 90 * megabyte),
        ]
        let sample = ProcessLoadSnapshot(sampledAt: now, processes: processes, unreadable: 270, systemCPU: 0.41, cores: 10,
                                         memoryUsed: 21 * gigabyte, memoryTotal: 32 * gigabyte, pressure: .normal)
        return ProcessLoadReport(snapshot: sample, sessions: snapshot(at: now).sessions)
    }
}
