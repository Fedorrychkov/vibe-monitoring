import SwiftUI
import VibeMonitoringCore

extension ProductPipeline.Kind {
    var symbol: String {
        switch self {
        case .plan: return "map"
        case .manual: return "checklist"
        case .review: return "text.magnifyingglass"
        case .checks: return "point.3.connected.trianglepath.dotted"
        }
    }
    var color: Color {
        switch self {
        case .plan: return .indigo
        case .manual: return .good
        case .review: return .purple
        case .checks: return .blue
        }
    }
    var owner: String {
        switch self {
        case .plan, .review: return "You + agent"
        case .manual: return "You"
        case .checks: return "GitHub"
        }
    }
    var help: String {
        switch self {
        case .plan: return "Open a draft in Chat or write your own plan. Record the approach you chose."
        case .manual: return "Do this in your editor or app, then record what you observed."
        case .review: return "Review staged changes or the last commit in Harness, or paste an excerpt in Chat."
        case .checks: return "Use a clean checkout with passing checks for its exact commit. This reads CI status without starting a workflow."
        }
    }
    var sample: String {
        switch self {
        case .plan: return "Define how a user finds a project when its folder has moved."
        case .manual: return "Open two projects. Filter by New, clear the filter and check that both projects remain visible."
        case .review: return "Check the proposed change for stale state and missing regression tests."
        case .checks: return "Verify all required checks on the release commit."
        }
    }
    var exampleResult: String {
        switch self {
        case .manual: return "Reproduced on the old build. Retested twice after the fix."
        case .plan: return "Keep project navigation independent of the session filter."
        case .review: return "Added a test for a filter with zero results."
        case .checks: return "Checked the release commit and verified the test suite."
        }
    }
}

struct CenterButton: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold)).lineLimit(1)
            .foregroundStyle(primary ? Color.white : Color.primary)
            .padding(.horizontal, 12).frame(height: 32)
            .background(primary ? Color.indigo : Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

struct FlowIcon: View {
    let kind: ProductPipeline.Kind
    var body: some View {
        Image(systemName: kind.symbol).font(.system(size: 15, weight: .medium))
            .foregroundStyle(kind.color).frame(width: 34, height: 34)
            .background(kind.color.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct PipelineGallery: View {
    typealias Starter = ProductPipeline.Starter
    @State private var choice = Starter.bug
    @State private var goal = ""
    let preview: (ProductPipeline.Template) -> Void

    var body: some View {
        let template = choice.template(goal: goal)
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("What are you working on?").font(.system(size: 19, weight: .bold))
                Spacer()
                Button("Start blank") { preview(.init("", [.init(kind: .manual, instruction: "")])) }
                    .buttonStyle(.borderless)
            }
            Text("Pick a starting point. You control each step and approve the result. Nothing runs automatically.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                ForEach(Starter.allCases) { item in
                    let selected = choice == item
                    let tint: Color = item == .bug ? .indigo : item == .feature ? .good : .blue
                    Button { choice = item } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: item == .bug ? "ladybug.fill" : item == .feature ? "square.stack.3d.up.fill" : "shippingbox.fill")
                                    .font(.system(size: 19)).foregroundStyle(tint)
                                Spacer()
                                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(tint) }
                            }
                            Text(LocalizedStringKey(item.rawValue)).font(.system(size: 13, weight: .semibold))
                            Text(LocalizedStringKey(item == .release ? "3 steps · GitHub CI" : item == .feature ? "4 steps · AI review" : "3 steps · Regression"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(13)
                        .background(selected ? tint.opacity(0.11) : Color.secondary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? tint : Color.secondary.opacity(0.2)))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            HStack {
                Text("Goal").fontWeight(.medium)
                TextField(choice.example, text: $goal).textFieldStyle(.plain)
                if goal.isEmpty { Text("Example").font(.caption).foregroundStyle(.secondary) }
                else { Button { goal = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).accessibilityLabel("Clear goal") }
            }.padding(11).background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("Step preview").font(.headline)
                Spacer()
                Button { preview(template) } label: { Label("Customize steps", systemImage: "slider.horizontal.3") }
                    .buttonStyle(CenterButton(primary: true))
            }
            ForEach(Array(template.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 12) {
                    FlowIcon(kind: step.kind)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(index + 1). " + step.kind.rawValue).fontWeight(.semibold)
                            Spacer()
                            Text(step.kind.owner).font(.caption).foregroundStyle(step.kind.color)
                        }
                        Text(step.instruction).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }.padding(20).cardBackground()
    }
}

/// A private working copy so Cancel, closing the sheet and validation errors
/// cannot edit a live queue or invalidate previously accepted results.
struct PipelineEditor: View {
    typealias Step = ProductPipeline.Step
    typealias Template = ProductPipeline.Template
    struct Draft: Identifiable {
        let id = UUID()
        let template: Template
        let index: Int
    }
    let paths: [String]
    let starting: Bool
    let save: (Template) -> Bool
    @State private var title: String
    @State private var steps: [Step]
    @State private var index: Int
    private let writtenResults: Set<UUID>
    @State private var discard = false
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    init(draft: Draft, paths: [String], starting: Bool, writtenResults: Set<UUID> = [], save: @escaping (Template) -> Bool) {
        self.writtenResults = writtenResults
        self.paths = paths
        self.starting = starting
        self.save = save
        _steps = State(initialValue: draft.template.steps)
        _title = State(initialValue: draft.template.name)
        _index = State(initialValue: draft.index)
    }

    private func replace(kind: ProductPipeline.Kind? = nil, text: String? = nil, checkout: String? = nil) {
        let old = steps[index]
        steps[index] = Step(kind: kind ?? old.kind, instruction: text ?? old.instruction, checkout: checkout ?? old.checkout)
    }

    private func valid(_ step: Step) -> Bool {
        ProductPipeline.valid(step) && (step.kind != .checks || paths.contains(step.checkout ?? ""))
    }

    private var problem: String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Name this pipeline." }
        if title.count > 100 { return "Use up to 100 characters for the name." }
        if let n = steps.firstIndex(where: { !valid($0) }) {
            if steps[n].instruction.utf8.count > 8000 { return "Shorten step \(n+1) to 8 KB." }
            if steps[n].instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write instructions for step \(n+1)." }
            return "Choose a checkout for step \(n+1) or use a manual check."
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(LocalizedStringKey(starting ? "New pipeline" : "Edit remaining steps")).font(.title2.bold())
            TextField("Pipeline name", text: $title).textFieldStyle(.roundedBorder).font(.title3)
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading) {
                    ScrollViewReader { reader in
                        ScrollView {
                            VStack(spacing: 5) {
                                ForEach(Array(steps.enumerated()), id: \.offset) { n, step in
                                    Button { index = n } label: {
                                        HStack {
                                            Text("\(n+1)").monospacedDigit().foregroundStyle(.secondary)
                                            Text(LocalizedStringKey(step.kind.rawValue)).fontWeight(.medium)
                                            Spacer()
                                            if !valid(step) { Image(systemName: "exclamationmark.circle").foregroundStyle(Color.attention) }
                                        }.padding(10).background(Color.indigo.opacity(index == n ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 8))
                                            .contentShape(Rectangle())
                                    }.buttonStyle(.plain).id(n)
                                }
                            }
                        }.onChange(of: index) { reader.scrollTo($0) }
                    }
                    Button {
                        steps.insert(Step(kind: .manual, instruction: ""), at: index + 1)
                        index += 1
                    } label: { Label("Insert after", systemImage: "plus") }.buttonStyle(CenterButton())
                }.frame(width: 160)
                Divider()
                inspector
            }
            Divider()
            HStack {
                Text(problem ?? (failed ? "Save failed. Check the product and try again." : "You can change pending steps at any time.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(CenterButton())
                Button(LocalizedStringKey(starting ? "Create pipeline" : "Save changes")) {
                    if writtenResults.isSubset(of: Set(steps.map(\.id))) { commit() }
                    else { discard = true }
                }.buttonStyle(CenterButton(primary: true)).disabled(problem != nil)
            }
        }.padding(22).frame(width: 660, height: 516)
        .confirmationDialog("Discard unsaved results for changed or removed steps?", isPresented: $discard, titleVisibility: .visible) {
            Button("Discard drafts and save", role: .destructive, action: commit)
        }
    }

    private func commit() {
        if save(Template(title, steps)) { dismiss() } else { failed = true }
    }

    private var inspector: some View {
        let step = steps[index]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Step \(index + 1)").font(.headline)
                Spacer()
                Button { steps.swapAt(index, index-1); index -= 1 } label: { Image(systemName: "arrow.up") }
                    .disabled(index == 0).help("Move up")
                Button { steps.swapAt(index, index+1); index += 1 } label: { Image(systemName: "arrow.down") }
                    .disabled(index == steps.count-1).help("Move down")
                Button {
                    steps.insert(.init(kind: step.kind, instruction: step.instruction, checkout: step.checkout), at: index+1)
                    index += 1
                } label: { Image(systemName: "plus.square.on.square") }.help("Duplicate")
                Button {
                    let old = index
                    index = max(0, index-1)
                    steps.remove(at: old)
                } label: { Image(systemName: "trash") }.disabled(steps.count == 1).help("Remove from draft")
            }
            Picker("Type", selection: Binding(get: { step.kind }, set: { replace(kind: $0) })) {
                ForEach(ProductPipeline.Kind.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            Text(LocalizedStringKey(step.kind.help)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if step.kind == .checks {
                if paths.isEmpty {
                    Text("Link a Git folder and enable worktree discovery, or change the type above.").font(.caption).foregroundStyle(Color.attention)
                } else {
                    Menu(step.checkout.map { paths.contains($0) ? $0 : "Choose another checkout" } ?? "Choose linked checkout") {
                        ForEach(paths, id: \.self) { path in Button(path) { replace(checkout: path) } }
                    }.lineLimit(1).truncationMode(.middle)
                }
            }
            HStack {
                Text("Instructions").fontWeight(.medium)
                Spacer()
                if step.instruction.isEmpty { Button("Use example") { replace(text: step.kind.sample) }.buttonStyle(.borderless) }
            }
            TextEditor(text: Binding(get: { step.instruction }, set: { replace(text: $0) }))
                .id(index)
                .font(.body).padding(8).background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.2)))
            Text("Example result · " + step.kind.exampleResult).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
