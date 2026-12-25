import Carbon.HIToolbox
import SwiftUI

/// The system delivers only the selected chord. No keyboard monitor or input recording.
@MainActor
final class DashboardShortcut: ObservableObject {
    enum Choice: String, CaseIterable {
        case off, v, m, d

        var title: String { self == .off ? "Off" : "⌃⌥" + rawValue.uppercased() }
        var code: Int? {
            switch self {
            case .off: return nil
            case .v: return kVK_ANSI_V
            case .m: return kVK_ANSI_M
            case .d: return kVK_ANSI_D
            }
        }
    }

    static let shared = DashboardShortcut()
    private static let key = "dashboardShortcut"
    nonisolated private static let signature: OSType = 0x564D4442 // VMDB
    @Published private(set) var choice = Choice.off
    @Published private(set) var issue: String?
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        if let saved = UserDefaults.standard.string(forKey: Self.key), let value = Choice(rawValue: saved) {
            select(value)
        }
    }

    func select(_ value: Choice) {
        issue = nil
        var next: EventHotKeyRef?
        if let code = value.code {
            guard choice != value else { return }
            let target = GetApplicationEventTarget()
            if handler == nil {
                var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
                let result = InstallEventHandler(target, { _, event, _ in
                    var id = EventHotKeyID()
                    guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                            nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                          id.signature == DashboardShortcut.signature else { return OSStatus(eventNotHandledErr) }
                    let key = Int(id.id)
                    Task { @MainActor in
                        guard DashboardShortcut.shared.choice.code == key else { return }
                        NSApp.activate(ignoringOtherApps: true)
                        NotificationRouter.openDashboard()
                    }
                    return noErr
                }, 1, &spec, nil, &handler)
                guard result == noErr else { issue = "Could not enable dashboard shortcuts."; return }
            }
            // Reserve the new combination before releasing the working one.
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(code))
            guard RegisterEventHotKey(UInt32(code), UInt32(controlKey | optionKey), id, target, 0, &next) == noErr else {
                issue = "\(value.title) is unavailable. Try another shortcut."
                return
            }
        }
        if let registration { UnregisterEventHotKey(registration) }
        registration = next
        choice = value
        UserDefaults.standard.set(value.rawValue, forKey: Self.key)
    }
}

struct DashboardShortcutPicker: View {
    @ObservedObject private var shortcut = DashboardShortcut.shared
    let demo: Bool

    var body: some View {
        Picker("Dashboard shortcut", selection: Binding(get: { shortcut.choice }, set: { shortcut.select($0) })) {
            ForEach(DashboardShortcut.Choice.allCases, id: \.self) { Text(LocalizedStringKey($0.title)).tag($0) }
        }.disabled(demo)
        if let issue = shortcut.issue {
            Text(issue).font(.caption).foregroundStyle(Color.attention)
        }
    }
}
