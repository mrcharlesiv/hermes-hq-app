import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@MainActor
struct EndedChatTests {
    nonisolated private final class Gateway: Sendable {
        private let state = Mutex<(chats: [String: [String]], failing: Set<String>)>(([:], []))

        func say(_ path: String, _ chats: [String]) { state.withLock { $0.chats[path] = chats; $0.failing.remove(path) } }
        func fail(_ path: String) { state.withLock { _ = $0.failing.insert(path) } }
        func reply(_ path: String) throws -> Data {
            let (chats, failing) = state.withLock { ($0.chats[path] ?? [], $0.failing.contains(path)) }
            if failing { throw HTTPError(status: 500, body: nil) }
            return encodeJSON(["sessions": .array(chats.map { ["id": .string($0), "profile": "default"] })])
        }
    }

    private func watch(_ gateway: Gateway) -> WorkingLedgerWatch {
        let client = FakeGatewayClient()
        client.onRest { path, _ in try gateway.reply(path) }
        return WorkingLedgerWatch(client: client)
    }

    @Test(arguments: [WorkingLedgerWatch.ledgerPath, WorkingLedgerWatch.servePath])
    func aFailedReadAfterTheReplyDoesNotBringWorkingBack(_ path: String) async {
        let gateway = Gateway()
        let watch = watch(gateway)
        var clock = Date(timeIntervalSince1970: 1_000)
        watch.now = { clock }
        gateway.say(path, ["ended", "busy"])
        await watch.readOnce()
        #expect(watch.storedIds == ["ended", "busy"])
        clock += 1
        watch.turnEnded("ended")
        clock += 1
        gateway.fail(path)
        await watch.readOnce()
        #expect(watch.storedIds == ["busy"])
        clock += 1
        gateway.say(path, ["ended", "busy"])
        await watch.readOnce()
        #expect(watch.storedIds == ["ended", "busy"], "a new reply began")
    }

    @Test func aReadFromBeforeTheEndIsNotRememberedEither() async {
        let gateway = Gateway()
        let watch = watch(gateway)
        var clock = Date(timeIntervalSince1970: 1_000)
        watch.now = { clock }
        watch.turnEnded("ended")
        clock -= 0.5
        gateway.say(WorkingLedgerWatch.ledgerPath, ["ended"])
        await watch.readOnce()
        #expect(watch.storedIds.isEmpty)
        clock += 2
        gateway.fail(WorkingLedgerWatch.ledgerPath)
        await watch.readOnce()
        #expect(watch.storedIds.isEmpty)
    }
}
