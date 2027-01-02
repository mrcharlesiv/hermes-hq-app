import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct BeforeDispatchTests {
    @Test(arguments: [false, true]) func sameGrantOrSubmission(_ upload: Bool) async throws {
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        h.setPage("24", rows: [])
        let s = h.make()
        let center = AttachmentCenter(account: h.client.account, client: h.client)
        center.debugReset()
        AttachmentCenter.debugRegister(center)
        s.lostSends = LostSends(base: BotsTest.tempDirectory())
        try #require(await h.open())
        let id = UUID().uuidString
        if upload {
            _ = try center.staging.write(Data("xyz".utf8), id: id, name: "kite.jpg")
            center.add(DraftAttachment(id: id, kind: .image, name: "kite.jpg", localFile: "\(id)/kite.jpg", byteSize: 3,
                                       pixelWidth: 30, pixelHeight: 40, typeIdentifier: "public.jpeg", upload: .waiting),
                       scope: s.draftScope, profile: "default")
        }
        let attempted = Mutex(false), saved = Mutex(0)
        h.client.onCall { method, _ in
            if method == (upload ? "image.attach_bytes" : "prompt.submit"), !attempted.withLock({ let was = $0; $0 = true; return was }) {
                if upload { throw RPCError.timedOut(method, after: .seconds(20)) }
                throw RPCError.notSent(.offline)
            }
            if method == "image.attach_bytes" { return ["attached": true, "path": "/sample/cache/images/kite.jpg", "mime": "image/jpeg", "count": 1] }
            if method == "prompt.submit" { saved.withLock { $0 += 1 }; return ["admission_id": "kite", "status": "started"] }
            return [:]
        }
        s.send("Blue kite", attachments: center.takeForSend(s.draftScope).attachments)
        #expect(await waitUntil(timeout: .seconds(6)) { saved.withLock { $0 } == 1 })
        let attempts = h.client.calls(upload ? "image.attach_bytes" : "prompt.submit")
        #expect(attempts.count == 2)
        #expect(Set(attempts.map { $0.params[upload ? "content_base64" : "submission_id"]?.string ?? "" }).count == 1)
        #expect(saved.withLock { $0 } == 1)
    }
}
