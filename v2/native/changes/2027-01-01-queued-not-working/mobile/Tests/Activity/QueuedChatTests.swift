import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@MainActor
struct QueuedChatTests {
    nonisolated private final class Gateway: Sendable {
        private let replies = Mutex<[String: JSONValue]>([:])

        func say(_ path: String, _ rows: [JSONValue]) { replies.withLock { $0[path] = ["sessions": .array(rows)] } }
        func reply(_ path: String) -> JSONValue { replies.withLock { $0[path] } ?? ["sessions": []] }
    }

    nonisolated private static func row(_ id: String, _ status: String, _ kind: String = "admission") -> JSONValue {
        ["profile": "default", "id": .string(id), "status": .string(status), "kind": .string(kind)]
    }

    private func watch(_ gateway: Gateway) -> WorkingLedgerWatch {
        let client = FakeGatewayClient()
        client.onRest { path, _ in encodeJSON(gateway.reply(path)) }
        return WorkingLedgerWatch(client: client)
    }

    @Test func onlyWorkThatIsWaitingIsLeftOut() {
        let answer: JSONValue = ["sessions": [
            Self.row("waiting", "queued"), Self.row("started", "started"),
            Self.row("job", "running", "cron"), Self.row("helper", "registered", "child"),
            ["id": "older", "profile": "default"],
        ]]
        #expect(WorkingLedgerWatch.ids(answer) == ["started", "job", "helper", "older"])
    }

    @Test func aQueuedChatSaysWorkingOnceItStarts() async {
        let gateway = Gateway()
        let watch = watch(gateway)
        gateway.say(WorkingLedgerWatch.ledgerPath, [Self.row("chat", "queued")])
        await watch.readOnce()
        #expect(watch.storedIds.isEmpty)
        gateway.say(WorkingLedgerWatch.ledgerPath, [Self.row("chat", "started")])
        await watch.readOnce()
        #expect(watch.storedIds == ["chat"])
        gateway.say(WorkingLedgerWatch.ledgerPath, [Self.row("chat", "queued")])
        await watch.readOnce()
        #expect(watch.storedIds.isEmpty, "the next message waits after the reply ends")
    }

    @Test func aMessageWaitingBehindARunningReplyKeepsItWorking() async {
        let gateway = Gateway()
        let watch = watch(gateway)
        gateway.say(WorkingLedgerWatch.ledgerPath, [Self.row("chat", "queued")])
        gateway.say(WorkingLedgerWatch.servePath, [["id": "chat", "profile": "default"]])
        await watch.readOnce()
        #expect(watch.storedIds == ["chat"])
    }
}
