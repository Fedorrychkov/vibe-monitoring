import AppKit
import SwiftUI
import VibeMonitoringCore

extension SessionPhase {
    var color: Color {
        switch self {
        case .running: return .indigo
        case .completed: return .teal
        case .attention, .stale: return .orange
        case .interrupted, .unknown: return .secondary
        }
    }

    var symbol: String {
        switch self {
        case .running: return "bolt.fill"
        case .completed: return "checkmark.circle.fill"
        case .attention: return "hand.raised.fill"
        case .stale: return "clock"
        case .interrupted: return "pause.circle"
        case .unknown: return "questionmark.circle"
        }
    }
}

struct DashboardView: View {
    @ObservedObject var store: MonitorStore
    @Environment(\.openWindow) private var openWindow
    var popover = false

    private var versionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build.map { "v\(version) (\($0))" } ?? "v\(version)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 24, weight: .semibold)).foregroundStyle(.indigo)
                    .frame(width: 42, height: 42).background(.indigo.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("VibeMonitoring").font(.system(size: 18, weight: .bold, design: .rounded))
                    Text("Your agents. One glance.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(store.isDemo ? "DEMO" : "MAC")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.secondary.opacity(0.10), in: Capsule())
            }
            .padding(20)

            HStack(spacing: 10) {
                MetricCard(value: "\(store.activeCount)", title: "Active turns", symbol: "bolt.fill", color: .indigo)
                MetricCard(value: "\(store.snapshot.sessions.count)", title: "Recent sessions", symbol: "square.stack.3d.up", color: .teal)
            }.padding(.horizontal, 20)

            if let issue = store.snapshot.issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 20).padding(.bottom, 10)
            }

            ScrollView {
                LazyVStack(spacing: 10) {
                    VPNView(store: store.vpn, activeTurns: store.activeCount)
                    ProcessLoadCard(store: store.load)
                    LimitsCard(store: store)
                    QuickpingView(store: store.quickping)
                    WorktreeSummaryCard(store: store.worktrees)
                    HStack {
                        Label("Agents", systemImage: "terminal").font(.headline)
                        Spacer()
                        Picker("Agent", selection: $store.agentFilter) {
                            Text("All").tag(AgentKind?.none)
                            ForEach(AgentKind.allCases.filter { store.enabledAgents.contains($0) }) { agent in
                                Text(agent.title).tag(AgentKind?.some(agent))
                            }
                        }.labelsHidden().pickerStyle(.menu).fixedSize().font(.caption)
                        Toggle("Show finished", isOn: $store.showFinished).toggleStyle(.checkbox).font(.caption)
                    }.padding(.top, 10)
                    if store.visibleSessions.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "terminal").font(.largeTitle).foregroundStyle(.secondary)
                            Text("No sessions to show").font(.headline)
                            Text(store.enabledAgents.isEmpty ? "All agents are turned off in Settings."
                                 : "Start a local Codex, Claude Code or Cursor agent session, or check agent settings.")
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity).padding(.vertical, 36)
                    }
                    ForEach(store.visibleSessions, id: \.identity) { session in
                        SessionCard(session: session, load: store.load.report?.sessions[session.identity],
                                    phase: store.displayPhase(for: session),
                                    initiallyExpanded: store.isDemo && store.displayPhase(for: session) == .running)
                    }
                }.padding(.horizontal, 20).padding(.bottom, 16)
            }.padding(.top, 16)

            VStack(alignment: .leading, spacing: 8) {
                Text("Activity comes from local agent transcripts and databases. Some statuses are inferred; a quiet or crashed process may leave a stale signal.")
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Label("Agents read only", systemImage: "lock.shield").font(.caption2).foregroundStyle(.secondary)
                    Text(versionLabel).font(.caption2).foregroundStyle(.secondary)
                        .help("Application version and build")
                    Spacer()
                    Button { Task { await store.refresh(); await store.quickping.refresh() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }.help("Refresh journals and Quickping").disabled(store.isRefreshing)
                    if popover {
                        Button { NSApp.activate(ignoringOtherApps: true); openWindow(id: "dashboard") } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                        }.help("Open dashboard")
                    }
                    Button { NSApp.activate(ignoringOtherApps: true); openWindow(id: "preferences") } label: {
                        Image(systemName: "gearshape")
                    }.help("Settings")
                    Menu {
                        Button("Quit · keep current network mode") { NSApp.terminate(nil) }
                        Button("Quit and allow direct Internet…") {
                            VPNActionConfirmation.perform("Quit and allow direct Internet", direct: true, activeTurns: store.activeCount) {
                                store.vpn.allowDirect(quit: true)
                            }
                        }.disabled(store.vpn.busy || !store.vpn.networkLock.ready)
                    } label: { Image(systemName: "power") }.menuStyle(.borderlessButton).fixedSize().help("Quit and network access options")
                }.buttonStyle(.borderless)
            }.padding(.horizontal, 20).padding(.vertical, 12).background(.secondary.opacity(0.04))
        }
        .frame(minWidth: 420, idealWidth: 440, maxWidth: .infinity)
        .frame(height: popover ? 650 : nil)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct MetricCard: View {
    let value: String
    let title: String
    let symbol: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Image(systemName: symbol).font(.caption).foregroundStyle(color)
            Text(value).font(.system(size: 29, weight: .semibold, design: .rounded))
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(color.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct SessionCard: View {
    let session: CodexSession
    var load: LoadGroup?
    private let phase: SessionPhase
    @State private var expanded: Bool

    init(session: CodexSession, load: LoadGroup? = nil, phase: SessionPhase? = nil, initiallyExpanded: Bool = false) {
        self.session = session
        self.load = load
        self.phase = phase ?? session.displayPhase()
        _expanded = State(initialValue: initiallyExpanded)
    }

    /// A long build writes nothing to the journal; a busy agent process still means the turn is running.
    private var busyWithoutSignal: Bool { phase == .running && session.displayPhase() == .stale }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: phase.symbol).foregroundStyle(phase.color).frame(width: 18)
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.projectName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 5) {
                        Text(session.agent.title).foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.tertiary)
                        Text(phase.title).foregroundStyle(phase.color)
                        if session.activeSubagentCount > 0 {
                            Text("·").foregroundStyle(.tertiary)
                            Text(session.activeSubagentCount == 1 ? "1 subagent" : "\(session.activeSubagentCount) subagents")
                                .foregroundStyle(.secondary)
                        }
                        if let date = session.statusTimestamp {
                            Text("·").foregroundStyle(.tertiary)
                            if phase != .completed && phase != .interrupted {
                                Text("Activity").foregroundStyle(.secondary)
                            }
                            Text(date, format: .relative(presentation: .numeric)).foregroundStyle(.secondary)
                        }
                    }.font(.system(size: 10))
                }
                Spacer(minLength: 4)
                Button { expanded.toggle() } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel(expanded ? "Hide session details" : "Show session details")
            }

            if let load {
                HStack(spacing: 5) {
                    Image(systemName: "gauge.with.dots.needle.50percent").foregroundStyle(.secondary)
                    Text("CPU \(load.cpuText)").foregroundStyle(load.cpu >= 100 ? .orange : .primary)
                    Text("·").foregroundStyle(.tertiary)
                    Text(load.memoryText)
                    if !load.busiest.isEmpty {
                        Text("·").foregroundStyle(.tertiary)
                        Text(load.busiest.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if busyWithoutSignal {
                        Text("·").foregroundStyle(.tertiary)
                        Text("no journal writes").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 10)).monospacedDigit()
                .help(load.isApproximate
                      ? "Estimated attribution: multiple sessions or agents share this project. This load does not change the session status."
                      : "Agent process and everything it started. CPU is a percentage of one core, averaged over about 10 seconds.")
            }

            if let usage = session.usage {
                Text(session.usageCaption).font(.system(size: 9)).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    token("IN", usage.input)
                    token("CACHE", usage.cachedInput)
                    token("OUT", usage.output)
                    Spacer(minLength: 0)
                }
            }

            if expanded {
                Divider()
                LabeledContent("Source", value: session.origin ?? session.agent.title)
                LabeledContent("Model", value: session.model ?? "Not in recent events")
                LabeledContent("Session", value: session.shortID)
                if let duration = session.turnDuration {
                    LabeledContent("Turn duration", value: Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
                }
                if let primary = session.primaryWindow { QuotaView(window: primary, agent: session.agent) }
                if let secondary = session.secondaryWindow { QuotaView(window: secondary, agent: session.agent) }
                if let usage = session.usage {
                    Text("\(session.usageCaption): \(usage.total.formatted()) tokens. Cached input is part of input; reasoning is part of output. These counters are not a bill.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                if let path = session.projectPath {
                    Button("Open project folder") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                        .buttonStyle(.plain).foregroundStyle(.tint)
                        .font(.caption).disabled(!FileManager.default.fileExists(atPath: path))
                }
            }
        }
        .font(.caption)
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.13)))
    }

    private func token(_ label: String, _ value: Int64) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 8, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
            Text(value.formatted(.number.notation(.compactName)))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
        }
    }
}

extension CodexSession {
    var usageCaption: String {
        switch agent {
        case .codex: return "Recorded thread totals"
        // Claude Code records per-message usage; a bounded tail sums only the recent part.
        case .claude: return isPartialHistory ? "Totals from the recent transcript tail" : "Recorded session totals"
        case .cursor, .opencode, .cline: return "Recorded totals"
        // Per-response usage summed over the part of the chat that was read.
        case .gemini, .qwen: return isPartialHistory ? "Totals from the recent chat tail" : "Recorded session totals"
        }
    }
}

@MainActor
enum DemoPreview {
    static func writeDashboard(to path: String) throws {
        let monitor = MonitorStore(demo: true, startPolling: false)
        try render(DashboardView(store: monitor, popover: true), size: NSSize(width: 440, height: 650), to: path)
    }

    static func write(to path: String) throws {
        let snapshot = DemoData.snapshot()
        let monitor = MonitorStore(demo: true, startPolling: false)
        monitor.refreshClaudeLimits()
        let content = VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "waveform.path.ecg").font(.title).foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 3) {
                    Text("VibeMonitoring").font(.system(size: 22, weight: .bold, design: .rounded))
                    Text("Your agents. One glance.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("DEMO").font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(6).background(.indigo.opacity(0.08), in: Capsule())
            }.padding(.bottom, 6)
            HStack {
                MetricCard(value: "\(snapshot.activeCount())", title: "Active turns", symbol: "bolt.fill", color: .indigo)
                MetricCard(value: "\(snapshot.sessions.count)", title: "Recent sessions", symbol: "square.stack.3d.up", color: .teal)
            }
            VPNView(store: VPNStore(demo: true), showsSettings: false)
            LimitsCard(store: monitor)
            WorktreeSummaryCard(store: monitor.worktrees)
            Label("Agents", systemImage: "terminal").font(.headline).padding(.top, 6)
            ForEach(snapshot.sessions, id: \.identity) { session in
                SessionCard(session: session, initiallyExpanded: session.displayPhase() == .running)
            }
            QuickpingView(store: QuickpingStore(demo: true))
            Label("Agents local · Quickping optional · Demo data", systemImage: "lock.shield")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(22).frame(width: 460)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let tiff = renderer.nsImage?.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "VibeMonitoring.Preview", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Could not render demo components"])
        }
        try png.write(to: URL(fileURLWithPath: path))
    }
}
