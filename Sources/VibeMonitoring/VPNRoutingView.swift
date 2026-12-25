import AppKit
import SwiftUI
import VibeMonitoringCore

/// Split routing without JSON: paste a link, pick a route, accept suggestions.
struct VPNRoutingView: View {
    @ObservedObject var store: VPNStore
    @ObservedObject var tabs: BrowserTabWatcher
    @State private var input = ""
    @State private var route: VPNRoute = .direct
    @State private var addError: String?
    @State private var test = ""
    @State private var expanded: Set<UUID> = []

    init(store: VPNStore) {
        self.store = store
        tabs = store.tabs
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                modeSection
                addSection
                if !store.suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle("Suggestions", detail: "Domains seen near these visits that currently travel another way")
                        ForEach(store.suggestions) { RoutingSuggestionCard(store: store, suggestion: $0) }
                    }
                }
                rulesSection
                testSection
                observeSection
                Text("Direct sites and networks see your real IP address and are visible to your network provider. Without any direct rule the VPN keeps its full-tunnel configuration. Each change restarts the VPN engine for about a second.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .frame(minWidth: 560, minHeight: 600)
        .onChange(of: input) { _ in addError = nil }
    }

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("Routing", detail: nil)
                Spacer()
                if store.applyingRouting { ProgressView().controlSize(.small); Text("Applying…").font(.caption).foregroundStyle(.secondary) }
            }
            Picker("Mode", selection: Binding(get: { store.routing.defaultRoute }, set: { store.setDefaultRoute($0) })) {
                Text("Everything through VPN, except the list").tag(VPNRoute.vpn)
                Text("Only the list through VPN").tag(VPNRoute.direct)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            if let issue = store.routingIssue {
                Label(issue, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Color.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var addSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Paste a link, domain, IP address or network", text: $input)
                    .textFieldStyle(.roundedBorder).onSubmit(add)
                Picker("Route", selection: $route) {
                    ForEach(VPNRoute.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().frame(width: 130)
                Button("Add", action: add).keyboardShortcut(.defaultAction).disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack(spacing: 12) {
                Button {
                    Task {
                        do {
                            if try await store.addCurrentTab(route: route) == nil {
                                addError = "Open the site in Safari, Chrome, Arc, Brave, Edge, Vivaldi, Opera or Yandex Browser first. macOS asks once for access."
                            }
                        } catch { addError = error.localizedDescription }
                    }
                } label: { Label("Add current tab", systemImage: "safari") }
                .buttonStyle(.borderless).font(.caption)
                Text("Subdomains are included: bank.example also covers online.bank.example.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let addError { Text(addError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func add() {
        do { try store.addRule(input, route: route); input = "" } catch { addError = error.localizedDescription }
    }

    private var rulesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Sites and networks", detail: store.routing.entries.isEmpty ? nil : "\(store.routing.active.count) active")
            if store.routing.entries.isEmpty {
                Text("No exceptions. Everything follows the mode above.").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }
            ForEach(store.routing.entries) { entry in
                RoutingEntryRow(store: store, entry: entry, expanded: Binding(
                    get: { expanded.contains(entry.id) },
                    set: { if $0 { expanded.insert(entry.id) } else { expanded.remove(entry.id) } }))
            }
        }
    }

    private var testSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Check an address", detail: nil)
            HStack {
                TextField("example.com or 10.0.0.5", text: $test).textFieldStyle(.roundedBorder)
                if !test.trimmingCharacters(in: .whitespaces).isEmpty {
                    let decision = store.routing.decision(for: test)
                    Label(decision.route.title, systemImage: decision.route == .vpn ? "lock.shield" : "arrow.right")
                        .foregroundStyle(decision.route == .vpn ? Color.accentColor : .orange)
                    Text(decision.matched.map { "rule: \($0)" } ?? "default").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Shows what the VPN does with this address. Sites that hide their name (Encrypted Client Hello) follow the default route.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var observeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { store.observeTraffic }, set: { store.setObserveTraffic($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Suggest related domains")
                    Text("Reads the active browser tab's address and recent VPN connections to suggest related domains. Other apps may contribute; review before adding. Kept in memory for 30 minutes, never saved or sent. Works when at least one direct rule exists.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if store.observeTraffic {
                HStack(spacing: 6) {
                    Circle().fill(.green).frame(width: 6, height: 6)
                    Text(tabs.currentHost.map { "Watching · \(tabs.currentBrowser ?? "browser"): \($0)" } ?? "Watching · switch to a browser tab")
                    Text("· \(store.observedTraffic.count) connections").foregroundStyle(.secondary)
                }.font(.caption)
                if !tabs.denied.isEmpty {
                    Text("No access to \(tabs.denied.sorted().joined(separator: ", ")). Allow it in System Settings → Privacy & Security → Automation.")
                        .font(.caption).foregroundStyle(Color.attention).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct SectionTitle: View {
    let title: String
    let detail: String?
    init(_ title: String, detail: String?) { self.title = title; self.detail = detail }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.headline)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct RoutingEntryRow: View {
    @ObservedObject var store: VPNStore
    let entry: VPNRoutingEntry
    @Binding var expanded: Bool
    @State private var related = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Toggle("", isOn: Binding(get: { entry.enabled }, set: { value in store.updateEntry(entry.id) { $0.enabled = value } }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                Image(systemName: entry.kind == .site ? "globe" : "network").foregroundStyle(.secondary).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.value).font(.system(.body, design: .monospaced)).lineLimit(1)
                    if entry.kind == .site {
                        Button(entry.related.isEmpty ? "+ related domains" : "+\(entry.related.count) related domain\(entry.related.count == 1 ? "" : "s")") {
                            expanded.toggle()
                        }.buttonStyle(.borderless).font(.caption)
                    }
                }
                Spacer()
                Picker("Route", selection: Binding(get: { entry.route }, set: { value in store.updateEntry(entry.id) { $0.route = value } })) {
                    ForEach(VPNRoute.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().frame(width: 130)
                Button { store.removeEntry(entry.id) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove")
            }
            .opacity(entry.enabled ? 1 : 0.55)
            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(entry.related, id: \.self) { domain in
                        HStack {
                            Text(domain).font(.system(.caption, design: .monospaced))
                            Spacer()
                            Button { store.updateEntry(entry.id) { $0.related.removeAll { $0 == domain } } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        TextField("api.partner.example", text: $related).textFieldStyle(.roundedBorder).font(.caption).onSubmit(addRelated)
                        Button("Add", action: addRelated).font(.caption).disabled(related.isEmpty)
                    }
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                }.padding(.leading, 62)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private func addRelated() {
        do { try store.addRelated(related, to: entry.id); related = ""; error = nil } catch { self.error = error.localizedDescription }
    }
}

struct RoutingSuggestionCard: View {
    @ObservedObject var store: VPNStore
    let suggestion: VPNSiteSuggestion
    @State private var chosen: Set<String>

    init(store: VPNStore, suggestion: VPNSiteSuggestion) {
        self.store = store
        self.suggestion = suggestion
        _chosen = State(initialValue: Set(suggestion.candidates.filter(\.preselected).map(\.domain)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "sparkles").foregroundStyle(.purple)
                Text(suggestion.site).font(.system(.body, design: .monospaced).weight(.semibold))
                Text("is \(suggestion.siteRoute == .direct ? "direct" : "through VPN") · seen \(suggestion.visits)×")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(suggestion.candidates, id: \.domain) { candidate in
                Toggle(isOn: Binding(get: { chosen.contains(candidate.domain) },
                                     set: { if $0 { chosen.insert(candidate.domain) } else { chosen.remove(candidate.domain) } })) {
                    HStack(spacing: 6) {
                        Text(candidate.domain).font(.system(.caption, design: .monospaced))
                        Text("now \(candidate.currentRoute == .vpn ? "VPN" : "direct")").font(.caption2).foregroundStyle(.secondary)
                        if candidate.shared { Text("shared by many sites").font(.caption2).foregroundStyle(Color.attention) }
                        else if candidate.confidence < 1 { Text("\(Int(candidate.confidence * 100))% of visits").font(.caption2).foregroundStyle(.secondary) }
                    }
                }.toggleStyle(.checkbox)
            }
            HStack {
                Button("Add \(chosen.count) to \(suggestion.site)") { store.accept(suggestion, domains: Array(chosen)) }
                    .disabled(chosen.isEmpty)
                Button("Not now") { store.dismiss(suggestion, domains: suggestion.candidates.map(\.domain)) }
                    .buttonStyle(.borderless)
            }.font(.caption)
        }
        .padding(10)
        .background(Color.purple.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.purple.opacity(0.2)))
    }
}
