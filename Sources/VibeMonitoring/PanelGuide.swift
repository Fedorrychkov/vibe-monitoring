import SwiftUI
import VibeMonitoringCore

struct PanelGuide: View {
    @ObservedObject var layout: DashboardLayoutStore
    let demo: Bool
    let kind: PanelIntroduction
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(kind == .welcome ? "Welcome to VibeMonitoring" : "What’s new in 0.5",
                      systemImage: kind == .welcome ? "waveform.path.ecg" : "sparkles")
                    .font(.headline).foregroundStyle(.indigo)
                Spacer()
                Button { layout.finishWelcome() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).accessibilityLabel("Dismiss guide").help("Dismiss and keep current layout")
            }
            if kind == .whatsNew {
                Text("Projects are the main view. Each row shows the task and what it needs; Usage, Mac and Network moved to the tabs below.")
                Label("Finished turns stay marked as new until you look at them.", systemImage: "circle.fill")
                Label("Hide task names in the Filter menu.", systemImage: "eye.slash")
                Button("Show guide") { layout.showGuide() }.buttonStyle(.link)
            } else {
                Text("Activity comes from local journals. Choose which agents to monitor in Settings → Agents.")
                Label("Projects show who needs you and why. Open a row for details.", systemImage: "folder")
                Label("↑ ↓ choose a task, Return opens it, ⌘1–⌘4 switch tabs.", systemImage: "keyboard")
                Button("Agents…") { SettingsTab.agents.open(openWindow) }.buttonStyle(.link).disabled(demo)
                Divider()
                DashboardShortcutPicker(demo: demo).pickerStyle(.menu).controlSize(.small)
                Button("Done") { layout.finishWelcome() }
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .padding(14).cardBackground()
    }
}
