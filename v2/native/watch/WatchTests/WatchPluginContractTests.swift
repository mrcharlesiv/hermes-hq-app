import Foundation
import Testing
@testable import HermesWatch

// Real plugin responses, recorded in-process by scripts/watch-contract-record.py.
// The only hand-written responses below are core history/auth setup, outside the plugin contract.
nonisolated private final class ContractBundleToken: NSObject {}
nonisolated private struct ContractSample: Decodable, Sendable {
    let method: String
    let route: String
    let status: Int
    let headers: [String: String]
    let body: String
    let encoding: String?
    let request_body: String
    let request_headers: [String: String]
    let evidence: CoreEvidence?
    struct CoreEvidence: Decodable, Sendable {
        let core_intent: String?
        let core_request_id: String?
    }
    var data: Data { encoding == "base64" ? Data(base64Encoded: body)! : Data(body.utf8) }
    var answer: (Data, Int) { (data, status) }
}
nonisolated private struct ContractArchive: Decodable, Sendable {
    let format: Int
    let plugin_commit: String
    let producer_failures: [String: ProducerFailure]
    struct ProducerFailure: Decodable, Sendable { let body_recorded: Bool }
    let samples: [String: ContractSample]
    static func load() throws -> Self {
        let url = try #require(Bundle(for: ContractBundleToken.self).url(forResource: "WatchContract", withExtension: "json"))
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
    func sample(_ name: String) throws -> ContractSample { try #require(samples[name], "Missing real-handler sample: \(name)") }
    func ask(_ name: String) throws -> WatchAsk {
        let sample = try sample(name)
        guard case .asks(let rows, _) = WatchAsksWire.listing(status: sample.status, body: sample.data) else {
            throw NSError(domain: "contract-not-asks", code: 1)
        }
        return try #require(rows.first)
    }
    func poll(_ name: String) throws -> (frames: [WatchEventFrame], cursor: String?) {
        let sample = try sample(name)
        guard case .events(let frames, let cursor, _) = WatchEventsWire.poll(status: sample.status, body: sample.data) else {
            throw NSError(domain: "contract-not-poll", code: 1)
        }
        return (frames, cursor)
    }
    func sse(_ name: String, chunk: Int = 1) throws -> (frames: [WatchEventFrame], parser: WatchSSEParser, items: [WatchSSEParser.Item]) {
        let sample = try sample(name)
        var parser = WatchSSEParser(), items: [WatchSSEParser.Item] = []
        let bytes = Array(sample.data)
        for start in stride(from: 0, to: bytes.count, by: chunk) {
            items += parser.feed(Data(bytes[start..<min(start + chunk, bytes.count)]))
        }
        return (items.compactMap { if case .message(let value) = $0 { WatchEventsWire.frame(value) } else { nil } }, parser, items)
    }
}

@Suite("Real plugin watch contract: decoding and presentation") struct WatchPluginContractWireTests {
    @Test func archiveIsBundledWithRealProducerProvenance() throws {
        let archive = try ContractArchive.load()
        #expect(archive.format == 1)
        #expect(archive.samples.count == 86)
        #expect(archive.plugin_commit == "3ae27ade5d0543004fdf000e53fa1786e58cdc37")
        #expect(archive.producer_failures.isEmpty)
        #expect(!archive.samples.values.contains { $0.route.contains("/bots") })
        let statuses = Set(archive.samples.values.map(\.status))
        #expect(Set([200, 202, 401, 403, 404, 409, 410, 413, 422, 429, 500, 501, 503]).isSubset(of: statuses))
        #expect(try archive.sample("message_accepted").body.contains("\"execution_generation\":null"))
    }

    @Test(arguments: ["on", "some_off", "older_hermes", "no_authority", "consent_withheld"])
    func capabilitiesControlTheAvailableRoads(_ variant: String) throws {
        let sample = try ContractArchive.load().sample("capabilities_" + variant)
        let answer = WatchEventsWire.capabilities(status: sample.status, body: sample.data)
        let object = try #require(JSONSerialization.jsonObject(with: sample.data) as? [String: Any])
        if let features = object["features"] as? [String: Any] {
            #expect(features["bots"] == nil && features["avatars"] == nil)
            #expect(features["steer"] as? Bool == false)
        }
        if variant == "consent_withheld" { #expect(answer == .unavailable); return }
        guard case .supported(let caps) = answer else { Issue.record("Missing capabilities"); return }
        #expect(caps.canSend == ["on", "older_hermes"].contains(variant))
        #expect(caps.canFollow == (variant != "no_authority"))
        #expect(caps.asksInEvents == ["on", "some_off"].contains(variant))
        #expect(caps.waitMax == 25 && caps.sseMaxSeconds == 300)
    }

    @Test(arguments: ["state_idle", "state_running", "state_waiting", "state_empty"])
    func stateSaysWorkingButDoesNotInventQuestionText(_ name: String) throws {
        let sample = try ContractArchive.load().sample(name)
        let state = try #require(WatchEventsWire.state(status: sample.status, body: sample.data))
        #expect(state.working == ["state_running", "state_waiting"].contains(name))
        #expect(state.cursor?.isEmpty == false)
        #expect(state.handover == nil)
    }

    @Test func acceptedAndDuplicateAreTheSameAdmissionDespiteNullGeneration() throws {
        let archive = try ContractArchive.load()
        let accepted = try archive.sample("message_accepted"), duplicate = try archive.sample("message_duplicate")
        let first = WatchEventsWire.sendOutcome(status: accepted.status, body: accepted.data)
        #expect(first == WatchEventsWire.sendOutcome(status: duplicate.status, body: duplicate.data))
        guard case .accepted(let cursor, let admission, let status) = first else { Issue.record("Not admitted"); return }
        #expect(admission == "adm-1" && status == "queued" && cursor?.hasSuffix(":23") == true)
    }

    @Test(arguments: ["queue", "steer", "auto"])
    func everyModeUsesTheStableCoreQueueAndReusesItsAdmission(_ mode: String) throws {
        let archive = try ContractArchive.load()
        let first = try archive.sample("message_mode_" + mode)
        let duplicate = try archive.sample("message_mode_" + mode + "_duplicate")
        let request = try #require(JSONSerialization.jsonObject(with: Data(first.request_body.utf8)) as? [String: String])
        #expect(request["mode"] == mode)
        #expect(first.evidence?.core_intent == "queue")
        #expect(first.evidence?.core_request_id == WatchSubmission.gateway(try #require(request["client_id"])))
        #expect(first.status == 202 && duplicate.status == 202)
        let receipt = WatchEventsWire.sendOutcome(status: first.status, body: first.data)
        #expect(receipt == WatchEventsWire.sendOutcome(status: duplicate.status, body: duplicate.data))
        guard case .accepted(_, let admission, let status) = receipt else { Issue.record("No durable queue receipt"); return }
        #expect(admission?.isEmpty == false && status == "queued")
        if mode != "queue" {
            let response = try #require(JSONSerialization.jsonObject(with: first.data) as? [String: Any])
            #expect(response["fallback"] as? String == "queue")
            #expect(response["fallback_reason"] as? String == "steer_unavailable")
        }
    }

    @Test(arguments: ["approval_edit", "approval_connector_effect"])
    func unseenChangesOfferOnlyDenyAndRefuseAnAllow(_ name: String) throws {
        let archive = try ContractArchive.load()
        let sample = try archive.sample(name)
        let body = try #require(JSONSerialization.jsonObject(with: sample.data) as? [String: Any])
        let view = try #require((body["asks"] as? [[String: Any]])?.first)
        #expect(view["whole_command"] as? Bool == false)
        #expect(view["choices"] as? [String] == ["deny"])
        #expect(view["effect"] == nil && !sample.body.contains("sample-recipient"))
        let prefix = name == "approval_edit" ? "approval_edit" : "approval_connector"
        #expect(try archive.sample(prefix + "_refused").status == 422)
        #expect(try archive.sample(prefix + "_deny").status == 200)
        let ask = try archive.ask(name)
        #expect(WatchAskReply.decision(.runOnce).body(for: ask) == nil)
        if name == "approval_edit" { #expect(ask.limit == .edit) } // No diff is available: the client remains review-only.
        else { #expect(WatchAskReply.decision(.reject).body(for: ask) == ["choice": "deny"]) }
    }

    @Test(arguments: ["message_refused", "message_not_found", "message_too_long", "message_timeout", "error_409", "error_422", "error_401", "poll_error_429", "error_500", "error_501", "error_503"])
    func sendRefusalAndUncertaintyAreNotSuccess(_ name: String) throws {
        let sample = try ContractArchive.load().sample(name)
        let actual = WatchEventsWire.sendOutcome(status: sample.status, body: sample.data)
        let expected: WatchSendOutcome = switch sample.status {
        case 401: .signedOut
        case 501, 503: .unavailable
        case 429, 500, 504: .retry
        default: .refused(status: sample.status)
        }
        #expect(actual == expected)
    }

    @Test func questionWordsOptionsAndFreeTextAreExactlyTheProducers() throws {
        let archive = try ContractArchive.load()
        let single = try archive.ask("question_single")
        #expect(single.message().text == "Which trail?")
        #expect(single.message().question?.options == ["Loop", "Ridge"])
        #expect(single.message().question?.allowsCustom == true)
        #expect(single.source == "watch_asks" && single.generation == nil && single.limit == nil)
        #expect(WatchAskReply.option("Ridge").body(for: single) == ["answer": "Ridge"])
        let multi = try archive.ask("question_multi")
        #expect(multi.multiSelect && multi.message().text == "Which days?")
        #expect(WatchAskReply.picks(["Sunday", "Friday"]).body(for: multi) == ["answer": "[\"Friday\",\"Sunday\"]"])
        #expect(WatchAskReply.option("Friday").body(for: multi) == nil)
        let free = try archive.ask("question_free_text")
        #expect(free.message().text == "What should we bring?" && free.message().question?.options == [])
        #expect(WatchAskReply.ownWords("Water and a map").body(for: free) == ["answer": "Water and a map"])
    }

    @Test(arguments: [1, 2, 3]) func batchShowsWhichQuestionAndTheRightAnswerForm(_ index: Int) throws {
        let ask = try ContractArchive.load().ask("batch_\(index)")
        #expect(ask.message().askStep == "\(index) of 3")
        #expect(ask.batch?.hasMore == (index < 3))
        #expect(ask.multiSelect == (index == 2))
        #expect(ask.limit == nil)
        #expect(ask.message().text == ["Which trail should I plan?", "Which days could you walk?", "Anything the group should bring?"][index - 1])
    }

    @Test(arguments: ["approval_approve", "approval_deny", "approval_cut", "approval_description_cut", "approval_edit", "approval_jobs"])
    func approvalButtonsNeverOfferAnUnsafeAllow(_ name: String) throws {
        let ask = try ContractArchive.load().ask(name)
        switch name {
        case "approval_cut", "approval_description_cut", "approval_jobs":
            #expect(ask.decisions == [.reject])
            #expect(ask.decisionNote?.isEmpty == false)
            #expect(WatchAskReply.decision(.runOnce).body(for: ask) == nil)
        case "approval_edit":
            #expect(ask.limit == .edit && ask.decisions.isEmpty)
            #expect(ask.message().askNote?.isEmpty == false)
        default:
            #expect(ask.message().command == "echo trail")
            #expect(ask.message().text == "Print a trail label")
            #expect(ask.decisions == [.runOnce, .reject, .allowForChat, .alwaysAllow])
        }
        if name == "approval_jobs" { #expect(ask.jobNames == ["Trail weather", "Pack list"] && ask.jobs == 2) }
    }

    @Test func aCutDescriptionIsExplicitlyDenyOnlyOnTheWire() throws {
        let archive = try ContractArchive.load()
        let sample = try archive.sample("approval_description_cut")
        let body = try #require(JSONSerialization.jsonObject(with: sample.data) as? [String: Any])
        let row = try #require((body["asks"] as? [[String: Any]])?.first)
        #expect(row["whole_command"] as? Bool == false)
        #expect(row["choices"] as? [String] == ["deny"])
        #expect(try archive.sample("approval_description_refused").status == 422)
        #expect(try archive.sample("approval_description_deny").status == 200)
        let ask = try archive.ask("approval_description_cut")
        #expect(WatchAskReply.decision(.reject).body(for: ask) == ["choice": "deny"])
    }

    @Test(arguments: [false, true]) func aFullSSEChatReturnsReal429JSONAndCanFallBackToPoll(_ poll: Bool) async throws {
        let archive = try ContractArchive.load()
        let sample = try archive.sample("sse_error_429")
        #expect(sample.status == 429 && sample.headers["content-type"] == "application/json")
        #expect(sample.request_headers["accept"] == "text/event-stream")
        #expect(sample.body.contains("too_many_streams"))
        let gap = try archive.sample("poll_gap")
        var caps = WatchCapabilities()
        caps.authority = true; caps.eventsSSE = true; caps.eventsPoll = poll
        let transport = WatchEventsTransport(open: { _ in
            .init(status: sample.status, contentType: sample.headers["content-type"], chunks: AsyncThrowingStream {
                $0.yield(sample.data); $0.finish()
            })
        }, poll: { _ in gap.answer })
        let follower = WatchEventFollower(transport: transport, capabilities: caps, makeRequest: { _, _ in
            URLRequest(url: URL(string: "https://example.com/events")!)
        }, retryDelay: .milliseconds(1), pollPace: .zero)
        let follow = follower.follow(after: nil)
        defer { follow.cancel() }
        var frames: [WatchEventFrame] = [], failure: WatchFailure?
        do { for try await frame in follow.events { frames.append(frame) } }
        catch { failure = error as? WatchFailure }
        #expect(failure == (poll ? nil : .gateway(429)))
        #expect(frames.count == (poll ? 1 : 0))
    }

    @Test func realDeltasInterimAndCompletionNeverBecomeUnprojectedBubbles() throws {
        let archive = try ContractArchive.load()
        let poll = try archive.poll("poll_turn"), sse = try archive.sse("sse_turn")
        #expect(poll.frames.map(\.event) == sse.frames.map(\.event))
        #expect(poll.frames.map(\.event) == [.turnStarted(admission: "adm-1"), .delta("A trail with trees 🌲"),
            .interim("Checking the map"), .tool(name: "terminal", done: false), .tool(name: "terminal", done: true),
            .done(status: "complete", text: "A trail with trees 🌲", admission: "adm-1")])
        for frames in [poll.frames, sse.frames] {
            var turn = WatchReplyTurn(admission: "adm-1")
            var effects: [WatchReplyTurn.Effect] = []
            for frame in frames {
                effects.append(turn.apply(frame.event))
                #expect(!turn.hasText && turn.segments.isEmpty)
            }
            #expect(effects.last == .done(status: "complete"))
            #expect(!turn.following)
        }
        #expect(poll.cursor == poll.frames.last?.id)
        #expect(sse.parser.lastEventID == sse.frames.last?.id)
        #expect(try !archive.sample("poll_turn").body.contains("do not transmit"))
    }

    @Test func realPollGapTriggersExactlyOneSnapshotReload() throws {
        let poll = try ContractArchive.load().poll("poll_gap")
        #expect(poll.frames.map(\.event) == [.gap(cursor: poll.cursor)])
        var turn = WatchReplyTurn(admission: nil)
        #expect(turn.apply(try #require(poll.frames.first).event) == .gap(cursor: poll.cursor))
        #expect(turn.distrust && !turn.hasText)
    }

    @Test func realConsentOrOwnerRefusalOfPollIsNotASignOut() throws {
        let archive = try ContractArchive.load()
        for name in ["message_refused", "error_403", "capabilities_consent_withheld"] {
            let sample = try archive.sample(name)
            #expect(WatchEventsWire.poll(status: sample.status, body: sample.data) == .refused(status: 403))
        }
        let unauthorized = try archive.sample("error_401")
        #expect(WatchEventsWire.poll(status: unauthorized.status, body: unauthorized.data) == .signedOut)
    }

    @Test(arguments: ["sse_owner_refused", "sse_consent_refused"])
    func anSSEPolicyRefusalDoesNotExpireTheLogin(_ name: String) async throws {
        let sample = try ContractArchive.load().sample(name)
        var caps = WatchCapabilities()
        caps.authority = true; caps.eventsSSE = true; caps.eventsPoll = true
        let transport = WatchEventsTransport(open: { _ in
            .init(status: sample.status, contentType: sample.headers["content-type"], chunks: AsyncThrowingStream {
                $0.yield(sample.data); $0.finish()
            })
        }, poll: { _ in throw URLError(.cannotConnectToHost) })
        let follower = WatchEventFollower(transport: transport, capabilities: caps, makeRequest: { _, _ in
            URLRequest(url: URL(string: "https://example.com/events")!)
        }, retryDelay: .milliseconds(1), pollPace: .zero)
        let follow = follower.follow(after: nil)
        defer { follow.cancel() }
        var failure: WatchFailure?
        do { for try await _ in follow.events { Issue.record("A refused read supplied a frame") } }
        catch { failure = error as? WatchFailure }
        #expect(failure == .gateway(403))
    }

    @Test func overflowResumesWithoutLosingOrRepeatingAnyWords() throws {
        let archive = try ContractArchive.load()
        for transport in ["poll", "sse"] {
            let first = try transport == "poll" ? archive.poll("poll_overflow").frames : archive.sse("sse_overflow").frames
            let rest = try transport == "poll" ? archive.poll("poll_overflow_resume").frames : archive.sse("sse_overflow_resume").frames
            let words = (first + rest).compactMap { if case .delta(let words) = $0.event { words } else { nil } }.joined()
            #expect(words == "01234567")
            #expect(first.last?.id?.hasSuffix(":11") == true && rest.last?.id?.hasSuffix(":16") == true)
        }
    }

    @Test func heartbeatAndResumeDoNotMoveTheCursorOrInventText() throws {
        let archive = try ContractArchive.load()
        let poll = try archive.poll("poll_resume"), heartbeat = try archive.poll("poll_heartbeat")
        #expect(poll.frames.isEmpty && heartbeat.frames.isEmpty && poll.cursor == heartbeat.cursor)
        for name in ["sse_resume", "sse_heartbeat"] {
            let sse = try archive.sse(name)
            #expect(sse.frames.isEmpty && sse.parser.lastEventID == nil)
            #expect(sse.items.contains(.comment("ping")))
            #expect(sse.items.contains(.retry(3000)))
        }
        let gap = try archive.sse("sse_gap")
        #expect(gap.frames.count == 1)
        guard case .gap(let cursor) = gap.frames.first?.event else { Issue.record("No gap"); return }
        #expect(cursor == gap.parser.lastEventID)
    }

    @Test(arguments: [false, true]) func theRealFollowerResumesAfterTheOverflowCursor(sse: Bool) async throws {
        let archive = try ContractArchive.load()
        let first = try archive.sample(sse ? "sse_overflow" : "poll_overflow")
        let rest = try archive.sample(sse ? "sse_overflow_resume" : "poll_overflow_resume")
        let script = ScriptedTransport(sse
            ? [.stream([first.body], then: .end), .stream([rest.body], then: .hold)]
            : [.poll(first.status, first.body), .poll(rest.status, rest.body)])
        var caps = WatchCapabilities()
        caps.authority = true; caps.eventsSSE = sse; caps.eventsPoll = true
        let follower = WatchEventFollower(transport: script.transport, capabilities: caps, makeRequest: { after, streaming in
            var url = URLComponents(string: "https://example.com" + WatchEventsWire.eventsPath(session: "s1"))!
            url.queryItems = WatchEventsWire.query(profile: "default", after: after, wait: streaming ? nil : 25)
            var request = URLRequest(url: url.url!)
            if streaming {
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                request.setValue(after, forHTTPHeaderField: "Last-Event-ID")
            }
            return request
        }, retryDelay: .milliseconds(1), pollPace: .zero)
        let follow = follower.follow(after: nil)
        defer { follow.cancel() }
        var words = ""
        for try await frame in follow.events {
            if case .delta(let text) = frame.event { words += text }
            if words.count >= 8 { follow.cancel(); break }
        }
        // Poll production may already have scheduled the next read before the consumer cancels after frame two.
        #expect(words == "01234567" && script.requests.count >= 2)
        let resumed = try #require(script.requests.dropFirst().first)
        let cursor = try sse ? archive.sse("sse_overflow").parser.lastEventID : archive.poll("poll_overflow").cursor
        #expect(URLComponents(url: try #require(resumed.url), resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "after", value: cursor)) == true)
        if sse { #expect(resumed.value(forHTTPHeaderField: "Last-Event-ID") == cursor) }
    }
}

@MainActor private final class ContractRelay: WatchRelay {
    var sent: [WatchRelayMessage] = []
    func send(_ message: WatchRelayMessage) async throws { sent.append(message) }
}

/// Replays captured bytes at the production fetch seam, logging real outgoing requests.
/// No HTTP server, URLProtocol or URLSession task is created.
nonisolated private final class ContractGateway: @unchecked Sendable {
    private let lock = NSLock()
    private let archive: ContractArchive
    private var listing: String
    private var receipt: String
    private var sent = false
    private var log: [URLRequest] = []
    init(_ archive: ContractArchive, listing: String = "asks_idle", receipt: String = "question_answer") {
        self.archive = archive; self.listing = listing; self.receipt = receipt
    }
    var posts: [URLRequest] { lock.withLock { log.filter { $0.httpMethod == "POST" } } }
    var calls: [URLRequest] { lock.withLock { log } }
    func set(listing: String? = nil, receipt: String? = nil) {
        lock.withLock { if let listing { self.listing = listing }; if let receipt { self.receipt = receipt }; sent = false }
    }
    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            try self.lock.withLock {
                self.log.append(request)
                let path = request.url?.path ?? ""
                if request.httpMethod == "POST" {
                    let sample = try self.archive.sample(self.receipt)
                    self.sent = true
                    return sample.answer
                }
                switch path {
                case WatchEventsWire.capabilitiesPath: return try self.archive.sample("capabilities_on").answer
                case WatchAsksWire.path: return try self.archive.sample(self.sent && self.listing != "asks_idle" ? "asks_settled" : self.listing).answer
                case WatchEventsWire.statePath(session: "s1"): return try self.archive.sample("state_idle").answer
                case "/api/auth/me": return (Data(#"{"user":"demo"}"#.utf8), 200)
                default:
                    // Core, not plugin: an empty stored chat. Its HTTP handler is not part of this archive.
                    return (Data(#"{"session_id":"s1","messages":[],"pagination":{"returned":0}}"#.utf8), 200)
                }
            }
        }
    }
}

@Suite("Real plugin watch contract: live store") @MainActor struct WatchPluginContractStoreTests {
    private func source(_ gateway: ContractGateway, relay: ContractRelay = ContractRelay()) -> LiveWatchConversationSource {
        var account = WatchAccount(id: "contract-account", label: "Demo", url: "https://example.com", bearer: "fixture",
                                   bots: [.init(profile: "default", name: "Otto", session: "s1")])
        account.reviewBinding = "00000000-0000-0000-0000-000000000001"
        let source = LiveWatchConversationSource(account: account, relay: relay, fetch: gateway.fetch)
        source.stream.capabilities = WatchCapabilityCache()
        source.stream.sendRetryDelay = .milliseconds(1)
        source.askInterval = .seconds(300); source.asksIdle = .seconds(300); source.idleRefresh = .seconds(300)
        source.isActive = { true }; source.haptic = { _ in }
        return source
    }
    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition(), "Contract replay did not settle")
    }
    private func grant(_ source: LiveWatchConversationSource, ask: WatchAsk) async throws -> WatchNativeAskGrant {
        source.open("default")
        await source.refreshAsks("default")
        try await wait { source.messages(in: "default").contains { $0.askID == ask.id } }
        try await wait { source.messages(in: "default").first { $0.askID == ask.id }.flatMap { source.nativeAskGrant(for: $0, in: "default") } != nil }
        return try #require(source.messages(in: "default").first { $0.askID == ask.id }.flatMap { source.nativeAskGrant(for: $0, in: "default") })
    }

    @Test(arguments: ["question_single", "question_replayed", "question_multi", "question_free_text", "batch_1", "batch_2", "batch_3", "approval_approve", "approval_deny", "approval_cut", "approval_description_cut", "approval_connector_effect"])
    func realListingOffersNativeAnswersAndRealReceiptSettlesOnlyThatCard(_ name: String) async throws {
        let listing = name == "question_replayed" ? "question_single" : name
        let archive = try ContractArchive.load(), ask = try archive.ask(listing)
        let reply: WatchAskReply
        let receipt: String
        switch name {
        case "question_single": reply = .option("Ridge"); receipt = "question_answer"
        case "question_replayed": reply = .option("Ridge"); receipt = "question_replayed"
        case "question_multi": reply = .picks(["Sunday", "Friday"]); receipt = "multi_answer"
        case "question_free_text": reply = .ownWords("Water and a map"); receipt = "free_text_answer"
        case "batch_1": reply = .option("The ridge path"); receipt = "batch_1_answer"
        case "batch_2": reply = .picks(["Sunday", "Friday"]); receipt = "batch_2_answer"
        case "batch_3": reply = .ownWords("Water and a map"); receipt = "batch_3_answer"
        case "approval_approve": reply = .decision(.runOnce); receipt = "approval_approve_answer"
        case "approval_deny": reply = .decision(.reject); receipt = "approval_deny_answer"
        case "approval_description_cut": reply = .decision(.reject); receipt = "approval_description_deny"
        case "approval_connector_effect": reply = .decision(.reject); receipt = "approval_connector_deny"
        default: reply = .decision(.reject); receipt = "approval_cut_deny"
        }
        let gateway = ContractGateway(archive, listing: listing, receipt: receipt), source = source(gateway)
        defer { source.close("default") }
        let target = try await grant(source, ask: ask)
        let displayed = try #require(source.messages(in: "default").first { $0.askID == ask.id })
        #expect(displayed.text == ask.message().text)
        #expect(displayed.askStep == ask.message().askStep)
        #expect(await source.answerNativeAsk(target, reply: reply) == .answered)
        #expect(!source.messages(in: "default").contains { $0.askID == ask.id })
        #expect(source.nativeAskWasConsumed(target))
        #expect(source.nativeAskState(target) != .pending)
        let post = try #require(gateway.posts.first)
        #expect(gateway.posts.count == 1)
        #expect(post.url?.path == WatchAsksWire.path + "/" + ask.id)
        #expect(URLComponents(url: try #require(post.url), resolvingAgainstBaseURL: false)?.queryItems == WatchAsksWire.query(session: "s1", bot: "default"))
        let postedBody = try JSONSerialization.jsonObject(with: #require(post.httpBody)) as? [String: String]
        #expect(postedBody == reply.body(for: ask))
        let recordedRequest = try archive.sample(receipt)
        #expect(postedBody == (try JSONSerialization.jsonObject(with: Data(recordedRequest.request_body.utf8)) as? [String: String]))
        // The recorder asserts that this exact request form woke Hermes's own waiter with these words.
        #expect(reply.words(for: ask)?.isEmpty == false)
    }

    @Test func aRecordedBatchAdvancesOnTheSameOpenChat() async throws {
        let archive = try ContractArchive.load()
        let gateway = ContractGateway(archive, listing: "batch_1", receipt: "batch_1_answer"), source = source(gateway)
        defer { source.close("default") }
        let replies: [WatchAskReply] = [.option("The ridge path"), .picks(["Friday", "Sunday"]), .ownWords("Water and a map")]
        for index in 1...3 {
            gateway.set(listing: "batch_\(index)", receipt: "batch_\(index)_answer")
            let ask = try archive.ask("batch_\(index)"), target = try await grant(source, ask: ask)
            #expect(source.messages(in: "default").filter { $0.askID != nil }.map(\.askStep) == ["\(index) of 3"])
            #expect(await source.answerNativeAsk(target, reply: replies[index - 1]) == .answered)
        }
        #expect(gateway.posts.count == 3)
        #expect(!source.messages(in: "default").contains { $0.askID != nil })
        for (index, post) in gateway.posts.enumerated() {
            let recorded = try archive.sample("batch_\(index + 1)_answer")
            #expect(post.url?.path == String(recorded.route.split(separator: "?")[0]))
            #expect(try JSONSerialization.jsonObject(with: #require(post.httpBody)) as? [String: String]
                == JSONSerialization.jsonObject(with: Data(recorded.request_body.utf8)) as? [String: String])
        }
    }

    @Test(arguments: ["question_already_answered", "question_expired", "question_answered_elsewhere", "approval_answered_elsewhere", "error_422", "error_500"])
    func settlementIsNeutralAndOtherErrorsNeverClaimThePersonsAnswer(_ receipt: String) async throws {
        let archive = try ContractArchive.load()
        let listing = ["approval_answered_elsewhere": "approval_peer_before", "question_answered_elsewhere": "question_peer_before",
                       "question_expired": "question_expiring"][receipt] ?? "question_single"
        let gateway = ContractGateway(archive, listing: listing, receipt: receipt), source = source(gateway)
        defer { source.close("default") }
        let ask = try archive.ask(listing), target = try await grant(source, ask: ask)
        let settled = ["question_already_answered", "question_expired", "question_answered_elsewhere", "approval_answered_elsewhere"].contains(receipt)
        let result = await source.answerNativeAsk(target, reply: ask.isApproval ? .decision(.runOnce) : .option("Ridge"))
        #expect(result == (settled ? .settledElsewhere : receipt == "error_422" ? .refused : .unavailable))
        #expect(gateway.posts.count == 1)
        #expect(result != .answered)
        #expect(await source.answerNativeAsk(target, reply: .option("Ridge")) != .answered)
        #expect(gateway.posts.count == 1)
    }

    @Test(arguments: ["message_refused", "message_not_found", "message_too_long", "error_409"])
    func anExplicitSendRefusalKeepsWordsUnsentAndNeverRelaysThem(_ receipt: String) async throws {
        let archive = try ContractArchive.load(), relay = ContractRelay()
        let gateway = ContractGateway(archive, receipt: receipt), source = source(gateway, relay: relay)
        let suite = "WatchContract-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { source.close("default"); defaults.removePersistentDomain(forName: suite) }
        let store = WatchStore(source: source, appState: .bots, defaults: defaults)
        store.open("default")
        try await wait { store.history(in: "default") != .loading }
        store.post("Plan a walk", in: "default")
        try await wait { !gateway.posts.isEmpty && store.messages(in: "default").contains { $0.delivery == .failed || $0.delivery == .unknown } }
        #expect(relay.sent.isEmpty)
        let pending = try #require(store.messages(in: "default").first { $0.delivery != nil })
        #expect(pending.text == "Plan a walk" && pending.delivery == .failed)
        #expect(pending.delivery?.line == "Not sent · Tap to try again")
        #expect(gateway.posts.count == 1)
    }

    @Test func aWaitingQuestionBlocksChatWordsWithoutLosingThem() async throws {
        let archive = try ContractArchive.load(), relay = ContractRelay()
        let gateway = ContractGateway(archive, listing: "question_single"), source = source(gateway, relay: relay)
        let suite = "WatchContract-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { source.close("default"); defaults.removePersistentDomain(forName: suite) }
        let store = WatchStore(source: source, appState: .bots, defaults: defaults)
        store.open("default")
        try await wait { store.messages(in: "default").contains { $0.askID != nil } }
        #expect(store.state(in: "default") == .awaitingAnswer)
        let id = store.post("Keep my notes", in: "default")
        #expect(store.unsent(id)?.state == .waiting)
        #expect(store.messages(in: "default").contains { $0.text == "Which trail?" })
        #expect(store.messages(in: "default").contains { $0.text == "Keep my notes" && $0.delivery == .waiting })
        #expect(gateway.posts.isEmpty && relay.sent.isEmpty)
    }

    @Test func aRefusalCannotEraseUncertaintyFromAnEarlierGatewayAttempt() async throws {
        let archive = try ContractArchive.load(), relay = ContractRelay()
        let gateway = ContractGateway(archive, receipt: "error_409"), source = source(gateway, relay: relay)
        source.pinnedRoads["watch-contract-prior"] = .gateway
        let bot = try #require(source.account.bots.first)
        let start = await source.startOverWatchAPI(text: "Plan a walk", bot: bot, session: "s1", clientID: "watch-contract-prior")
        #expect(start.failed && start.posted && !start.refused && !start.sent)
        #expect(gateway.posts.count == 1 && relay.sent.isEmpty)
    }

    @Test func timedOutAdmissionKeepsTheSameIdAndThePersonsUnconfirmedBubble() async throws {
        let archive = try ContractArchive.load(), relay = ContractRelay()
        let gateway = ContractGateway(archive, receipt: "message_timeout"), source = source(gateway, relay: relay)
        let suite = "WatchContract-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { source.close("default"); defaults.removePersistentDomain(forName: suite) }
        let store = WatchStore(source: source, appState: .bots, defaults: defaults)
        store.open("default")
        try await wait { store.history(in: "default") != .loading }
        let id = store.post("Plan a walk", in: "default")
        try await wait { store.unsent(id)?.state == .unknown }
        #expect(gateway.posts.count == 3 && relay.sent.isEmpty)
        #expect(store.unsent(id)?.text == "Plan a walk" && store.unsent(id)?.maybeSent == true)
        #expect(store.messages(in: "default").contains { $0.text == "Plan a walk" && $0.delivery == .unknown })
        let bodies = try gateway.posts.map { try JSONSerialization.jsonObject(with: #require($0.httpBody)) as? [String: Any] }
        #expect(bodies.allSatisfy { $0?["client_id"] as? String == id })
    }
}
