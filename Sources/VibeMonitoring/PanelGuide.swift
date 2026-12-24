import SwiftUI

struct PanelGuide: View {
    @ObservedObject var layout: DashboardLayoutStore
    let demo: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Welcome to VibeMonitoring", systemImage: "waveform.path.ecg")
                    .font(.headline).foregroundStyle(.indigo)
                Spacer()
                Button { layout.finishWelcome() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).accessibilityLabel("Dismiss guide").help("Keep current layout")
            }
            Text("Activity comes from local journals. Choose which agents to monitor in Settings → Agents.")
            Label("Choose Projects in the dashboard to group sessions.", systemImage: "arrow.up.left.and.arrow.down.right")
            Label("Check connections and processes for a quiet session.", systemImage: "stethoscope")
            Divider()
            DashboardShortcutPicker(demo: demo).pickerStyle(.menu).controlSize(.small)
            Text("Compact view shows agents, usage and load. You can restore other blocks with the sliders above.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Use compact view") { layout.finishWelcome(compact: true) }.buttonStyle(.borderedProminent)
                Button("Keep layout") { layout.finishWelcome() }
                Spacer()
                Button("Agents…") { SettingsTab.agents.open(openWindow) }.buttonStyle(.link).disabled(demo)
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .padding(14).cardBackground()
    }
}
