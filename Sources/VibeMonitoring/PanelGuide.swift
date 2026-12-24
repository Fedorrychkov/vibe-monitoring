import SwiftUI
import VibeMonitoringCore

struct PanelGuide: View {
    @ObservedObject var layout: DashboardLayoutStore
    let demo: Bool
    let kind: PanelIntroduction
    let showProjects: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(kind == .welcome ? "Welcome to VibeMonitoring" : "What’s new in 0.4",
                      systemImage: kind == .welcome ? "waveform.path.ecg" : "sparkles")
                    .font(.headline).foregroundStyle(.indigo)
                Spacer()
                Button { layout.finishWelcome() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).accessibilityLabel("Dismiss guide").help("Dismiss and keep current layout")
            }
            if kind == .whatsNew {
                Text("Choose Projects in Agents to see branches and GitHub checks. Compare project costs in Usage & costs.")
                HStack(spacing: 14) {
                    projectsButton
                    Button("Show guide") { layout.showGuide() }.buttonStyle(.link)
                }
            } else {
                Text("Activity comes from local journals. Choose which agents to monitor in Settings → Agents.")
                Label("Group sessions by project here or in the dashboard.", systemImage: "folder")
                Label("Check connections and processes for a quiet session.", systemImage: "stethoscope")
                HStack(spacing: 14) {
                    projectsButton
                    Button("Agents…") { SettingsTab.agents.open(openWindow) }.buttonStyle(.link).disabled(demo)
                }
                Divider()
                DashboardShortcutPicker(demo: demo).pickerStyle(.menu).controlSize(.small)
                Text("Compact view shows agents, usage and load. You can restore other blocks with the sliders above.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Use compact view") { layout.finishWelcome(compact: true) }
                    Button("Keep layout") { layout.finishWelcome() }
                }
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .padding(14).cardBackground()
    }

    private var projectsButton: some View {
        Button(layout.layout.isVisible(.agents) ? "Show projects" : "Show Agents & projects", action: showProjects)
            .buttonStyle(.borderedProminent).controlSize(.small)
    }
}
