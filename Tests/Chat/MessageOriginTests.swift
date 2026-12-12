import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct MessageOriginTests {
    private let phone = MessageOrigin(kind: .iPhone, name: "Demo phone")

    @Test func formattingAndCompletePrompt() {
        let prompt = "@file:/demo/note.txt\n\nRead this"
        #expect(MessageOrigin.apiText(prompt, origin: phone, authority: true)
                == prompt + "\n\n[Sent from HQ on iPhone “Demo phone”]")
        #expect(MessageOrigin.apiText(prompt, origin: MessageOrigin(kind: .iPad), authority: true)
                == prompt + "\n\n[Sent from HQ on iPad]")
    }

    @Test func sanitizesAndBoundsUntrustedNames() {
        let origin = MessageOrigin(kind: .mac, name: " \n[Demo] {desk} <x> \"‘’“”'\t\u{202e}\u{2028}\u{0} ")
        #expect(origin.name == "Demo desk x")
        #expect(MessageOrigin(kind: .mac, name: String(repeating: "🪁", count: 70)).name?.count == 40)
        #expect(MessageOrigin(kind: .mac, name: "[]\n\" ").name == nil)
    }

    @Test(arguments: [MessageOrigin.Kind.iPhone, .iPad, .mac, .watch]) func genericNamesAreNotUnique(kind: MessageOrigin.Kind) {
        #expect(MessageOrigin(kind: kind, name: kind.rawValue).name == nil)
        #expect(MessageOrigin(kind: kind, name: "generic model", model: "generic model").name == nil)
        #expect(MessageOrigin(kind: kind, name: "  MAC ").name == nil)
    }

    @Test func legacyAndSyntheticOmitAndExistingAPITextSurvives() {
        #expect(MessageOrigin.apiText("Read", origin: phone, authority: false, apiText: "seed") == nil)
        #expect(MessageOrigin.apiText("Read", origin: nil, authority: true) == nil)
        #expect(MessageOrigin.apiText("Read", origin: nil, authority: true, apiText: "seed") == "seed")
        let seed = ThreadSeed.apiText("@file:/demo/note.txt\nRead", rows: [.init(role: .user, text: "Demo history")])
        #expect(MessageOrigin.apiText("Read", origin: phone, authority: true, apiText: seed)
                == seed + "\n\n[Sent from HQ on iPhone “Demo phone”]")
    }

    private func chat(authority: Bool = true) -> (FakeGatewayClient, LiveChatSession) {
        let client = FakeGatewayClient(ready: ["session_authority": .bool(authority)])
        client.onCall { method, _ in
            if method == "session.resume" { return ["session_id": "demo-origin", "stored_session_id": "demo-origin", "messages": [], "info": [:]] }
            if method == "prompt.submit" { return ["status": "streaming", "user_row_id": 12] }
            return [:]
        }
        let chat = LiveChatSession(client: client, account: client.account, profile: "default", storedSessionId: "demo-origin",
                                   title: "Demo", head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        chat.start()
        return (client, chat)
    }

    @Test(arguments: [true, false]) func cleanTextAndCanonicalGate(authority: Bool) async throws {
        let (client, chat) = chat(authority: authority)
        defer { chat.stopObserving(); chat.stopListening() }
        chat.send("Demo request", display: nil, origin: phone)
        #expect(await waitUntil { chat.acceptedSends == 1 })
        let params = try #require(client.calls("prompt.submit").first?.params)
        #expect(params["text"]?.string == "Demo request")
        #expect(params["api_text"]?.string == MessageOrigin.apiText("Demo request", origin: phone, authority: authority))
        #expect(chat.messages.filter { $0.role == .user }.map(\.plainText) == ["Demo request"])
    }

    @Test func retriesFreezeSeedAndOrigin() async throws {
        let (client, chat) = chat()
        defer { chat.stopObserving(); chat.stopListening() }
        let attempts = Mutex(0)
        client.onCall { method, _ in
            if method == "session.resume" { return ["session_id": "demo-origin", "messages": [], "info": [:]] }
            if method == "prompt.submit" {
                if attempts.withLock({ $0 += 1; return $0 }) == 1 { throw RPCError(code: 4009, message: "busy", data: nil) }
                return ["status": "streaming", "user_row_id": 12]
            }
            return [:]
        }
        chat.pendingThreadSeed = [.init(role: .user, text: "Demo seed")]
        chat.send("Read", display: nil, origin: phone)
        #expect(await waitUntil { client.calls("prompt.submit").count == 1 })
        chat.pendingThreadSeed = [] // a concurrent state change must not alter an exact retry
        #expect(await waitUntil { chat.acceptedSends == 1 })
        let calls = client.calls("prompt.submit")
        #expect(calls.count == 2)
        #expect(calls.first?.params["api_text"] == calls.last?.params["api_text"])
        #expect(calls.first?.params["submission_id"] == calls.last?.params["submission_id"])
        #expect(calls.first?.params["api_text"]?.string?.contains("Demo seed") == true)
        #expect(calls.first?.params["api_text"]?.string?.hasSuffix("[Sent from HQ on iPhone “Demo phone”]") == true)
    }

    @Test func queueRoundTripAndDrainRetainAuthoringDevice() async throws {
        let (client, chat) = chat()
        defer { chat.stopObserving(); chat.stopListening() }
        #expect(await waitUntil { chat.openSettled })
        chat.turn.busy = true
        chat.queuesNextSend = true
        chat.send("Queued demo", display: nil, origin: phone)
        let item = try #require(chat.queuedMessages.first)
        #expect(item.origin == phone)
        let data = try JSONEncoder().encode(item)
        let decoded = try JSONDecoder().decode(QueuedMessage.self, from: data)
        #expect(decoded.origin == phone)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "origin")
        let old = try JSONDecoder().decode(QueuedMessage.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.origin == nil)
        chat.queuedMessages = [decoded]
        chat.turn.busy = false
        chat.drainQueueHead()
        #expect(await waitUntil { chat.acceptedSends == 1 })
        let params = try #require(client.calls("prompt.submit").first?.params)
        #expect(params["queued"]?.bool == true)
        #expect(params["api_text"]?.string == MessageOrigin.apiText("Queued demo", origin: phone, authority: true))
    }

    @Test func busyThreadHandoffRetainsOrigin() async throws {
        let (_, chat) = chat()
        defer { chat.stopObserving(); chat.stopListening() }
        #expect(await waitUntil { chat.openSettled })
        var received: BusyThreadPayload?
        chat.shouldRouteToBusyThread = { true }
        chat.onBusyThreadSend = { received = $0; return true }
        chat.send("Thread demo", display: nil, origin: phone)
        #expect(received?.origin == phone)
        #expect(received?.text == "Thread demo")
    }

    @Test(arguments: [true, false]) func shareUsesCompletePromptOnlyOnAuthority(authority: Bool) async throws {
        let gateway = ShareStubGateway()
        gateway.sessionAuthority = authority
        let prompt = "Read\n\nhttps://example.com/demo"
        gateway.onRPC { method, params in
            if method == "prompt.submit" {
                #expect(params["text"] as? String == prompt)
                #expect(params["api_text"] as? String == MessageOrigin.apiText(prompt, origin: MessageOrigin(kind: .iPad, name: "Demo tablet"), authority: authority))
            }
            return nil
        }
        let request = ShareRequest(bot: ShareSamples.bot(), message: "Read", shared: ["https://example.com/demo"],
                                   origin: MessageOrigin(kind: .iPad, name: "Demo tablet"))
        _ = try await gateway.sender(gateway.keychain()).send(request, roster: gateway.roster())
        #expect(gateway.count("prompt.submit") == 1)
    }
}
