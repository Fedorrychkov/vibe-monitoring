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
                note("Latest Claude session estimate. May differ from standard API estimates and actual charges.")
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
    @State private var showDays = false

    var body: some View {
        let codex = store.enabledAgents.contains(.codex)
        let claude = store.enabledAgents.contains(.claude)
        if codex || claude {
            BlockCard(block: .usageByModel, symbol: "chart.pie.fill",
                      title: DashboardBlock.usageByModel.title, layout: store.layout) {
                if codex && claude { Text("Across providers") }
                else if codex { Text("Codex") }
                else { Text(store.monitoringTeam ? "Claude & TeamClaude" : "Claude Code") }
            } content: {
                report
            }
        }
    }

    private var report: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Period", selection: $store.period) {
                Text("Today").tag(UsagePeriod.today)
                Text("7 days").tag(UsagePeriod.week)
                Text("30 days").tag(UsagePeriod.month)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
            if let progress = store.historyProgress, store.history == nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progress)
                    Spacer()
                    Button("Cancel") { store.cancelHistory() }.buttonStyle(.borderless)
                }
                note("The first read can take a minute. You can close the panel.")
            }
            if let error = store.historyError {
                HStack {
                    Text(error).foregroundStyle(.orange)
                    Button("Retry") { store.refreshHistory(force: true) }.buttonStyle(.borderless)
                }
            }
            if let report = store.isDemo ? UsageHistory.demo() : store.history { periodView(report) }
        }
        .font(.system(size: 10)).monospacedDigit().padding(.top, 5)
        .task {
            while !Task.isCancelled {
                store.refreshHistory()
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
            }
        }
    }

    private func periodView(_ report: UsageHistory) -> some View {
        let summary = report[store.period]
        let total = summary.total
        let first = store.period.start(at: report.checked, calendar: report.calendar)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(first, format: .dateTime.day().month(.abbreviated))
                if store.period != .today {
                    Text("–")
                    Text(report.checked, format: .dateTime.day().month(.abbreviated))
                }
                Text("· through")
                Text(report.checked, style: .time)
                Spacer()
                Text("API estimate · USD")
                Button { store.refreshHistory(force: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).disabled(store.historyProgress != nil || store.isDemo).help("Refresh local usage")
            }.foregroundStyle(.secondary)
            if total.responses > 0 {
                row("All models", total, strong: true)
                let usage = total.tokens
                HStack(spacing: 5) {
                    count("New input", max(0, usage.input - usage.cachedInput - usage.cacheWriteInput), total.cost?.input)
                    count("Cache read", usage.cachedInput, total.cost?.read)
                    count("Cache write", usage.cacheWriteInput, total.cost?.write)
                    count("Output", usage.output, total.cost?.output)
                }.padding(7).background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                if store.period != .today {
                    DisclosureGroup("Daily totals", isExpanded: $showDays) {
                        if showDays {
                            VStack(spacing: 5) {
                                ForEach(summary.daily.keys.sorted(by: >), id: \.self) { date in
                                    if let day = summary.daily[date] {
                                        row(date.formatted(.dateTime.day().month(.abbreviated)), day)
                                    }
                                }
                            }.padding(.top, 5)
                        }
                    }
                }
                ForEach(summary.groups.keys.sorted(), id: \.self) { name in
                    if let group = summary.groups[name] {
                        Divider()
                        row(name, group.total, strong: true)
                        ForEach(group.models.keys.sorted {
                            (group.models[$0]?.tokens.total ?? 0) > (group.models[$1]?.tokens.total ?? 0)
                        }, id: \.self) { model in
                            if let value = group.models[model] { row(model, value) }
                        }
                    }
                }
                if total.unpriced > 0 {
                    note("Partial estimate · \(total.unpriced.formatted()) tokens without a known rate are excluded from USD.")
                }
                if total.inferred > 0 {
                    note("Model from the matching Codex turn for \(total.inferred.formatted()) tokens.")
                }
                if summary.groups["Claude · provider unknown"] != nil {
                    note("No matching provider in T3. These sessions may also have used TeamClaude.")
                }
                note("Estimated at standard API rates. Subscription and team charges may differ. Local responses only.")
            } else {
                note("No dated token records in this period.")
            }
            if report.skipped > 0 { note("Partial data · \(report.skipped) files or records skipped.") }
        }
    }

    private func count(_ title: String, _ amount: Int64, _ price: Double?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).foregroundStyle(.secondary)
            Text(amount.formatted(.number.notation(.compactName))).fontWeight(.medium)
            if let price {
                Text(price > 0 && price < 0.01 ? "< $0.01" : price.formatted(.currency(code: "USD")))
                    .foregroundStyle(.indigo).lineLimit(1).minimumScaleFactor(0.8)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).help(amount.formatted())
    }

    private func row(_ label: String, _ totals: PeriodTotals, strong: Bool = false) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: label).lineLimit(1).truncationMode(.middle).help(label)
            Spacer(minLength: 0)
            Text(strong ? "\(totals.tokens.total.formatted(.number.notation(.compactName))) tokens" : totals.tokens.total.formatted())
                .fixedSize().help("\(totals.tokens.total.formatted()) tokens · \(totals.responses) responses")
            Group {
                if let usd = totals.usd {
                    Text(usd > 0 && usd < 0.01 ? "< $0.01" : usd.formatted(.currency(code: "USD")))
                        .foregroundStyle(.indigo)
                } else { Text("—").foregroundStyle(.secondary) }
            }.fixedSize().frame(minWidth: 65, alignment: .trailing)
        }.fontWeight(strong ? .semibold : .regular)
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

extension DemoPreview {
    static func writeUsage(to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        store.period = .week
        try configureTeam(store)
        store.layout.layout.setExpanded(.limits, true)
        store.layout.layout.setExpanded(.usageByModel, true)
        let view = VStack(spacing: 10) {
            LimitsCard(store: store)
            UsageByModel(store: store)
        }
        try render(view.padding(20), size: NSSize(width: 440, height: 820), to: path)
    }
}
