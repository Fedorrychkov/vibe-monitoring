import SwiftUI
import VibeMonitoringCore

struct ProductMark: View {
    let name: String
    let size: CGFloat
    private var color: Color {
        let palette: [Color] = [.indigo, .teal, .blue, .indigo, .orange]
        return palette[Int(name.utf8.first ?? 0) % palette.count]
    }
    var body: some View {
        Text(String(name.prefix(1)).uppercased()).font(.system(size: size * 0.53, weight: .semibold, design: .rounded))
            .foregroundStyle(.white).frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.26))
            .accessibilityHidden(true)
    }
}

struct ProductOverview: View {
    let product: ProductBook
    let openQueue: () -> Void

    var body: some View {
        let pipeline = product.pipeline ?? ProductPipeline()
        let done = pipeline.results.count
        let total = done + pipeline.steps.count
        let color = pipeline.pauseReason == nil ? Color.indigo : .attention
        VStack(alignment: .leading, spacing: 14) {
            if total == 0 {
                HStack {
                    Label("YOUR FIRST PIPELINE", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.caption.bold()).foregroundStyle(Color.indigo)
                    Spacer()
                    Button("Choose workflow", action: openQueue).buttonStyle(CenterButton(primary: true))
                }
                Text("Turn a task into a sequence of checks").font(.title3.bold())
                Text("Try fixing a bug, building a feature or checking a release. You review each result before moving on.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    ForEach(["Reproduce", "Plan a fix", "Retest"], id: \.self) { title in
                        if title != "Reproduce" { Image(systemName: "arrow.right").foregroundStyle(.secondary) }
                        Label(LocalizedStringKey(title), systemImage: title == "Plan a fix" ? "bubble.left.and.bubble.right" : "checklist")
                            .font(.callout.weight(.medium)).foregroundStyle(Color.indigo)
                    }
                }.padding(11).frame(maxWidth: .infinity).background(Color.indigo.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            } else {
                HStack(spacing: 8) {
                    Label(pipeline.title, systemImage: "list.number").font(.headline).lineLimit(1)
                    Text("\(done) of \(total) accepted").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("View pipeline", action: openQueue)
                        .buttonStyle(CenterButton(primary: true))
                }
                if total <= 16 {
                    HStack(spacing: 5) {
                        ForEach(0..<total, id: \.self) { i in
                            Capsule().fill(i < done ? Color.good : i == done ? color : .secondary.opacity(0.16)).frame(height: 5)
                        }
                    }.accessibilityHidden(true)
                } else {
                    ProgressView(value: Double(done), total: Double(total)).tint(.teal)
                }
                if let step = pipeline.steps.first {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: pipeline.pauseReason == nil ? "arrow.right" : "pause.fill")
                            .foregroundStyle(color).font(.system(size: 13, weight: .bold)).frame(width: 30, height: 30)
                            .background(color.opacity(0.11), in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(AppLanguage.current.string(pipeline.pauseReason == nil ? "Next · " : "Paused · ") + AppLanguage.current.string(step.kind.rawValue))
                                .foregroundStyle(color).font(.callout.weight(.semibold))
                            Text(step.instruction).lineLimit(3).help(step.instruction)
                            if let reason = pipeline.pauseReason { Text(reason).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        Spacer()
                    }
                } else {
                    Text("No pending steps. Review results or repeat the pipeline.")
                        .foregroundStyle(.secondary)
                }
            }
        }.padding(16).cardBackground()
    }
}

extension ProductLibrary {
    static func samples() -> [ProductBook] {
        var orbit = ProductBook(name: "Orbit")
        orbit.folders = ["/demo/projects/orbit-api", "/demo/projects/billing-core"]
        orbit.notes = [.init(kind: .decision, text: "Round only the final invoice total.", source: "Billing team"),
                       .init(kind: .question, text: "Do archived invoices need a migration?", source: "Support")]
        orbit.tools = ["Codex · MCP · Example docs"]
        var plan = ProductPipeline()
        for goal in ["Confirm billing rules", "Prepare invoice fixtures"] {
            let item = ProductPipeline.Step(kind: .manual, instruction: goal)
            plan.add(item)
            plan.accept(item.id, evidence: "Approved in the billing review")
        }
        plan.add(.init(kind: .review, instruction: "Review invoice rounding across currencies before merging the billing update."))
        plan.add(.init(kind: .checks, instruction: "Check the main branch", checkout: orbit.folders[0]))
        plan.add(.init(kind: .manual, instruction: "Review release notes"))
        orbit.pipeline = plan
        var studio = ProductBook(name: "Studio")
        studio.folders = ["/demo/projects/studio-web"]
        var launch = ProductPipeline()
        launch.add(.init(kind: .plan, instruction: "Plan the new onboarding flow."))
        launch.pause("Waiting for updated copy")
        studio.pipeline = launch
        return [orbit, studio, ProductBook(name: "Design Kit")]
    }
}

extension DemoPreview {
    static func writeCenter(to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        store.workspace.developmentPage = .products
        try render(DevelopmentCenter(store: store), size: NSSize(width: 1020, height: 740), to: path)
    }

    static func writeTasks(to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false), board = store.control.tasks
        store.workspace.developmentPage = .tasks
        let args = CommandLine.arguments
        if args.contains("--result") { board.selected = board.tasks[0].id }
        if args.contains("--running") { board.selected = board.tasks[1].id }
        if args.contains("--saved") { board.selected = board.tasks[2].id }
        board.draft.folder = "/demo/projects/studio-web"
        try render(DevelopmentCenter(store: store), size: NSSize(width: 1020, height: args.contains("--result") ? 980 : 740), to: path)
    }

    static func writePipeline(to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        let args = CommandLine.arguments
        let library = store.workspace.library
        store.workspace.developmentPage = .products
        if args.contains("--finished"), let product = library.products.first {
            var flow = ProductPipeline()
            let template = ProductPipeline.Starter.bug.template(goal: "")
            flow.configure(template, starting: true)
            for result in ["Filtering hid all projects.", "Keep navigation separate from the session filters.", "Clearing filters preserved all projects. Regression test passed."] {
                if let step = flow.steps.first { flow.accept(step.id, evidence: result) }
            }
            flow.saveTemplate(named: "Check filters")
            library.update(product.id) { $0.pipeline = flow }
        }
        if args.contains("--starter") { library.selected = library.products.last?.id }
        library.page = args.contains("--notes") ? "Notes" : "Pipeline"
        if args.contains("--chat") { store.workspace.developmentPage = .chat }
        if args.contains("--editor") {
            let draft = PipelineEditor.Draft(template: ProductPipeline.Starter.bug.template(goal: ""), index: 0)
            try render(PipelineEditor(draft: draft, paths: [], starting: true) { _ in true }, size: NSSize(width: 660, height: 516), to: path)
            return
        }
        let size = args.contains("--wide") ? NSSize(width: 1020, height: 740) : NSSize(width: 790, height: 660)
        try render(DevelopmentCenter(store: store), size: size, to: path)
    }
}
