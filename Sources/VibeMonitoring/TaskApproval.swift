import SwiftUI
import VibeMonitoringCore

struct TaskText: View {
    let text: String
    var code = true

    var body: some View {
        ScrollView {
            Text(verbatim: text).font(code ? .callout.monospaced() : .body)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }.frame(maxHeight: 210).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct TaskPatch: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.snapshot.fingerprint == rhs.snapshot.fingerprint && lhs.snapshot.warnings == rhs.snapshot.warnings
    }

    let snapshot: ReviewSnapshot
    @State private var expanded = true
    @State private var focused = -1
    @State private var page = 0

    private struct FilePatch {
        let title: String
        var lines: [Substring] = []
    }
    private var files: [FilePatch] {
        var result: [FilePatch] = []
        for line in snapshot.patch.split(separator: "\n") {
            if line.hasPrefix("diff --git ") {
                let name = String(line.dropFirst(11)).components(separatedBy: " b/").last ?? ""
                result.append(FilePatch(title: name))
            }
            if !result.isEmpty { result[result.count - 1].lines.append(line) }
        }
        return result
    }
    private func styled(_ lines: [Substring]) -> AttributedString {
        var result = AttributedString()
        for line in lines {
            // The complete object hashes are available in the raw patch.
            if line.hasPrefix("index ") { continue }
            var part = AttributedString(String(line) + "\n")
            if line.hasPrefix("+") { part.foregroundColor = Color.good }
            if line.hasPrefix("-") { part.foregroundColor = Color.attention }
            if line.hasPrefix("@@") || line.hasPrefix("diff --git") { part.foregroundColor = Color.indigo }
            result.append(part)
        }
        return result
    }
    var body: some View {
        let parts = files
        let lines = parts.indices.contains(focused) ? parts[focused].lines : parts.flatMap(\.lines)
        let plus = lines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++ ") }.count
        let minus = lines.filter { $0.hasPrefix("-") && !$0.hasPrefix("--- ") }.count
        let perPage = 160
        let last = max(0, (lines.count - 1) / perPage)
        let visible = Array(lines.dropFirst(min(page, last) * perPage).prefix(perPage))
        DisclosureGroup(isExpanded: $expanded) {
            if parts.count > 1 {
                Picker("File", selection: $focused) {
                    Text("All changes").tag(-1)
                    ForEach(parts.indices, id: \.self) { i in Text(parts[i].title).tag(i) }
                }
            }
            if last > 0 {
                HStack {
                    Button("Previous") { page -= 1 }.disabled(page == 0)
                    Spacer()
                    Text("Page \(page + 1) of \(last + 1)").monospacedDigit()
                    Spacer()
                    Button("Next") { page += 1 }.disabled(page >= last)
                }.font(.callout)
            }
            ScrollView([.horizontal, .vertical]) {
                Text(styled(visible)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize().padding(10)
            }.id(focused).id(page).frame(height: min(270, CGFloat(visible.count) * 16 + 18))
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text(String(snapshot.fingerprint.prefix(12))).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Button("Copy full patch") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(snapshot.patch, forType: .string)
                }.buttonStyle(.borderless).font(.callout)
            }
        } label: {
            HStack {
                (parts.indices.contains(focused) ? Text("Selected file") : parts.count == 1 ? Text("1 file") : Text("\(parts.count) files"))
                    .fontWeight(.semibold)
                Text("+\(plus)").foregroundStyle(Color.good)
                Text("−\(minus)").foregroundStyle(Color.attention)
            }
        }
        .onChange(of: snapshot.fingerprint) { _ in focused = -1; page = 0 }
        .onChange(of: focused) { _ in page = 0 }
        if !snapshot.warnings.isEmpty {
            DisclosureGroup("Git whitespace warnings") { TaskText(text: snapshot.warnings) }.foregroundStyle(Color.attention)
        }
    }
}

struct TaskApproval: View {
    let approval: TaskSession.Approval
    let run: TaskHarness
    let allowed: Bool
    let cancel: () -> Void
    let confirm: () -> Void
    var enableChat: (() -> Void)? = nil

    private var heading: LocalizedStringKey {
        if let plan = approval.automation { return "Run with \(plan.agent.rawValue)?" }
        switch approval.step {
        case .edit: return "Send task to \(approval.agent.rawValue)?"
        case .review: return "Ask \(approval.agent.rawValue) for a review?"
        case .test: return "Run project code locally?"
        case .accept: return "Stage these changes on \(run.work.branch)?"
        }
    }
    private var detail: String {
        if approval.automation != nil {
            return "Use trusted repositories only. Your CLI may send code, test logs and review feedback to the provider and use your plan. Tests run project code with restricted writes and network access. Local reads are possible. Only you can stage the result."
        }
        if approval.step == .review && run.review?.usesFile == true {
            return "The reviewer can read the entire patch as changes.diff and send it to the provider. Check the full diff for private data first."
        }
        switch approval.step {
        case .edit, .review:
            return "Check for secrets. Your CLI may send this entire request to its provider and use plan quota. The agent runs in an empty folder."
        case .test:
            let scope = approval.text == TaskHarness.swiftTest
                ? "The Harness sandbox stays on. It permits writes to the test copy and SwiftPM temporary replacement folders. The nested SwiftPM sandbox is off."
                : "Writes are restricted to a disposable copy."
            return "Run only trusted code. Tests can read local files. Network access is restricted. " + scope + " Running again clears previous results and reviews."
        case .accept:
            return "This updates the files and Git index below, saves your decision in Notes and removes the private copy. No commit or push."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(heading).font(.title2.bold())
            Text(LocalizedStringKey(detail)).fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            if let binary = approval.binary {
                Text(binary).font(.caption.monospaced()).textSelection(.enabled)
                if let plan = approval.automation {
                    VStack(alignment: .leading, spacing: 9) {
                        Label("Private worktree · \(run.work.branch) · \(run.work.base.prefix(10))", systemImage: "arrow.triangle.branch")
                        Label(plan.command, systemImage: "terminal").font(.callout.monospaced()).textSelection(.enabled)
                        if plan.command == TaskHarness.swiftTest {
                            Text("SwiftPM uses the outer Harness sandbox and temporary replacement folders.").font(.caption)
                        }
                        Label("Up to \(plan.repairs) repairs · fresh review after passing tests", systemImage: "arrow.triangle.2.circlepath")
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                ScrollView {
                    if approval.step == .review, run.review?.usesFile == true, let changes = run.changes {
                        TaskPatch(snapshot: changes).equatable().padding(10)
                    }
                    Text(verbatim: approval.text).textSelection(.enabled).font(.callout.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.cardBackground()
                if !allowed {
                    if let enableChat { Button("Enable chat until quit", action: enableChat) }
                    else { Text("Check network permissions before sending.").foregroundStyle(Color.attention) }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if approval.step == .accept { Text(run.work.source).textSelection(.enabled) }
                        Text(verbatim: approval.text).font(.body.monospaced()).textSelection(.enabled)
                        if let changes = run.changes { TaskPatch(snapshot: changes).equatable() }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14).cardBackground()
                }
            }
            HStack {
                Group {
                    if approval.automation != nil { Text("15 min per workspace call · 5 min per test") }
                    else if approval.step == .review && run.review?.usesFile == true { Text("Read-only · 15 minute limit") }
                    else if approval.binary != nil { Text("\(approval.text.utf8.count) bytes · 3 minute limit") }
                    else if approval.step == .test { Text("5 minute limit") }
                    else { Text("Base \(run.work.base.prefix(12))") }
                }
                    .foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button(LocalizedStringKey(approval.automation == nil ? "Cancel" : "Back to settings"), action: cancel).keyboardShortcut(.cancelAction)
                Button(LocalizedStringKey(approval.automation != nil ? "Start run" : approval.binary != nil ? "Send once" : approval.step == .test ? "Run once" : "Accept & stage"), action: confirm)
                    .buttonStyle(CenterButton(primary: true)).disabled(approval.binary != nil && !allowed)
            }
        }.padding(20).frame(width: 660, height: approval.automation == nil ? 520 : 576)
    }
}
