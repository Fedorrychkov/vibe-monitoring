import Foundation
import SwiftUI
import VibeMonitoringCore

/// Samples processes every few seconds while enabled. Reading the process table is local and needs no permission.
@MainActor
final class ProcessLoadStore: ObservableObject {
    @Published private(set) var report: ProcessLoadReport?
    private(set) var findings: [ProcessFinding] = []
    private var watch = ProcessWatch()
    var ignore: (CodexSession) -> Bool = { _ in false }
    var monitoredAgents: () -> Set<AgentKind> = { Set(AgentKind.allCases) }
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(!enabled, forKey: "processLoadDisabled")
            enabled ? start() : stop()
        }
    }

    static let interval: UInt64 = 3_000_000_000
    private let sampler = ProcessSampler()
    private let demo: Bool
    private var polling: Task<Void, Never>?
    /// Sessions to match agent processes against, supplied by the monitor.
    var sessions: () -> [CodexSession] = { [] }

    init(demo: Bool) {
        self.demo = demo
        enabled = !UserDefaults.standard.bool(forKey: "processLoadDisabled")
        if demo { report = DemoData.processLoad() }
    }

    deinit { polling?.cancel() }

    func start() {
        guard enabled, !demo, polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sample()
                try? await Task.sleep(nanoseconds: Self.interval)
            }
        }
    }

    private func stop() {
        polling?.cancel()
        polling = nil
        watch = ProcessWatch()
        findings = []
        report = nil
    }

    private func sample() async {
        let snapshot = await sampler.sample()
        guard enabled, !Task.isCancelled else { return }
        let current = sessions()
        let next = ProcessLoadReport(snapshot: snapshot, sessions: current)
        findings = watch.update(next, sessions: current, ignoring: Set(current.filter(ignore).map(\.identity)),
                                enabled: monitoredAgents())
        report = next
    }
}

extension LoadGroup {
    var cpuText: String { "\(isApproximate ? "≈" : "")\(Int(cpu.rounded()))%" }

    func macCPUText(cores: Int) -> String {
        guard let share = macCPUPercent(cores: cores) else { return "—" }
        let value = share.formatted(.number.precision(.fractionLength(0...1)))
        return (isApproximate ? "≈" : "") + value + "%"
    }

    var memoryText: String { (isApproximate ? "≈" : "") + ByteCountFormatter.string(fromByteCount: Int64(clamping: memory), countStyle: .memory) }

    var symbol: String {
        switch kind {
        case .session, .agent: return "terminal"
        case .agentApp: return "macwindow"
        case .other: return memory >= ProcessLoadReport.heavyMemory && cpu < ProcessLoadReport.heavyCPU ? "memorychip" : "cpu"
        }
    }
}

extension MemoryPressure {
    var title: String {
        switch self {
        case .normal: return "normal"
        case .warning: return "high"
        case .critical: return "critical"
        }
    }

    var color: Color {
        switch self {
        case .normal: return .secondary
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

struct ProcessLoadCard: View {
    @ObservedObject var store: ProcessLoadStore
    @Environment(\.openWindow) private var openWindow
    let layout: DashboardLayoutStore

    var body: some View {
        if store.enabled { card }
    }

    private var card: some View {
        BlockCard(block: .load, symbol: "gauge.with.dots.needle.50percent", title: "Load", layout: layout,
                  problem: store.report?.snapshot.pressure == .critical) {
            if let snapshot = store.report?.snapshot { summary(snapshot) } else { Text("Measuring…") }
        } content: {
            if let report = store.report {
                if !store.findings.isEmpty {
                    Button {
                        NSApp.activate(ignoringOtherApps: true)
                        openWindow(id: "agent-diagnostics")
                    } label: {
                        Label("Review lingering processes (\(store.findings.count))", systemImage: "stethoscope")
                    }.buttonStyle(.borderless).foregroundStyle(.orange)
                }
                if report.groups.isEmpty && store.findings.isEmpty {
                    Text("No agent work or heavy process right now.").font(.system(size: 10)).foregroundStyle(.secondary)
                } else if !report.groups.isEmpty {
                    HStack(spacing: 8) {
                        Text("Process")
                        Spacer(minLength: 4)
                        Text("1 core").frame(width: 48, alignment: .trailing)
                        Text("Mac CPU").frame(width: 55, alignment: .trailing)
                        Text("Memory").frame(width: 64, alignment: .trailing)
                    }
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                    .help("100% in the first CPU column means one busy core. Mac CPU divides that load by \(report.snapshot.cores) active cores.")
                }
                ForEach(report.groups) { group in row(group, cores: report.snapshot.cores) }
            }
        }
        .help("CPU use is averaged over about 10 seconds. Mac CPU shows each process’s share across all cores. Memory is each process’s footprint. Agent sessions include builds and tools they started.")
    }

    private func summary(_ snapshot: ProcessLoadSnapshot) -> some View {
        HStack(spacing: 5) {
            if let cpu = snapshot.systemCPU { Text("CPU \(Int((cpu * 100).rounded()))%") }
            if let used = snapshot.memoryUsed {
                Text("·").foregroundStyle(.tertiary)
                Text("\(gigabytes(used)) of \(gigabytes(snapshot.memoryTotal)) GB")
            }
            if let pressure = snapshot.pressure, pressure != .normal {
                Text("·").foregroundStyle(.tertiary)
                Text("pressure \(pressure.title)").foregroundStyle(pressure.color)
            }
        }
        .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
        .help(snapshot.unreadable > 0
              ? "\(snapshot.unreadable) system processes of other users cannot be read without administrator rights; they count in the totals only."
              : "")
    }

    private func row(_ group: LoadGroup, cores: Int) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: group.symbol).foregroundStyle(group.isAgent ? .indigo : .secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title).lineLimit(1)
                if !group.busiest.isEmpty {
                    Text(group.busiest.joined(separator: ", ")).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(group.cpuText).frame(width: 48, alignment: .trailing)
                .accessibilityLabel("CPU relative to one core, \(group.cpuText)")
            Text(group.macCPUText(cores: cores))
                .foregroundStyle((group.macCPUPercent(cores: cores) ?? 0) >= 50 ? .orange : .primary)
                .frame(width: 55, alignment: .trailing)
                .accessibilityLabel("Mac CPU, \(group.macCPUText(cores: cores))")
            Text(group.memoryText).foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
        }
        .font(.system(size: 11)).monospacedDigit().lineLimit(1)
        .help(group.isApproximate ? "Estimated session attribution: multiple sessions or agents share this project." : "")
    }

    private func gigabytes(_ bytes: UInt64) -> String {
        (Double(bytes) / Double(1 << 30)).formatted(.number.precision(.fractionLength(bytes >= 10 << 30 ? 0 : 1)))
    }
}
