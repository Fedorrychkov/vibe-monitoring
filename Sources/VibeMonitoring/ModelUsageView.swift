import SwiftUI
import VibeMonitoringCore

struct ModelUsageView: View {
    let summary: UsageSummary
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer(minLength: 3)
                Text("\(summary.tokens.formatted(.number.notation(.compactName))) tokens")
                    .help(summary.tokens.formatted())
                if let usd = summary.estimatedUSD { price(usd) }
            }
            ForEach(summary.models.keys.sorted { a, b in
                let left = summary.models[a]?.tokens ?? 0, right = summary.models[b]?.tokens ?? 0
                return left == right ? a < b : left > right
            }, id: \.self) { name in
                if let model = summary.models[name] {
                    HStack(spacing: 7) {
                        Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(name)
                        Spacer(minLength: 3)
                        Text(model.tokens.formatted()).foregroundStyle(.secondary)
                        if let usd = model.estimatedUSD { price(usd) }
                    }
                }
            }
            if summary.partial { note("Some long sessions include only recent messages.") }
            if summary.estimatedUSD != nil {
                note("Estimated USD from the last Claude report in \(summary.costReports)/\(summary.sessions) sessions. Actual charges may differ.")
            }
        }.font(.system(size: 10)).monospacedDigit()
    }

    private func price(_ amount: Double) -> some View {
        Text(amount > 0 && amount < 0.01 ? "< $0.01" : amount.formatted(.currency(code: "USD")))
            .foregroundStyle(.indigo).fixedSize()
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct UsageByModel: View {
    @ObservedObject var store: MonitorStore
    @State var expanded = false

    var body: some View {
        let sources = Dictionary(grouping: store.snapshot.sessions.filter {
            $0.agent == .codex || $0.agent == .claude || $0.agent == .cursor
        }, by: \.usageSource)
        if !sources.isEmpty {
            DisclosureGroup("Usage by model", isExpanded: $expanded) {
                if expanded {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recent local sessions · up to 40 journals per agent. Unattributed tokens have no model in the records read.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        ForEach(sources.keys.sorted(), id: \.self) { source in
                            let items = sources[source] ?? []
                            let summary = UsageSummary(items)
                            Divider()
                            if summary.sessions > 0 {
                                ModelUsageView(summary: summary, title: "\(source) · \(summary.sessions)/\(items.count) sessions")
                                if source == AgentKind.codex.title && !store.isDemo {
                                    let ids = items.filter { $0.isPartialHistory && !$0.readFullBreakdown && $0.modelBreakdown["Unattributed"] != nil }.map(\.id)
                                    if store.loadingModels != nil {
                                        HStack {
                                            Text(store.readProgress).foregroundStyle(.secondary)
                                            Button("Cancel") { store.cancelModelRead() }.buttonStyle(.borderless)
                                        }
                                    } else if !ids.isEmpty {
                                        Button("Read earlier Codex records · \(ids.count) journals") {
                                            store.loadEarlierModels(ids)
                                        }.buttonStyle(.borderless).help("Read earlier token records once. Large local journals may take a few minutes.")
                                    }
                                    if !store.modelReadErrors.isEmpty {
                                        Text("Some journals changed or could not be read. Try again.").foregroundStyle(.orange)
                                    }
                                }
                            } else {
                                Text("\(source) · No local token counts").foregroundStyle(.secondary)
                            }
                        }
                    }.padding(.top, 5)
                }
            }.font(.system(size: 11))
        }
    }
}

extension DemoPreview {
    static func writeUsage(to path: String) throws {
        var codex = CodexSession(id: "example")
        let parser = JournalParser()
        parser.apply(Data(#"{"type":"token_usage_record","payload":{"model":"gpt-example","usage":{"total_tokens":234000},"thread_token_usage":{"total_tokens":234000}}}"#.utf8), to: &codex)
        var claude = CodexSession(id: "example", agent: .claude)
        claude.claudeRoute = .team
        let format = ClaudeJournalFormat()
        var state = format.initialState()
        format.apply(Data(#"{"type":"cost-state","sessionId":"example","totalCostUSD":3.95,"hasUnknownModelCost":false,"modelUsage":{"opus-example":{"inputTokens":235000,"costUSD":3.5},"sonnet-example":{"outputTokens":41000,"costUSD":0.45}}}"#.utf8), to: &claude, state: &state)
        let store = MonitorStore(demo: true, startPolling: false)
        store.snapshot.sessions = [codex, claude, CodexSession(id: "demo", agent: .cursor)]
        let view = UsageByModel(store: store, expanded: true)
        try render(view.padding(14).cardBackground().padding(20), size: NSSize(width: 440, height: 330), to: path)
    }
}
