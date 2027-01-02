import Synchronization
@testable import HermesHQNative

/// What a speed test heard.
nonisolated final class WorkLog: Sendable {
    private let all = Mutex<[(work: WorkProbe.Work, onMain: Bool)]>([])

    @Sendable func note(_ work: WorkProbe.Work, _ onMain: Bool) { all.withLock { $0.append((work, onMain)) } }

    func count(_ work: WorkProbe.Work) -> Int { all.withLock { $0.count { $0.work == work } } }
    func onMain(_ work: WorkProbe.Work) -> Int { all.withLock { $0.count { $0.work == work && $0.onMain } } }
}
