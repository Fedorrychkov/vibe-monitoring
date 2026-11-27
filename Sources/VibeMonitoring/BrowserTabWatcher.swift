import AppKit
import Foundation
import VibeMonitoringCore

/// Polls the address of the frontmost browser's active tab while routing suggestions are on.
/// macOS asks once per browser before the first read. Addresses stay in memory and are reduced to host names.
@MainActor
final class BrowserTabWatcher: ObservableObject {
    static let browsers: [String: String] = [
        "com.apple.Safari": "Safari", "com.google.Chrome": "Chrome", "company.thebrowser.Browser": "Arc",
        "com.brave.Browser": "Brave", "com.microsoft.edgemac": "Edge", "com.vivaldi.Vivaldi": "Vivaldi",
        "com.operasoftware.Opera": "Opera", "ru.yandex.desktop.yandex-browser": "Yandex Browser",
    ]

    @Published private(set) var visits: [VPNTabVisit] = []
    @Published private(set) var currentHost: String?
    @Published private(set) var currentBrowser: String?
    /// Browsers that refused Automation access; shown so the user knows where to allow it.
    @Published private(set) var denied: Set<String> = []
    private var timer: Timer?
    private let queue = DispatchQueue(label: "dev.vibemonitoring.browser-tab")
    private var reading = false
    private var generation = 0

    var running: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        generation += 1
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        poll()
    }

    func stop() {
        timer?.invalidate(); timer = nil
        generation += 1
        reading = false
        visits = []; currentHost = nil; currentBrowser = nil
    }

    func forget(before date: Date) { visits.removeAll { $0.time < date } }

    /// One immediate read for the "current tab" button.
    func readNow() async -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? lastBrowser,
              Self.browsers[app] != nil else { return currentHost }
        return await read(app)
    }

    private var lastBrowser: String?

    private func poll() {
        guard !reading, let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              Self.browsers[app] != nil else { return }
        lastBrowser = app
        reading = true
        let currentGeneration = generation
        Task {
            let host = await read(app)
            guard generation == currentGeneration, running else { return }
            reading = false
            guard let host else { return }
            currentBrowser = Self.browsers[app]
            if host != currentHost {
                currentHost = host
                visits.append(VPNTabVisit(time: Date(), host: host))
                if visits.count > 500 { visits.removeFirst(visits.count - 500) }
            }
        }
    }

    private func read(_ bundle: String) async -> String? {
        let source = bundle == "com.apple.Safari"
            ? #"tell application id "com.apple.Safari" to get URL of current tab of front window"#
            : "tell application id \"\(bundle)\" to get URL of active tab of front window"
        let result: (String?, Int?) = await withCheckedContinuation { next in
            queue.async {
                var error: NSDictionary?
                let value = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue
                next.resume(returning: (value, error?[NSAppleScript.errorNumber] as? Int))
            }
        }
        if result.1 == -1743 { denied.insert(Self.browsers[bundle] ?? bundle) } else if result.0 != nil { denied.remove(Self.browsers[bundle] ?? bundle) }
        guard let text = result.0, let url = URL(string: text), ["http", "https"].contains(url.scheme ?? ""),
              let host = url.host, let domain = try? VPNRoutingDomain.normalize(host) else { return nil }
        return domain
    }
}
