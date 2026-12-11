import Foundation
import SwiftUI
import VibeMonitoringCore

/// Samples processes every few seconds while enabled. Reading the process table is local and needs no permission.
@MainActor
final class ProcessLoadStore: ObservableObject {
    @Published private(set) var report: ProcessLoadReport?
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
        report = nil
    }

    private func sample() async {
        let snapshot = await sampler.sample()
        guard enabled else { return }
        report = ProcessLoadReport(snapshot: snapshot, sessions: sessions())
    }
}

extension LoadGroup {
    var cpuText: String { "\(isApproximate ? "≈" : "")\(Int(cpu.rounded()))%" }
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

    var body: some View {
        if store.enabled { card }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "gauge.with.dots.needle.50percent").foregroundStyle(.indigo).frame(width: 18)
                Text("Load").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                if let snapshot = store.report?.snapshot { summary(snapshot) }
            }
            if let report = store.report {
                if report.groups.isEmpty {
                    Text("No agent work or heavy process right now.").font(.system(size: 10)).foregroundStyle(.secondary)
                        .padding(.leading, 28)
                }
                ForEach(report.groups) { group in row(group, cores: report.snapshot.cores) }
            } else {
                Text("Measuring…").font(.system(size: 10)).foregroundStyle(.secondary).padding(.leading, 28)
            }
        }
        .font(.caption)
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.13)))
        .help("CPU is a percentage of one core, as in Activity Monitor, averaged over about 10 seconds. Memory is each process's footprint. Agent sessions include the builds and tools they started.")
    }

    private func summary(_ snapshot: ProcessLoadSnapshot) -> some View {
        HStack(spacing: 5) {
            if let cpu = snapshot.systemCPU { Text("CPU \(Int((cpu * 100).rounded()))%") }
            if let used = snapshot.memoryUsed {
                Text("·").foregroundStyle(.tertiary)
                Text("Memory \(gigabytes(used)) of \(gigabytes(snapshot.memoryTotal)) GB")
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
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: group.symbol).foregroundStyle(group.isAgent ? .indigo : .secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title).lineLimit(1)
                if !group.busiest.isEmpty {
                    Text(group.busiest.joined(separator: ", ")).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(group.cpuText).foregroundStyle(group.cpu >= Double(cores) * 50 ? .orange : .primary)
                .frame(minWidth: 40, alignment: .trailing)
            Text(group.memoryText).foregroundStyle(.secondary).frame(minWidth: 56, alignment: .trailing)
        }
        .font(.system(size: 11)).monospacedDigit()
        .help(group.isApproximate ? "Estimated session attribution: multiple sessions or agents share this project." : "")
    }

    private func gigabytes(_ bytes: UInt64) -> String {
        (Double(bytes) / Double(1 << 30)).formatted(.number.precision(.fractionLength(bytes >= 10 << 30 ? 0 : 1)))
    }
}
