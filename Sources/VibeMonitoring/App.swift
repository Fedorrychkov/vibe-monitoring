import AppKit
import SwiftUI
import VibeMonitoringCore

@main
struct VibeMonitoringApp: App {
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system
    @StateObject private var store: MonitorStore
    @StateObject private var menuBarLabel: MenuBarLabelModel

    init() {
        NSApplication.shared.setActivationPolicy(Bundle.main.bundleIdentifier == "dev.vibemonitoring.preview" ? .regular : .accessory)
        if CommandLine.arguments.contains("--check-teamclaude") {
            Task {
                guard let client = TeamClaudeClient.detect(),
                      let reading = await client.readPool(.full), let report = reading.report,
                      let sessions = try? client.sessionIDs() else {
                    fputs("TeamClaude status or T3 mapping unavailable.\n", stderr)
                    exit(1)
                }
                print("TeamClaude: \(report.unflagged)/\(report.accounts.count) unflagged, \(report.requests) requests in 7d, \(sessions.count) T3 sessions.")
                if let activity = reading.activity {
                    print("Pool activity: \(activity.recent().count) recent events, \(activity.rotation.map(String.init) ?? "unknown") in rotation.")
                }
                exit(0)
            }
            dispatchMain()
        }
        // A real run from the terminal: --check-task FOLDER AGENT TEXT. The folder only gets a new branch.
        if let index = CommandLine.arguments.firstIndex(of: "--check-task"), CommandLine.arguments.indices.contains(index + 3) {
            TaskBoard.check(folder: CommandLine.arguments[index + 1], agent: CommandLine.arguments[index + 2], goal: CommandLine.arguments[index + 3])
            RunLoop.main.run()
        }
        if CommandLine.arguments.contains("--vpn-diagnostics") {
            let checkNetwork = CommandLine.arguments.contains("--network-check")
            DispatchQueue.global().asyncAfter(deadline: .now() + (checkNetwork ? 20 : 10)) {
                fputs("Read-only diagnostics timed out.\n", stderr); exit(1)
            }
            Task {
                do {
                    let data = try await VPNReadOnlyDiagnostics.collect(checkNetwork: checkNetwork)
                    print(String(decoding: data, as: UTF8.self)); exit(0)
                } catch {
                    fputs("Read-only diagnostics unavailable (code \((error as NSError).code)).\n", stderr); exit(1)
                }
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--check-vpn-storage") {
            Task {
                do {
                    try await VPNCredentialClient.probeStorage()
                    print("VPN credential storage check passed. No tunnel was started or VPN preferences changed.")
                    exit(0)
                } catch {
                    fputs("\(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
            dispatchMain()
        }
        if let index = CommandLine.arguments.firstIndex(of: "--render-demo"),
           CommandLine.arguments.indices.contains(index + 1) {
            do {
                try DemoPreview.write(to: CommandLine.arguments[index + 1])
                exit(0)
            } catch {
                fputs("Demo preview could not be rendered.\n", stderr)
                exit(1)
            }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--render-worktrees-demo"),
           CommandLine.arguments.indices.contains(index + 1) {
            do {
                try DemoPreview.writeWorktrees(to: CommandLine.arguments[index + 1])
                exit(0)
            } catch {
                fputs("Worktree demo preview could not be rendered.\n", stderr)
                exit(1)
            }
        }
        for (flag, render) in [("--render-center-demo", DemoPreview.writeCenter), ("--render-tasks-demo", DemoPreview.writeTasks),
                               ("--render-pipeline-demo", DemoPreview.writePipeline),
                               ("--render-welcome-demo", DemoPreview.writeWelcome),
                               ("--render-upgrade-demo", DemoPreview.writeUpgrade),
                               ("--render-panel-projects-demo", DemoPreview.writePanelProjects),
                               ("--render-diagnostics-demo", DemoPreview.writeDiagnostics),
                               ("--render-projects-demo", DemoPreview.writeProjects), ("--render-costs-demo", DemoPreview.writeCosts),
                               ("--render-project-demo", DemoPreview.writeProjectPage), ("--render-empty-demo", DemoPreview.writeEmpty),
                               ("--render-busy-demo", DemoPreview.writeBusy),
                               ("--render-usage-tab-demo", { try DemoPreview.writeTab(.usage, to: $0) }),
                               ("--render-mac-tab-demo", { try DemoPreview.writeTab(.mac, to: $0) }),
                               ("--render-network-tab-demo", { try DemoPreview.writeTab(.network, to: $0) }),
                               ("--render-session-demo", DemoPreview.writeSelectedSession),
                               ("--render-routing-demo", DemoPreview.writeRouting), ("--render-history-demo", DemoPreview.writeHistory), ("--render-dashboard-demo", DemoPreview.writeDashboard),
                               ("--render-usage-demo", DemoPreview.writeUsage), ("--render-layout-demo", DemoPreview.writeLayout), ("--render-team-demo", DemoPreview.writeTeam),
                               ("--render-settings-demo", DemoPreview.writeSettings), ("--render-control-demo", DemoPreview.writeControl)] {
            if let index = CommandLine.arguments.firstIndex(of: flag), CommandLine.arguments.indices.contains(index + 1) {
                do { try render(CommandLine.arguments[index + 1]); exit(0) }
                catch { fputs("Demo preview could not be rendered.\n", stderr); exit(1) }
            }
        }
        let preview = Bundle.main.bundleIdentifier == "dev.vibemonitoring.preview"
        let monitor = MonitorStore(demo: preview || CommandLine.arguments.contains("--demo"), startPolling: !preview)
        if preview { monitor.vpn.failover = .none; monitor.refreshClaudeLimits() }
        _store = StateObject(wrappedValue: monitor)
        _menuBarLabel = StateObject(wrappedValue: MenuBarLabelModel(store: monitor, vpn: monitor.vpn))
    }

    var body: some Scene {
        MenuBarExtra {
            WhileWindowOpen { DashboardView(store: store, popover: true) }.frame(width: 440, height: 650)
                .environment(\.locale, language.locale)
        } label: {
            MenuBarLabel(model: menuBarLabel).environment(\.locale, language.locale)
        }
        .menuBarExtraStyle(.window)

        Window(store.isDemo ? "VibeMonitoring · Demo" : "VibeMonitoring", id: "dashboard") {
            WhileWindowOpen { DashboardView(store: store) }
                .background { if !store.isDemo { DashboardPresence() } }.frame(minWidth: 420, minHeight: 360)
                .environment(\.locale, language.locale)
        }.defaultSize(width: 980, height: 680)

        Window(language.string("Development Center"), id: "development") {
            WhileWindowOpen { DevelopmentCenter(store: store) }.frame(minWidth: 790, minHeight: 500)
                .environment(\.locale, language.locale)
        }.defaultSize(width: 1020, height: 740)

        Window(language.string("Agent diagnostics"), id: "agent-diagnostics") {
            WhileWindowOpen { AgentDiagnosticsView(store: store) }
                .frame(minWidth: 500, minHeight: 420)
                .environment(\.locale, language.locale)
        }.defaultSize(width: 560, height: 720)

        Window(language.string("Agent worktrees"), id: "worktrees") {
            WorktreesView(store: store.worktrees, monitor: store)
                .environment(\.locale, language.locale)
        }.defaultSize(width: 700, height: 760)

        Window(language.string("VPN routing"), id: "vpn-routing") {
            VPNRoutingView(store: store.vpn)
                .environment(\.locale, language.locale)
        }.defaultSize(width: 620, height: 760)

        Window(language.string("VPN connection history"), id: "vpn-history") {
            VPNHistoryView(activeTurns: store.activeCount, store: store.vpn)
                .environment(\.locale, language.locale)
        }.defaultSize(width: 680, height: 720)

        Window(language.string("VibeMonitoring Settings"), id: "preferences") {
            PreferencesView(store: store, control: store.control, worktrees: store.worktrees, load: store.load)
                .environment(\.locale, language.locale)
        }.windowResizability(.contentSize)
    }
}
