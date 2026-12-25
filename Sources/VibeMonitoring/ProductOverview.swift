import SwiftUI
import VibeMonitoringCore

struct ProductMark: View {
    let name: String
    let size: CGFloat
    private var color: Color {
        let palette: [Color] = [.indigo, .teal, .blue, .purple, .orange]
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
            HStack(spacing: 8) {
                Label("Pipeline", systemImage: "list.number").font(.headline)
                if total > 0 { Text("\(done) of \(total) accepted").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button(total == 0 ? "Create pipeline" : "View pipeline", action: openQueue)
                    .controlSize(.small).buttonStyle(.borderedProminent).tint(.indigo)
            }
            if total > 0 {
                if total <= 16 {
                    HStack(spacing: 5) {
                        ForEach(0..<total, id: \.self) { i in
                            Capsule().fill(i < done ? Color.good : i == done ? color : .secondary.opacity(0.16)).frame(height: 5)
                        }
                    }.accessibilityHidden(true)
                } else {
                    ProgressView(value: Double(done), total: Double(total)).tint(.teal)
                }
            }
            if let step = pipeline.steps.first {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: pipeline.pauseReason == nil ? "arrow.right" : "pause.fill")
                        .foregroundStyle(color).font(.system(size: 13, weight: .bold)).frame(width: 30, height: 30)
                        .background(color.opacity(0.11), in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text((pipeline.pauseReason == nil ? "Next" : "Paused") + " · " + step.kind.rawValue)
                            .foregroundStyle(color).font(.callout.weight(.semibold))
                        Text(step.instruction).lineLimit(3).help(step.instruction)
                        if let reason = pipeline.pauseReason { Text(reason).foregroundStyle(.secondary).lineLimit(2) }
                    }
                    Spacer()
                }
            } else {
                Text(total == 0 ? "Add a step to define what needs to happen next." : "All steps accepted.")
                    .foregroundStyle(.secondary)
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
        try render(DevelopmentCenter(store: store), size: NSSize(width: 1020, height: 740), to: path)
    }

    static func writePipeline(to path: String) throws {
        let store = MonitorStore(demo: true, startPolling: false)
        try render(DevelopmentCenter(store: store), size: NSSize(width: 790, height: 660), to: path)
    }
}
