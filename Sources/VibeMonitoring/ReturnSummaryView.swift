import SwiftUI
import VibeMonitoringCore

/// A new request for the same session also brings it back into view.
struct SessionFocus: Identifiable {
    let identity: String
    let id = UUID()
    let selectedAt = Date()
}

struct ReturnSummaryView: View {
    let summary: ReturnSummary
    let select: (String) -> Void
    let dismiss: () -> Void
    @Binding var showAll: Bool
    private let limit = ReturnSummary.previewCount

    private var duration: String {
        Duration.seconds(summary.interval.duration.rounded(.down)).formatted(
            .units(allowed: [.hours, .minutes], width: .abbreviated, fractionalPart: .hide(rounded: .down)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.indigo)
                Text("While you were away").font(.system(size: 12, weight: .semibold))
                Text(duration).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(action: dismiss) { Image(systemName: "xmark").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless).accessibilityLabel("Dismiss summary").help("Dismiss summary")
            }
            Divider()
            ForEach(summary.visibleItems(expanded: showAll)) { item in
                let session = item.row.session
                Button { select(item.id) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.row.phase.symbol).foregroundStyle(item.row.phase.color).frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.projectName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Text(session.claudeRoute == .team ? "TeamClaude · T3 Code" : session.agent.title)
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(item.row.phase.title).font(.caption).foregroundStyle(item.row.phase.color)
                            Text(item.changed, style: .time).font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
                        }.fixedSize()
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("Show this session")
            }
            if summary.items.count > limit {
                Button(showAll ? "Show fewer" : "Show \(summary.items.count - limit) more") { showAll.toggle() }
                    .font(.caption).buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12).cardBackground()
    }
}

extension MonitorStore {
    func prepareReturnDemo() {
        guard isDemo else { return }
        let now = Date()
        vpn.failover = .none
        layout.layout.setVisible(.vpn, false)
        returnInterval = DateInterval(start: now.addingTimeInterval(-23 * 60), end: now)
    }
}

extension DemoPreview {
    static func writeSelectedSession(to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        store.prepareReturnDemo()
        store.focusedSession = SessionFocus(identity: "codex:demo-finished")
        try render(DashboardView(store: store, popover: true), size: NSSize(width: 440, height: 650), to: path)
    }

    static func writeReturn(to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        store.prepareReturnDemo()
        try render(DashboardView(store: store, popover: true), size: NSSize(width: 440, height: 650), to: path)
    }
}
