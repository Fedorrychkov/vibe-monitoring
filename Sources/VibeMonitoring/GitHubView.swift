import SwiftUI
import VibeMonitoringCore

@MainActor
final class GitHubStore: ObservableObject {
    var canPoll: () -> Bool = { true }
    // Opt in for this local repository and this origin, for the current app run.
    @Published var watching: [String: GitHubRepository] = [:]
    @Published private(set) var readings: [GitHubCommit: GitHubReading] = [:]
    @Published private(set) var loading: Set<GitHubCommit> = []

    func refresh(_ commit: GitHubCommit, project: String, force: Bool = false) async {
        guard canPoll(), watching[project] == commit.repository, !Task.isCancelled,
              !loading.contains(commit), force || readings[commit]?.due(at: Date()) != false else { return }
        loading.insert(commit)
        defer { loading.remove(commit) }
        let result: Result<GitHubReport, GitHubIssue>
        do { result = .success(try await GitHubClient.fetch(commit)) }
        catch { result = .failure(error as? GitHubIssue ?? .unavailable) }
        guard !Task.isCancelled, watching[project] == commit.repository else { return }
        if readings.count >= 128, readings[commit] == nil,
           let oldest = readings.min(by: { ($0.value.attempted ?? .distantPast) < ($1.value.attempted ?? .distantPast) }) {
            readings.removeValue(forKey: oldest.key)
        }
        readings[commit, default: GitHubReading()].record(result)
    }
}

struct GitHubRow: View {
    @ObservedObject var store: GitHubStore
    let project: String
    let commit: GitHubCommit
    let demo: Bool
    @State private var now = Date()

    var body: some View {
        let reading = store.readings[commit]
        let report = demo ? GitHubReport.demo(pending: commit.sha.hasPrefix("9")) : reading?.report
        let stale = !demo && (reading?.issue != nil || report?.isStale(at: max(now, Date())) == true)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(String(commit.sha.prefix(7))).font(.system(size: 10, design: .monospaced))
                    .help(commit.sha)
                if let report {
                    let status = checks(report)
                    if let url = commit.checksURL, !demo {
                        Link(status.label, destination: url).foregroundStyle(stale ? .secondary : status.color)
                            .help("Open checks for this commit on GitHub")
                    } else { Text(status.label).foregroundStyle(status.color) }
                    if report.count > 0 {
                        Text(report.count == 1 ? "1 check" : "\(report.count) checks")
                    }
                    Spacer(minLength: 0)
                    if stale { Text("Stale").foregroundStyle(Color.attention) }
                    Text(report.checked, style: .time).help(report.checked.formatted())
                } else { Text("GitHub"); Spacer() }
                if store.loading.contains(commit) { ProgressView().controlSize(.mini) }
                else if !demo {
                    Button { Task { await update(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless).disabled(!store.canPoll()).help("Refresh PRs and CI").accessibilityLabel("Refresh GitHub")
                }
            }
            if !demo && !store.canPoll() { Text("Updates paused until network access is confirmed.") }
            else if let issue = reading?.issue { Text(message(issue)).foregroundStyle(Color.attention).fixedSize(horizontal: false, vertical: true) }
            if let report {
                ForEach(report.pulls) { pull in
                    HStack(spacing: 5) {
                        if let url = commit.pullURL(pull.id), !demo {
                            Link("PR #\(pull.id)", destination: url)
                        } else { Text("PR #\(pull.id)") }
                        Text(pull.state)
                        if let review = pull.review { Text("· \(review)") }
                    }
                }
                if report.truncated { Text("Only the first 20 associated PRs were checked.") }
                else if report.pulls.isEmpty { Text("No matching PR for this commit") }
            }
        }
        .font(.system(size: 10)).foregroundStyle(.secondary)
        .padding(.horizontal, 7).padding(.vertical, 5)
        .task(id: commit) {
            guard !demo else { return }
            while !Task.isCancelled {
                await update(force: false)
                do { try await Task.sleep(for: .seconds(30)) } catch { break }
            }
        }
    }

    private func update(force: Bool) async {
        await store.refresh(commit, project: project, force: force)
        now = Date()
    }

    private func checks(_ report: GitHubReport) -> (label: String, color: Color) {
        switch report.checks {
        case .success: return ("CI passed", .good)
        case .failure, .error: return ("CI failed", .red)
        case .pending: return ("CI pending", .indigo)
        case .expected: return ("CI expected", .secondary)
        case .none: return ("No checks reported", .secondary)
        case .unknown: return ("CI unknown", .secondary)
        }
    }

    private func message(_ issue: GitHubIssue) -> String {
        switch issue {
        case .missingCLI: return "Install GitHub CLI and sign in with gh auth login."
        case .missingCommit: return "Commit not found on GitHub. It may still be local."
        case .timeout: return "GitHub timed out. Local Git is still available."
        case .unavailable: return "GitHub unavailable. Check your connection, repository access and gh auth status."
        case .invalidResponse: return "Could not verify GitHub data for this commit."
        }
    }
}
