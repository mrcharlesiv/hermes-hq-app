import Foundation
import Observation

/// What the Workflows sheet shows, and which read may change it. A tap wins over the timer and pull to refresh.
/// A newer tap or Back wins over an earlier one.
@MainActor @Observable final class HQWorkflowReads {
    enum Choice {
        case list
        case workflow(HQWorkflows.Item, run: String?)
        /// Known by its id alone, straight after it was saved.
        case saved(String)
    }

    private(set) var index: HQWorkflows.Index?
    private(set) var detail: HQWorkflows.Detail?
    private(set) var error = ""
    /// What was tapped, until it is on screen.
    private(set) var pending: Choice?
    private(set) var reading = false
    private var failed: Choice?
    private var ticket = UUID()
    typealias ListRead = @MainActor () async throws -> HQWorkflows.Index
    typealias DetailRead = @MainActor (HQWorkflows.Item, String?) async throws -> HQWorkflows.Detail
    private let list: ListRead
    private let get: DetailRead

    init(list: @escaping ListRead, get: @escaping DetailRead) {
        self.list = list
        self.get = get
    }
    convenience init(_ mac: HQMacBots) {
        self.init(list: { try await mac.workflowList() }, get: { try await mac.workflow($0, run: $1) })
    }

    var pendingID: String? {
        switch pending {
        case .workflow(let item, _): item.id
        case .saved(let id): id
        default: nil
        }
    }
    /// The run the picker stands on: the tapped one while it loads, and the one on screen again if it fails.
    var chosenRun: String? {
        if case .workflow(let item, let run?) = pending, item.id == detail?.item.id { return run }
        return detail?.run?.id
    }
    private var shown: Choice { detail.map { .workflow($0.item, run: $0.run?.id) } ?? .list }

    func choose(_ choice: Choice) async {
        pending = choice
        await read(choice)
    }
    func back() async {
        detail = nil
        await choose(.list)
    }
    func saved(_ id: String) async {
        detail = nil
        await choose(.saved(id))
    }
    /// Pull to refresh. A choice on its way already brings newer words than the ones on screen.
    func refresh() async {
        guard pending == nil else { return }
        await read(shown)
    }
    /// The timer waits for any read, so a slow one is never restarted.
    func poll() async {
        guard !reading, error.isEmpty else { return }
        await refresh()
    }
    func tryAgain() async { await choose(failed ?? shown) }

    /// A change is being sent. Nothing read before it may land after it.
    func hold() {
        ticket = UUID()
        pending = nil
        reading = false
    }
    func report(_ words: String) {
        failed = nil
        error = words
    }

    private func read(_ choice: Choice) async {
        let id = UUID()
        ticket = id
        reading = true
        failed = nil
        do {
            switch choice {
            case .list:
                let latest = try await list()
                guard id == ticket else { return }
                index = latest
            case .workflow(let item, let run):
                let latest = try await get(item, run)
                guard id == ticket else { return }
                detail = latest
            case .saved(let name):
                let latest = try await list()
                guard id == ticket else { return }
                index = latest
                if let item = latest.items.first(where: { $0.id == name }) {
                    let opened = try await get(item, nil)
                    guard id == ticket else { return }
                    detail = opened
                }
            }
            error = ""
        } catch {
            guard id == ticket else { return }
            // Closing the sheet or ending a pull stops a read. That is not a failure to show.
            if !(error is CancellationError), !Task.isCancelled {
                failed = choice
                self.error = HQMacWords.reason(error)
            }
        }
        pending = nil
        reading = false
    }
}
