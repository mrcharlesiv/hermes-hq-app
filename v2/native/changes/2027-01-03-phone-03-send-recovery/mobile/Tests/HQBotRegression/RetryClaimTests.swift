import Foundation
import Synchronization
import Testing
import UIKit
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct RetryClaimTests {
    private func open() async throws -> ChatHarness {
        let h = try ChatHarness(stored: "chat-" + UUID().uuidString, ready: ["session_authority": true, "heartbeat": true])
        h.setPage("24", rows: [])
        let s = h.make()
        s.lostSends = LostSends(base: BotsTest.tempDirectory())
        try #require(await h.open())
        #expect(s.retryTimes == [.milliseconds(2500), .milliseconds(7500), .seconds(20), .seconds(45)])
        s.retryTimes = [.milliseconds(180), .milliseconds(320), .milliseconds(440), .milliseconds(590)]
        return h
    }

    private func file(_ h: ChatHarness, image: Bool = true) throws -> (AttachmentCenter, DraftAttachment) {
        let c = AttachmentCenter(account: h.client.account, client: h.client)
        c.debugReset()
        AttachmentCenter.debugRegister(c)
        c.debugSetConnectionReady(false)
        let id = UUID().uuidString, name = image ? "kite.jpg" : "kite.txt"
        _ = try c.staging.write(Data("abc".utf8), id: id, name: name)
        let a = DraftAttachment(id: id, kind: image ? .image : .file, name: name, localFile: "\(id)/\(name)", byteSize: 3,
                                pixelWidth: nil, pixelHeight: nil, typeIdentifier: image ? "public.jpeg" : "public.text",
                                upload: image ? .waiting : .uploading(sent: 1, total: 3))
        c.add(a, scope: h.session.draftScope, profile: h.profile)
        return (c, try #require(c.takeForSend(h.session.draftScope).attachments.first))
    }

    @Test func uploadWaitExpiresThenTheSameFileFinishes() async throws {
        let h = try await open(), s = h.session!
        let (c, a) = try file(h, image: false)
        c.sendUploadDeadline = .milliseconds(80)
        h.client.onCall { method, _ in
            if method == "file.attach" { return ["attached": true, "ref_text": "@file:/sample/kite.txt"] }
            return ["status": "started", "admission_id": "one"]
        }
        s.send("Blue", attachments: [a])
        try #require(await waitUntil { h.lastUser?.delivery == .notSubmitted })
        #expect(h.client.calls("prompt.submit").isEmpty)
        var uploaded = a
        uploaded.upload = .uploaded(path: "/sample/kite.txt", folder: "/sample")
        c.add(uploaded, scope: s.draftScope, profile: h.profile)
        _ = c.takeForSend(s.draftScope)
        s.scheduleDeliveryChecks(wake: true)
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        #expect(h.client.calls("file.attach").count == 1)
        #expect(h.client.calls("prompt.submit").first?.params["text"]?.string?.contains("kite.txt") == true)
    }

    @Test func stalledTransferDoesNotResetTheLadder() async throws {
        let h = try await open(), s = h.session!
        let (c, a) = try file(h, image: false)
        defer { c.staging.remove(a.id) }
        c.sendUploadDeadline = .milliseconds(300)
        s.send("Blue", attachments: [a])
        try #require(await waitUntil(timeout: .milliseconds(1200)) { h.lastUser?.delivery == .notSubmitted && h.lastUser?.isPending == false })
        #expect(h.client.calls("prompt.submit").isEmpty)
        #expect(s.sendRetries.values.first?.step == 4)
        h.cache.save(s.messages, meta: [:], account: h.client.account.id, profile: h.profile, storedId: h.stored)
        #expect(h.cache.load(account: h.client.account.id, profile: h.profile, storedId: h.stored)?.isEmpty != false)
    }

    @Test func replacingAStagedGrantRevokesThePermit() async throws {
        let h = try await open(), s = h.session!
        let (c, a) = try file(h, image: false)
        defer { c.staging.remove(a.id) }
        func stage(_ name: String) {
            var uploaded = a
            uploaded.upload = .uploaded(path: "/sample/\(name)", folder: "/sample")
            c.add(uploaded, scope: s.draftScope, profile: h.profile)
            _ = c.takeForSend(s.draftScope)
        }
        stage("first.txt")
        h.client.onCall { method, _ in
            if method == "file.attach" { return ["attached": true, "ref_text": "@file:/sample/kite.txt"] }
            throw RPCError.notSent(.offline)
        }
        s.send("Blue", attachments: [a])
        try #require(await waitUntil { h.lastUser?.delivery == .notSubmitted })
        stage("second.txt")
        s.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(260))
        #expect(h.client.calls("prompt.submit").count == 1)
        #expect(h.client.calls("file.attach").count == 1)
        #expect(s.sendRetries.isEmpty)
    }

    @Test func aLaterTimeoutReusesTheEarlierPhotoGrant() async throws {
        let h = try await open(), s = h.session!, client = h.client
        let (c, a) = try file(h)
        let id = UUID().uuidString
        _ = try c.staging.write(Data("def".utf8), id: id, name: "cloud.jpg")
        c.add(DraftAttachment(id: id, kind: .image, name: "cloud.jpg", localFile: "\(id)/cloud.jpg", byteSize: 3,
                              pixelWidth: nil, pixelHeight: nil, typeIdentifier: "public.jpeg", upload: .waiting),
              scope: s.draftScope, profile: h.profile)
        client.onCall { method, p in
            if method == "image.attach_bytes" {
                if client.calls(method).count == 2 { throw RPCError.timedOut(method, after: .seconds(1)) }
                return ["attached": true, "path": .string("/sample/" + p["filename"]!.string!), "mime": "image/jpeg"]
            }
            return ["status": "started", "admission_id": "one"]
        }
        s.send("Blue", attachments: [a] + c.takeForSend(s.draftScope).attachments)
        try #require(await waitUntil { s.acceptedSends == 1 })
        let attempts = client.calls("image.attach_bytes")
        #expect(attempts.compactMap { $0.params["filename"]?.string } == ["kite.jpg", "cloud.jpg", "cloud.jpg"])
        #expect(client.calls("prompt.submit").count == 1)
        let attached = try #require(client.calls("prompt.submit").first?.params["attachments"]?.array)
        #expect(attached.compactMap { $0["path"]?.string } == ["/sample/kite.jpg", "/sample/cloud.jpg"])
    }

    @Test func fourAttemptsThenManualReusesGrantAndOriginalInput() async throws {
        let h = try await open(), s = h.session!, client = h.client
        let (c, a) = try file(h)
        let saved = Mutex<[String]>([])
        client.onCall { method, p in
            if method == "image.attach_bytes" { return ["attached": true, "path": "/sample/kite.jpg", "mime": "image/jpeg"] }
            guard method == "prompt.submit" else { return [:] }
            if client.calls(method).count <= 5 { throw RPCError.notSent(.offline) }
            saved.withLock { $0.append(p["text"]!.string!) }
            return ["status": "started", "admission_id": "one"]
        }
        s.send("Blue", attachments: [a])
        try #require(await waitUntil { h.lastUser?.delivery == .notSubmitted && h.lastUser?.isPending == false })
        let id = try #require(h.lastUser?.id)
        #expect(client.calls("prompt.submit").count == 5)
        #expect(s.lostSends?.count(accountId: client.account.id) == 0)
        #expect(c.items[a.id] != nil)
        s.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(90))
        #expect(saved.withLock { $0 }.isEmpty)
        s.retryAction(.again, id: id)
        s.retryAction(.again, id: id)
        try #require(await waitUntil { saved.withLock { $0 } == ["Blue"] })
        let calls = client.calls("prompt.submit")
        #expect(calls.count == 6 && calls.allSatisfy { $0.params["submission_id"]?.string == "hq-" + id })
        #expect(calls.allSatisfy { $0.params["attachments"]?.array?.first?["path"]?.string == "/sample/kite.jpg" })
        #expect(client.calls("image.attach_bytes").count == 1)
    }

    @Test(arguments: ["edit", "cancel", "stop", "missing", "revoked", "scope", "replace", "account", "close", "signedOut"])
    func revoked(_ reason: String) async throws {
        let h = try await open(), s = h.session!, client = h.client
        let (c, a) = try file(h)
        defer { c.staging.remove(a.id) }
        client.onCall { method, _ in
            if method == "image.attach_bytes" { throw RPCError.timedOut(method, after: .seconds(1)) }
            return ["status": "started", "admission_id": "one"]
        }
        s.send("Original", attachments: [a])
        try #require(await waitUntil { h.lastUser?.delivery == .notSubmitted })
        let id = try #require(h.lastUser?.id)
        var lease: AttachmentStaging.Lease?
        switch reason {
        case "edit": s.retryAction(.edit, id: id)
        case "cancel": s.retryAction(.cancel, id: id)
        case "stop": s.send("Later", mode: .queue); s.stop()
        case "missing": try FileManager.default.removeItem(at: #require(c.staging.url(for: a)))
        case "revoked": lease = c.staging.lease(a.id); c.staging.remove(a.id)
        case "scope": c.returnToDraft("another", profile: "other", text: nil, attachments: [a], setTextIfEmpty: false)
        case "replace": s.runtimeSessionId = "other"
        case "account": s.deliveryOwner = { false }
        case "signedOut": client.setConnection(.signedOut(reason: "Example"))
        default: s.stopObserving()
        }
        s.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(290))
        lease?.end()
        #expect(client.calls("image.attach_bytes").count == 1)
        #expect(client.calls("prompt.submit").isEmpty)
        if reason == "stop" { #expect(s.isQueueParked) }
        if reason == "cancel" { #expect(c.items[a.id] == nil && h.drafts.isEmpty) }
        if reason == "edit" {
            #expect(h.drafts.map(\.0) == ["Original"])
            #expect(c.draft(s.draftScope).attachments.map(\.id) == [a.id])
            s.send("Revised")
            try #require(await waitUntil { client.calls("prompt.submit").count == 1 })
            #expect(client.calls("prompt.submit").first?.params["text"]?.string == "Revised")
        }
    }

    @Test(arguments: ["cancel", "stop", "account", "replace", "stale"]) func revokeDuringRetryUpload(_ mode: String) async throws {
        let h = try await open(), s = h.session!, client = h.client
        let (c, a) = try file(h)
        defer { c.staging.remove(a.id) }
        let gate = AsyncStream<Void>.makeStream()
        client.onCall { method, _ in
            if method == "image.attach_bytes" {
                if client.calls(method).count == 1 { throw RPCError.connectionLost(method) }
                for await _ in gate.stream { break }
                return ["attached": true, "path": "/sample/kite.jpg", "mime": "image/jpeg"]
            }
            return [:]
        }
        s.send("Blue", attachments: [a])
        try #require(await waitUntil { client.calls("image.attach_bytes").count == 2 })
        let id = try #require(h.lastUser?.id)
        switch mode {
        case "cancel": s.retryAction(.cancel, id: id)
        case "stop": s.stop()
        case "account": s.deliveryOwner = { false }
        case "stale": c.staging.remove(a.id)
        default: s.runtimeSessionId = "other"
        }
        gate.continuation.finish()
        try await Task.sleep(for: .milliseconds(270))
        #expect(client.calls("prompt.submit").isEmpty)
        #expect(client.calls("image.attach_bytes").count == 2)
    }

    @Test(arguments: ["same", "replaced", "signedOut", "rebound"]) func reconnectNeedsTheSameLiveBinding(_ mode: String) async throws {
        let h = try await open(), s = h.session!, client = h.client
        s.retryTimes = [.seconds(10)]
        let runtime = try #require(s.runtimeSessionId)
        client.onCall { method, _ in
            if method == "session.activate" {
                return ["session_id": .string(mode == "replaced" ? "other" : runtime), "running": false]
            }
            guard method == "prompt.submit" else { return [:] }
            if client.calls(method).count == 1 { throw RPCError.notSent(.offline) }
            return ["status": "started", "admission_id": "one"]
        }
        s.send("Blue")
        try #require(await waitUntil { h.lastUser?.delivery == .notSubmitted })
        if mode == "rebound" { s.runtimeSessionId = nil; s.runtimeSessionId = runtime }
        if mode == "signedOut" {
            client.setConnection(.signedOut(reason: "Example"))
            try #require(await waitUntil { !s.deliverySignedIn && s.connection == .signedOut(reason: "Example") })
        } else {
            client.setConnection(.reconnecting(attempt: 1))
        }
        client.setConnection(.ready)
        client.setReady(["session_authority": true, "heartbeat": true])
        try #require(await waitUntil { !client.calls("session.activate").isEmpty && !s.parking })
        try await Task.sleep(for: .milliseconds(150))
        #expect(client.calls("prompt.submit").count == (mode == "same" ? 2 : 1))
        #expect(s.sendRetries.isEmpty)
    }

    @Test(arguments: ["switch", "signedOut", "rebound"]) func expiredDuringOriginalUpload(_ mode: String) async throws {
        let h = try await open(), s = h.session!, client = h.client
        let (c, a) = try file(h)
        defer { c.staging.remove(a.id) }
        let gate = AsyncStream<Void>.makeStream()
        client.onCall { method, _ in
            if method == "image.attach_bytes" {
                for await _ in gate.stream { break }
                return ["attached": true, "path": "/sample/kite.jpg", "mime": "image/jpeg"]
            }
            return [:]
        }
        s.send("Blue", attachments: [a])
        try #require(await waitUntil { !client.calls("image.attach_bytes").isEmpty })
        if mode == "switch" { s.deliveryOwner = { false } }
        if mode == "signedOut" {
            // Publish the client's state before finishing the upload. Its stream
            // observer may not run until after the attachment call returns.
            client.report(.signedOut(reason: "Example"))
            #expect(!s.deliverySignedIn)
        }
        if mode == "rebound" {
            let runtime = s.runtimeSessionId
            s.runtimeSessionId = nil
            s.runtimeSessionId = runtime
        }
        gate.continuation.finish()
        try await Task.sleep(for: .milliseconds(260))
        #expect(client.calls("prompt.submit").isEmpty)
        #expect(s.sendRetries.isEmpty)
    }

    @Test func olderQueuedRetryBeatsReconnectAndNewSend() async throws {
        let h = try await open(), s = h.session!, client = h.client, saved = Mutex<[String]>([])
        s.keepQueue()
        defer { s.releaseStashedQueue() }
        client.onCall { method, p in
            guard method == "prompt.submit" else { return [:] }
            if client.calls(method).count == 1 { throw RPCError.notSent(.offline) }
            let word = p["text"]!.string!
            saved.withLock { $0.append(word) }
            return ["status": "started", "admission_id": .string(word)]
        }
        s.adoptStashedQueue([QueuedMessage(id: "queued-blue", text: "Blue")], parked: false)
        s.drainQueueHead()
        try #require(await waitUntil { h.lastUser?.delivery == .notSubmitted })
        s.send("Green", mode: .queue)
        #expect(s.queuedMessages.map(\.text) == ["Green"])
        s.reconcileUnconfirmedSends(reconnectEnd: true)
        s.scheduleDeliveryChecks(wake: true)
        s.drainQueueHead()
        try #require(await waitUntil { saved.withLock { $0 }.first == "Blue" })
        await h.emit([h.event("message.start", ["admission_id": "Blue"]),
                      h.event("message.delta", ["text": "Done"]),
                      h.event("message.complete", ["admission_id": "Blue", "text": "Done"]),
                      h.event("session.info", ["running": false])])
        try #require(await waitUntil { saved.withLock { $0.count } == 2 })
        try await Task.sleep(for: .milliseconds(250))
        #expect(saved.withLock { $0 } == ["Blue", "Green"])
        #expect(client.calls("prompt.submit").count == 3)
        #expect(client.calls("prompt.submit").prefix(2).allSatisfy { $0.params["submission_id"]?.string == "hq-local-user-queued-blue" })
    }

    @Test func retryButtonsAreSeparateAndSurviveReuse() throws {
        let cell = ChatLineCell(style: .default, reuseIdentifier: nil)
        for width: CGFloat in [390, 320] {
            for waiting in [true, false, true] {
                var m = ChatMessage(id: "local-user-blue", role: .user, parts: [.text("Blue")], timestamp: Date(), rowId: nil)
                m.delivery = .notSubmitted
                m.isPending = waiting
                let rows = ChatRowBuilder.build(.init(messages: [m], isRunning: false, botName: "Example", expanded: []))
                let row = try #require(rows.last)
                let layout = TextLayout.make(row, width: width, style: ChatStyleCache.shared.style(for: .large))
                cell.frame = CGRect(x: 0, y: 0, width: width, height: layout.height)
                cell.configure(row, layout: layout)
                cell.layoutIfNeeded()
                let buttons = cell.contentView.subviews.compactMap { $0 as? UIButton }.filter { !$0.isHidden }
                #expect(buttons.map(\.currentTitle) == (waiting ? ["Cancel", "Edit"] : ["Send Again"]))
                for button in buttons {
                    #expect(button.frame.height >= 44 && button.frame.width >= 44)
                    #expect(button.frame.minX >= 0 && button.frame.maxX <= width)
                    #expect(button.accessibilityIdentifier?.hasPrefix("chat.retry.") == true)
                }
                if buttons.count == 2 { #expect(buttons[0].frame.maxX <= buttons[1].frame.minX) }
            }
        }
    }

    @Test(arguments: [GatewayFailure.authRejected, .sessionEnded, .connectionChanged, .notOwner, .gatewayOutdated])
    func localRefusalIsNotATransportRetry(_ reason: GatewayFailure) async throws {
        let h = try await open(), s = h.session!
        s.keepQueue()
        defer { s.releaseStashedQueue() }
        h.client.onCall { _, _ in throw RPCError.notSent(reason) }
        s.send("Blue")
        try #require(await waitUntil { !h.client.calls("prompt.submit").isEmpty })
        s.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(260))
        #expect(s.sendRetries.isEmpty && s.queuedMessages.isEmpty)
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test func afterDispatchStaleActionsAndWakesCannotReclaimTheSend() async throws {
        let h = try await open(), s = h.session!, client = h.client
        let gate = AsyncStream<Void>.makeStream()
        let saved = Mutex<[String]>([])
        client.onCall { method, p in
            guard method == "prompt.submit" else { return [:] }
            if client.calls(method).count == 1 { throw RPCError.notSent(.paused) }
            saved.withLock { $0.append(p["text"]!.string!) }
            for await _ in gate.stream { break }
            throw RPCError.connectionLost(method)
        }
        s.send("Blue")
        try #require(await waitUntil { saved.withLock { $0.count } == 1 })
        let id = try #require(h.lastUser?.id)
        #expect(s.sendRetries.isEmpty)
        for action in [SendRetryAction.edit, .cancel, .again] { s.retryAction(action, id: id) }
        s.scheduleDeliveryChecks(wake: true)
        gate.continuation.finish()
        try #require(await waitUntil { s.deliveryHeld && h.lastUser?.delivery == .awaitingProof })
        try await Task.sleep(for: .milliseconds(650))
        #expect(h.drafts.isEmpty && s.sendRetries.isEmpty)
        #expect(saved.withLock { $0 } == ["Blue"])
        #expect(client.calls("prompt.submit").count == 2)
    }

    @Test func refusalDoesNotEnterRetry() async throws {
        let h = try await open(), s = h.session!, client = h.client
        let (c, a) = try file(h)
        defer { c.staging.remove(a.id) }
        client.onCall { _, _ in throw RPCError(code: 4064, message: "Connection lost", data: nil) }
        s.send("Blue", attachments: [a])
        try #require(await waitUntil { !h.drafts.isEmpty })
        s.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(client.calls("image.attach_bytes").count == 1 && client.calls("prompt.submit").isEmpty)
    }
}
