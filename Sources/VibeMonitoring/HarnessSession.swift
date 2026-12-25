import Foundation
import Combine
import VibeMonitoringCore

/// One bounded review across Dev Center windows. Independent of ordinary
/// chat history, execution starts only from the preview's Send once button.
@MainActor
final class HarnessSession: ObservableObject {
    struct Preview: Identifiable {
        let id = UUID()
        let input: String
        let agent: LocalAssistant
        let binary: String
    }

    @Published private(set) var review: ReviewHarness?
    @Published private(set) var activity: String?
    @Published private(set) var issue: String?
    @Published var preview: Preview?
    @Published var agent: LocalAssistant = .codex
    @Published var decision = ""
    private var request: CommandRunner.Request?
    private var operation: UUID?
    private var pendingProduct: UUID?
    private let resolve: (LocalAssistant) -> String?

    init(resolve: @escaping (LocalAssistant) -> String? = { $0.executable() }) {
        self.resolve = resolve
    }

    var owner: UUID? { review?.productID ?? pendingProduct }

    func clear() {
        guard operation == nil else { return }
        review = nil
        issue = nil
        preview = nil
        decision = ""
    }

    func stop() {
        guard operation != nil else { return }
        request?.cancel()
        issue = request == nil ? "Stopped." : "Stopped. The provider may already have the request."
        operation = nil
        request = nil
        activity = nil
        pendingProduct = nil
    }

    private func start(_ label: String, product: UUID,
                       work: @escaping @MainActor (UUID) async throws -> Void) {
        guard operation == nil else { return }
        let id = UUID()
        operation = id
        pendingProduct = product
        issue = nil
        activity = label
        Task {
            do { try await work(id) }
            catch { if operation == id { issue = error.localizedDescription } }
            guard operation == id else { return }
            activity = nil
            pendingProduct = nil
            request = nil
            operation = nil
        }
    }

    func load(product: ProductBook, folder: String, scope: ReviewSnapshot.Scope, goal: String, library: ProductLibrary) {
        guard review == nil, product.folders.contains(folder), goal.utf8.count <= 8000,
              !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        start("Reading Git changes…", product: product.id) { [self] id in
            let snapshot = try await ReviewSnapshot.read(folder: folder, scope: scope)
            guard operation == id else { return }
            let run = ReviewHarness(product: product, goal: goal, snapshot: snapshot)
            guard let current = library.products.first(where: { $0.id == product.id }),
                  run.matches(current, latest: snapshot) else { throw ReviewSnapshot.Failure.changed }
            review = run
        }
    }

    func prepare() {
        guard operation == nil, let input = review?.request else { return }
        guard let executable = resolve(agent) else {
            issue = "Could not find \(agent.rawValue). Select another agent or check Dev Doctor."
            return
        }
        issue = nil
        preview = Preview(input: input, agent: agent, binary: executable)
    }

    private func checked(_ run: ReviewHarness, id: UUID, library: ProductLibrary) async throws -> ProductBook {
        let latest = try await ReviewSnapshot.read(folder: run.snapshot.folder, scope: run.snapshot.scope)
        guard operation == id, let product = library.products.first(where: { $0.id == run.productID }),
              run.matches(product, latest: latest) else { throw ReviewSnapshot.Failure.changed }
        return product
    }

    func send(_ approved: Preview, store: MonitorStore) {
        guard !store.isDemo, store.control.localChat, store.vpn.mayPollServices, var run = review, preview?.id == approved.id,
              approved.input == run.request, approved.input.utf8.count <= 64_000 else { return }
        preview = nil
        let library = store.workspace.library
        start("Rechecking the diff…", product: run.productID) { [self] id in
            _ = try await checked(run, id: id, library: library)
            guard operation == id else { return }
            guard store.control.localChat, store.vpn.mayPollServices, agent == approved.agent,
                  resolve(agent) == approved.binary, library.selected == run.productID else {
                issue = "Agent, product or network state changed. Review the request again."
                return
            }
            activity = "Waiting for \(approved.agent.rawValue)…"
            let job = CommandRunner.Request(approved.input)
            request = job
            let env = agent == .codex ? ["CODEX_HOME": NSString(string: store.codexHome).expandingTildeInPath] : [:]
            let result = await CommandRunner.run(approved.binary, approved.agent.arguments,
                                                 environment: env, timeout: 180, request: job)
            guard operation == id else { return }
            request = nil
            guard result.status == 0, result.output.count < 1_000_000,
                  let answer = String(data: result.output, encoding: .utf8),
                  run.record(answer, from: approved.agent, input: approved.input) else {
                issue = result.status == nil ? "Agent unavailable or timed out after 3 minutes." :
                    "No complete answer. Check your CLI login in Terminal. Nothing was retried."
                return
            }
            activity = "Checking the reviewed version…"
            _ = try await checked(run, id: id, library: library)
            guard operation == id else { return }
            review = run
        }
    }

    func save(library: ProductLibrary) {
        guard let run = review else { return }
        let text = decision
        start("Verifying before saving…", product: run.productID) { [self] id in
            _ = try await checked(run, id: id, library: library)
            guard operation == id, let product = library.products.first(where: { $0.id == run.productID }),
                  let updated = run.saved(text, in: product, latest: run.snapshot) else { throw ReviewSnapshot.Failure.changed }
            guard library.update(product.id, change: { $0 = updated }) else {
                issue = "Could not save your decision. Your draft is still here."
                return
            }
            if let step = run.stepID { library.drafts[step] = nil }
            review = nil
            decision = ""
            if library.selected == product.id {
                library.page = run.stepID == nil ? "Notes" : "Pipeline"
                library.folderNotice = run.stepID == nil ? "Review saved to Notes." : "Review accepted. See Results & history."
            }
        }
    }
}
