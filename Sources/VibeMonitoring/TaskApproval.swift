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

struct TaskPatch: View {
    let snapshot: ReviewSnapshot
    @State private var expanded = true
    @State private var focused = -1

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
        DisclosureGroup(isExpanded: $expanded) {
            if parts.count > 1 {
                Picker("File", selection: $focused) {
                    Text("All changes").tag(-1)
                    ForEach(parts.indices, id: \.self) { i in Text(parts[i].title).tag(i) }
                }
            }
            ScrollView([.horizontal, .vertical]) {
                Text(styled(lines)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize().padding(10)
            }.id(focused).frame(height: min(270, CGFloat(lines.count) * 16 + 18))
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
                Text(parts.indices.contains(focused) ? "Selected file" : parts.count == 1 ? "1 file" : "\(parts.count) files")
                    .fontWeight(.semibold)
                Text("+\(plus)").foregroundStyle(Color.good)
                Text("−\(minus)").foregroundStyle(Color.attention)
            }
        }
        .onChange(of: snapshot.fingerprint) { _ in focused = -1 }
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

    private var heading: String {
        switch approval.step {
        case .edit: return "Send task to \(approval.agent.rawValue)?"
        case .review: return "Ask \(approval.agent.rawValue) for a review?"
        case .test: return "Run project code locally?"
        case .accept: return "Stage these changes on \(run.work.branch)?"
        }
    }
    private var detail: String {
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
            Text(detail).fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            if let binary = approval.binary {
                Text(binary).font(.caption.monospaced()).textSelection(.enabled)
                ScrollView {
                    Text(verbatim: approval.text).textSelection(.enabled).font(.callout.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.cardBackground()
                if !allowed { Text("Enable chat and check network permissions first.").foregroundStyle(Color.attention) }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if approval.step == .accept { Text(run.work.source).textSelection(.enabled) }
                        Text(verbatim: approval.text).font(.body.monospaced()).textSelection(.enabled)
                        if let changes = run.changes { TaskPatch(snapshot: changes) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14).cardBackground()
                }
            }
            HStack {
                Text(approval.binary != nil ? "\(approval.text.utf8.count) bytes · 3 minute limit" :
                      approval.step == .test ? "5 minute limit" : "Base " + run.work.base.prefix(12))
                    .foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(approval.binary != nil ? "Send once" : approval.step == .test ? "Run once" : "Accept & stage", action: confirm)
                    .buttonStyle(CenterButton(primary: true)).disabled(approval.binary != nil && !allowed)
            }
        }.padding(20).frame(width: 660, height: 520)
    }
}
