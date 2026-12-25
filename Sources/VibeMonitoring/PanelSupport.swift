import AppKit
import SwiftUI
import VibeMonitoringCore

/// A new request for the same session also brings it back into view.
struct SessionFocus: Identifiable {
    let identity: String
    let id = UUID()
}

/// System orange and teal are too light for small text on a white card (about 2:1). These pass 4.5:1 in both themes.
extension Color {
    static let attention = dynamic(light: (0.70, 0.28, 0.00), dark: (1.00, 0.67, 0.40))
    static let good = dynamic(light: (0.04, 0.46, 0.44), dark: (0.37, 0.82, 0.78))

    private static func dynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: value.0, green: value.1, blue: value.2, alpha: 1)
        })
    }
}

enum PanelKey { case up, down, open, back, tab(Int), dashboard }

/// Collect only rows present in this window, in display order. Folded projects,
/// shortened lanes and other projects in the sidebar contribute no shortcuts.
struct PanelRows: PreferenceKey {
    static let defaultValue: [String] = []
    static func reduce(value: inout [String], nextValue: () -> [String]) {
        value.append(contentsOf: nextValue())
    }
}

/// Arrow keys, Return, Escape, ⌘1–⌘4 and ⌘D while this window is key. Text fields keep their own keys.
struct PanelKeys: NSViewRepresentable {
    let handle: (PanelKey) -> Bool

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.handle = handle }

    final class Catcher: NSView {
        var handle: ((PanelKey) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, let key = Self.key(event),
                      self.handle?(key) == true else { return event }
                return nil
            }
        }

        static func key(_ event: NSEvent) -> PanelKey? {
            let responder = event.window?.firstResponder
            guard !(responder is NSText), !(responder is NSTextField) else { return nil }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if flags == .command {
                if event.charactersIgnoringModifiers == "d" { return .dashboard }
                return event.charactersIgnoringModifiers.flatMap(Int.init).map { .tab($0) }
            }
            guard flags.isEmpty else { return nil }
            switch event.keyCode {
            case 126: return .up
            case 125: return .down
            case 36, 76: return .open
            case 53: return .back
            default: return nil
            }
        }

        private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { stop() }
    }
}
