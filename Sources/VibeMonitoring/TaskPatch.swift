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
