import Foundation
import Testing
@testable import HermesWatch

// Made-up gateways, sessions and messages only (example.com, tail1234).

private func data(_ text: String) -> Data { Data(text.utf8) }

func sse(_ type: String, _ seq: Int, _ fields: [String: Any] = [:], epoch: String = "e1") -> String {
    var object = fields
    object["seq"] = seq
    object["type"] = type
    let json = String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    return "id: \(epoch):\(seq)\nevent: \(type)\ndata: \(json)\n\n"
}

@Suite("Watch API: capabilities and sends") struct WatchEventsWireTests {
    private let ok = #"{"ok":true,"api":1,"plugin":"0.9.105","authority":true,"features":{"send":true,"steer":true,"events_poll":true,"events_sse":true,"approvals":true,"questions":true,"model":false},"limits":{"wait_max":25.0,"sse_max_seconds":300.0}}"#

    @Test func capabilitiesAreReadAndRefusalsAreTold() {
        guard case .supported(let caps) = WatchEventsWire.capabilities(status: 200, body: data(ok)) else { Issue.record("not supported"); return }
        #expect(caps.canSend && caps.canFollow && caps.asksInEvents && caps.eventsSSE && caps.eventsPoll)
        #expect(caps.waitMax == 25 && caps.sseMaxSeconds == 300)
        #expect(WatchEventsWire.capabilities(status: 404, body: data(#"{"detail":"Plugin not found"}"#)) == .unsupported)
        #expect(WatchEventsWire.capabilities(status: 501, body: Data()) == .unsupported)
        #expect(WatchEventsWire.capabilities(status: 502, body: Data()) == .unavailable)
        #expect(WatchEventsWire.capabilities(status: 200, body: data("<html>")) == .unavailable)
        #expect(WatchEventsWire.capabilities(status: 401, body: data(#"{"detail":"Unauthorized"}"#)) == .unavailable)
    }

    @Test func missingOrUnknownBotParameterMeansUnknownNotNoAuthority() {
        for (status, body) in [(400, #"{"ok":false,"error":"profile_required"}"#),
                               (422, #"{"detail":[{"loc":["query","bot"],"msg":"unknown parameter"}]}"#),
                               (200, #"{"ok":true,"features":{"approvals":true}}"#)] {
            #expect(WatchEventsWire.capabilities(status: status, body: data(body)) == .unavailable)
        }
    }

    @Test func noAuthorityTurnsEveryChatFeatureOff() {
        let body = #"{"ok":true,"authority":false,"features":{"send":true,"events_poll":true,"events_sse":true,"approvals":true}}"#
        guard case .supported(let caps) = WatchEventsWire.capabilities(status: 200, body: data(body)) else { Issue.record("x"); return }
        #expect(!caps.canSend && !caps.canFollow && !caps.eventsSSE && !caps.eventsPoll)
    }

    @Test func aClientIDIsValidAndNewEveryTime() {
        let first = WatchEventsWire.clientID(), second = WatchEventsWire.clientID()
        #expect(first != second)
        #expect(WatchEventsWire.validClientID(first))
        #expect(!WatchEventsWire.validClientID("short") && !WatchEventsWire.validClientID("has space in it!"))
    }

    @Test func theSendBodyCarriesTheIDTheTextAndTheOrigin() throws {
        let body = WatchEventsWire.sendBody(clientID: "watch-abcdef123456", text: "On my way \"now\"")
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(object["client_id"] as? String == "watch-abcdef123456")
        #expect(object["text"] as? String == "On my way \"now\"")
        #expect(object["mode"] as? String == "queue")
        #expect((object["origin"] as? [String: String]) == ["kind": "watch"])
    }

    @Test func sendAnswersMapToWhatTheWatchDoes() {
        let accepted = #"{"ok":true,"status":"queued","admission_id":"adm-1","cursor":"e1:4"}"#
        #expect(WatchEventsWire.sendOutcome(status: 202, body: data(accepted)) == .accepted(cursor: "e1:4", admission: "adm-1", status: "queued"))
        #expect(WatchEventsWire.sendOutcome(status: 503, body: data(#"{"ok":false,"error":"authority_unavailable"}"#)) == .unavailable)
        #expect(WatchEventsWire.sendOutcome(status: 501, body: data(#"{"ok":false,"error":"feature_unavailable"}"#)) == .unavailable)
        #expect(WatchEventsWire.sendOutcome(status: 404, body: data(#"{"detail":"Plugin not found"}"#)) == .unavailable)
        #expect(WatchEventsWire.sendOutcome(status: 504, body: data(#"{"ok":false,"error":"send_timeout"}"#)) == .retry)
        #expect(WatchEventsWire.sendOutcome(status: 429, body: Data()) == .retry)
        #expect(WatchEventsWire.sendOutcome(status: 401, body: Data()) == .signedOut)
        #expect(WatchEventsWire.sendOutcome(status: 403, body: Data("<html>".utf8)) == .signedOut)
        #expect(WatchEventsWire.sendOutcome(status: 403, body: Data(#"{"ok":false,"error":"permission_denied"}"#.utf8)) == .refused(status: 403))
        #expect(WatchEventsWire.sendOutcome(status: 200, body: Data("<html>Sign in</html>".utf8)) == .retry)
        #expect(WatchEventsWire.sendOutcome(status: 413, body: data(#"{"ok":false,"error":"text_too_long"}"#)) == .refused(status: 413))
        #expect(WatchEventsWire.sendOutcome(status: 409, body: data(#"{"ok":false,"error":"admission_conflict"}"#)) == .refused(status: 409))
    }

    @Test(arguments: [200, 202], ["{}", #"{"error":"login_required"}"#,
        #"{"ok":true}"#, #"{"ok":1,"admission_id":"adm-1","status":"queued"}"#,
        #"{"ok":true,"admission_id":"","status":"queued"}"#,
        #"{"ok":true,"admission_id":"   ","status":"queued"}"#,
        #"{"ok":true,"admission_id":"adm-1"}"#,
        #"{"ok":true,"admission_id":"adm-1","status":"unknown"}"#,
        #"{"ok":true,"admission_id":"adm-1","status":"terminal"}"#,
        #"{"ok":true,"admission_id":"adm-1","status":"future"}"#])
    func onlyAnAffirmativeKnownQueueReceiptIsSent(status: Int, body: String) {
        #expect(WatchEventsWire.sendOutcome(status: status, body: data(body)) == .retry)
    }

    @Test(arguments: ["", "<html>Unavailable</html>", "{}", #"{"error":17}"#, #"{"error":"other_failure"}"#])
    func anOpaque503IsUncertainNotAnAbsentAuthority(_ body: String) {
        #expect(WatchEventsWire.sendOutcome(status: 503, body: data(body)) == .retry)
    }

    @Test func stateGivesWorkingAndTheCursor() {
        let body = #"{"ok":true,"session_id":"s","working":true,"execution_state":"running","cursor":"e1:76"}"#
        #expect(WatchEventsWire.state(status: 200, body: data(body)) == .init(working: true, cursor: "e1:76"))
        #expect(WatchEventsWire.state(status: 403, body: data(body)) == nil)
    }

    @Test func routesAreUnderTheV1PathWithTheProfile() {
        #expect(WatchEventsWire.eventsPath(session: "a/b") == "/api/plugins/hermes-hq-push/watch/v1/sessions/a%2Fb/events")
        let query = WatchEventsWire.query(profile: "otto", after: "e1:4", wait: 25)
        #expect(query.map { "\($0.name)=\($0.value ?? "")" } == ["bot=otto", "after=e1:4", "wait=25"])
        #expect(WatchEventsWire.query(profile: "otto").count == 1)
    }
}

@Suite("Watch API: SSE parser") struct WatchSSEParserTests {
    private func messages(_ items: [WatchSSEParser.Item]) -> [WatchSSEParser.Message] {
        items.compactMap { if case .message(let message) = $0 { message } else { nil } }
    }

    @Test func anEventComesOutWhole() {
        var parser = WatchSSEParser()
        let items = parser.feed(data("id: e1:3\nevent: delta\ndata: {\"seq\":3,\"type\":\"delta\",\"text\":\"Hi\"}\n\n"))
        #expect(messages(items) == [.init(id: "e1:3", event: "delta", data: #"{"seq":3,"type":"delta","text":"Hi"}"#)])
        #expect(parser.lastEventID == "e1:3")
    }

    @Test func anyCutOfTheBytesGivesTheSameEvents() {
        let text = ": cursor e1:0\nretry: 3000\n\n" + sse("turn.started", 1, ["admission_id": "a1"]) + ": ping\n\n"
            + sse("delta", 2, ["text": "Zażółć gęślą jaźń 🙂"]) + sse("turn.done", 3, ["status": "complete", "text": ""])
        let bytes = Array(text.utf8)
        var whole = WatchSSEParser()
        let expected = whole.feed(Data(bytes))
        #expect(messages(expected).count == 3)
        for size in [1, 2, 3, 5, 7, 16, 64] {
            var parser = WatchSSEParser()
            var items: [WatchSSEParser.Item] = []
            var index = 0
            while index < bytes.count {
                items += parser.feed(Data(bytes[index..<min(index + size, bytes.count)]))
                index += size
            }
            #expect(items == expected, "chunks of \(size)")
        }
    }

    @Test func severalDataLinesJoinWithANewline() {
        var parser = WatchSSEParser()
        let items = parser.feed(data("event: status\ndata: first\ndata: second\ndata:\ndata: last\n\n"))
        #expect(messages(items).first?.data == "first\nsecond\n\nlast")
    }

    @Test func commentsAreHeartbeatsAndRetryIsRead() {
        var parser = WatchSSEParser()
        let items = parser.feed(data(": ping\n\nretry: 3000\n\n:cursor e1:9\n"))
        #expect(items == [.comment("ping"), .retry(3000), .comment("cursor e1:9")])
        #expect(messages(items).isEmpty)
    }

    @Test func lineEndingsMayBeLFCRLFOrCR() {
        var parser = WatchSSEParser()
        var items = parser.feed(data("id: e1:1\r\ndata: a\r\n\r\n"))
        items += parser.feed(data("id: e1:2\rdata: b\r\r"))
        items += parser.feed(data("data: c\n\n"))
        #expect(messages(items).map(\.data) == ["a", "b", "c"])
        #expect(messages(items).map(\.id) == ["e1:1", "e1:2", "e1:2"])   // an id stays until another comes
    }

    @Test func aCRatTheEndOfAChunkWaitsForTheLFAfterIt() {
        var parser = WatchSSEParser()
        var items = parser.feed(data("data: a\r"))
        #expect(items.isEmpty)
        items += parser.feed(data("\n\r\n"))
        #expect(messages(items).map(\.data) == ["a"])
    }

    @Test func anEventWithoutDataIsNotSentAndABOMIsSkipped() {
        var parser = WatchSSEParser()
        let items = parser.feed(data("\u{FEFF}event: x\n\ndata: y\n\n"))
        #expect(messages(items).map(\.data) == ["y"])
        #expect(messages(items).first?.event == nil)
    }
}

@Suite("Watch API: events and polls") struct WatchEventDecodeTests {
    @Test func eachTypeBecomesAnEvent() {
        func event(_ json: String, name: String? = nil) -> WatchEvent? {
            WatchEventsWire.event(try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any], name: name)
        }
        #expect(event(#"{"seq":1,"type":"turn.started","admission_id":"a"}"#) == .turnStarted(admission: "a"))
        #expect(event(#"{"type":"delta","text":"Hi"}"#) == .delta("Hi"))
        #expect(event(#"{"type":"delta","text":""}"#) == nil)
        #expect(event(#"{"type":"segment"}"#) == .segment)
        #expect(event(#"{"type":"tool","phase":"done","name":"terminal","tool_id":"t1"}"#) == .tool(name: "terminal", done: true))
        #expect(event(#"{"type":"turn.done","status":"complete","text":"","admission_id":"a"}"#) == .done(status: "complete", text: "", admission: "a"))
        #expect(event(#"{"type":"approval.request"}"#) == .ask)
        #expect(event(#"{"type":"question.settled"}"#) == .ask)
        #expect(event(#"{"type":"gap","snapshot_required":true,"cursor":"e2:0"}"#) == .gap(cursor: "e2:0"))
        #expect(event(#"{"text":"x"}"#, name: "delta") == .delta("x"))
        #expect(event(#"{"type":"something.new"}"#) == nil)
    }

    @Test func aLongPollAnswerHasFramesWithCursors() {
        let body = #"{"ok":true,"events":[{"seq":5,"type":"delta","text":"A"},{"seq":6,"type":"delta","text":"B"}],"cursor":"e1:6","snapshot_required":false}"#
        #expect(WatchEventsWire.poll(status: 200, body: data(body)) == .events(
            frames: [.init(id: "e1:5", event: .delta("A")), .init(id: "e1:6", event: .delta("B"))], cursor: "e1:6", superseded: false))
        let empty = #"{"ok":true,"events":[],"cursor":"e1:6","snapshot_required":false}"#
        #expect(WatchEventsWire.poll(status: 200, body: data(empty)) == .events(frames: [], cursor: "e1:6", superseded: false))
    }

    @Test func aSnapshotRequiredAnswerIsAGap() {
        let body = #"{"ok":true,"events":[],"cursor":"e2:0","snapshot_required":true}"#
        #expect(WatchEventsWire.poll(status: 200, body: data(body)) == .events(frames: [.init(id: nil, event: .gap(cursor: "e2:0"))], cursor: "e2:0", superseded: false))
    }

    @Test(arguments: ["", "<html>Forbidden</html>", #"{"error":"new_policy"}"#, #"{"error":17}"#])
    func only401ExpiresTheLoginOnALongPoll(_ body: String) {
        #expect(WatchEventsWire.poll(status: 403, body: data(body)) == .refused(status: 403))
        #expect(WatchEventsWire.poll(status: 401, body: data(body)) == .signedOut)
    }

    @Test func refusalsOfAPoll() {
        #expect(WatchEventsWire.poll(status: 401, body: Data()) == .signedOut)
        #expect(WatchEventsWire.poll(status: 503, body: data(#"{"ok":false,"error":"authority_unavailable"}"#)) == .refused(status: 503))
        #expect(WatchEventsWire.poll(status: 200, body: data("nope")) == .refused(status: 0))
        let superseded = #"{"ok":true,"events":[],"cursor":"e1:6","snapshot_required":false,"superseded":true}"#
        #expect(WatchEventsWire.poll(status: 200, body: data(superseded)) == .events(frames: [], cursor: "e1:6", superseded: true))
    }
}

@Suite("Watch API: working-only live reply") struct WatchReplyTurnTests {
    @Test func noSplitOfSilenceCanAccumulateWords() {
        for words in ["[SILENT]", "NO_REPLY", "<think>x</think>[SILENT]", "Ordinary answer."] {
            for cut in 0...words.count {
                var turn = WatchReplyTurn(admission: "mine")
                _ = turn.apply(.turnStarted(admission: "mine"))
                let index = words.index(words.startIndex, offsetBy: cut)
                #expect(turn.apply(.delta(String(words[..<index]))) == .none)
                #expect(!turn.hasText && turn.segments.isEmpty)
                #expect(turn.apply(.segment) == .none)
                #expect(turn.apply(.delta(String(words[index...]))) == .none)
                #expect(turn.apply(.done(status: "complete", text: words, admission: "mine")) == .done(status: "complete"))
                #expect(!turn.hasText && turn.current.isEmpty && turn.finished.isEmpty)
            }
        }
    }

    @Test func doneOnlyAndCancellationNeverContainWords() {
        for status in ["complete", "cancelled", "failed"] {
            var turn = WatchReplyTurn(admission: "mine")
            #expect(turn.apply(.done(status: status, text: "NO_REPLY", admission: "other")) == .none)
            #expect(turn.apply(.done(status: status, text: "NO_REPLY", admission: "mine")) == .done(status: status))
            #expect(turn.segments.isEmpty)
        }
    }

    @Test func unrelatedTerminalCannotSettleAnAdmittedTurn() {
        var turn = WatchReplyTurn(admission: "mine")
        _ = turn.apply(.turnStarted(admission: "mine"))
        #expect(turn.apply(.done(status: "complete", text: "Other", admission: "other")) == .none)
        #expect(turn.apply(.ask) == .ask)
        #expect(turn.apply(.gap(cursor: "e2:0")) == .gap(cursor: "e2:0"))
        #expect(turn.apply(.delta("hidden suffix")) == .none)
        #expect(turn.apply(.done(status: "cancelled", text: "", admission: "mine")) == .done(status: "cancelled"))
        #expect(turn.segments.isEmpty)
    }
}

@Suite("Watch API: streamed text") struct WatchStreamTextTests {
    @Test func theCutIsAfterTheLastWholeParagraph() {
        let text = "First paragraph.\n\nSecond one is still being wri"
        let split = WatchStreamText.split(text, committed: 0, advance: true, final: false)
        #expect(split.stable == "First paragraph.\n\n")
        #expect(split.tail == "Second one is still being wri")
        #expect(split.stable + split.tail == text)
    }

    @Test func theMarkdownPartOnlyAdvancesWhenAllowedAndNeverShrinks() {
        let text = "One.\n\nTwo.\n\nThree"
        let first = WatchStreamText.split(text, committed: 0, advance: true, final: false)
        #expect(first.stable == "One.\n\nTwo.\n\n")
        let held = WatchStreamText.split(text + "\n\nFour.\n\nFi", committed: first.committed, advance: false, final: false)
        #expect(held.stable == "One.\n\nTwo.\n\n")
        let later = WatchStreamText.split(text + "\n\nFour.\n\nFi", committed: held.committed, advance: true, final: false)
        #expect(later.stable.hasSuffix("Four.\n\n") && later.tail == "Fi")
    }

    @Test func aBlankLineInsideACodeFenceIsNoCut() {
        let text = "Intro.\n\n```swift\nlet a = 1\n\nlet b = 2\n"
        #expect(WatchStreamText.split(text, committed: 0, advance: true, final: false).stable == "Intro.\n\n")
        let closed = text + "```\n\nAfter"
        #expect(WatchStreamText.split(closed, committed: 0, advance: true, final: false).tail == "After")
    }

    @Test func theEndIsAllMarkdownAndAShortTextIsAllTail() {
        #expect(WatchStreamText.split("One.\n\nTwo", committed: 3, advance: false, final: true) == ("One.\n\nTwo", "", 9))
        #expect(WatchStreamText.split("Just words", committed: 0, advance: true, final: false).tail == "Just words")
        #expect(WatchStreamText.split("", committed: 4, advance: true, final: false) == ("", "", 0))
    }
}

// MARK: The follower, with a scripted transport

/// What one `open` or `poll` of a stub transport does.
nonisolated enum Script {
    /// Answer 200 text/event-stream with these chunks, then end (`.end`), hold open (`.hold`) or fail (`.fail`).
    case stream([String], then: Ending)
    case status(Int, type: String = "application/json")
    case poll(Int, String)
    case failure(URLError.Code)
    enum Ending { case end, hold, fail }
}

nonisolated final class ScriptedTransport: @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [Script]
    private(set) var requests: [URLRequest] = []
    init(_ scripts: [Script]) { self.scripts = scripts }

    private func next(_ request: URLRequest) -> Script? {
        lock.withLock {
            requests.append(request)
            return scripts.isEmpty ? nil : scripts.removeFirst()
        }
    }

    var transport: WatchEventsTransport {
        WatchEventsTransport(open: { request in
            switch self.next(request) {
            case .stream(let chunks, let ending):
                let body = AsyncThrowingStream<Data, Error> { continuation in
                    let task = Task {
                        for chunk in chunks { continuation.yield(Data(chunk.utf8)); try? await Task.sleep(for: .milliseconds(2)) }
                        switch ending {
                        case .end: continuation.finish()
                        case .fail: continuation.finish(throwing: URLError(.networkConnectionLost))
                        case .hold: try? await Task.sleep(for: .seconds(30)); continuation.finish()
                        }
                    }
                    continuation.onTermination = { _ in task.cancel() }
                }
                return .init(status: 200, contentType: "text/event-stream", chunks: body)
            case .status(let code, let type):
                return .init(status: code, contentType: type, chunks: AsyncThrowingStream { $0.finish() })
            case .failure(let code): throw URLError(code)
            case .poll, nil: throw URLError(.cannotConnectToHost)
            }
        }, poll: { request in
            switch self.next(request) {
            case .poll(let status, let body): return (Data(body.utf8), status)
            case .failure(let code): throw URLError(code)
            default: throw URLError(.cannotConnectToHost)
            }
        })
    }
}

private func caps(sse: Bool = true, poll: Bool = true) -> WatchCapabilities {
    var caps = WatchCapabilities()
    caps.authority = true; caps.send = true; caps.eventsSSE = sse; caps.eventsPoll = poll
    return caps
}

private func follower(_ script: ScriptedTransport, caps: WatchCapabilities, delay: Duration = .milliseconds(5)) -> WatchEventFollower {
    WatchEventFollower(transport: script.transport, capabilities: caps, makeRequest: { after, streaming in
        var components = URLComponents(string: "https://hermes.example.com/events")!
        components.queryItems = WatchEventsWire.query(profile: "otto", after: after, wait: streaming ? nil : 25)
        var request = URLRequest(url: components.url!)
        if streaming { request.setValue("text/event-stream", forHTTPHeaderField: "Accept") }
        if streaming, let after { request.setValue(after, forHTTPHeaderField: "Last-Event-ID") }
        return request
    }, retryDelay: delay, pollPace: .zero)
}

private func pacedFollower(_ script: ScriptedTransport, pace: Duration) -> WatchEventFollower {
    var paced = follower(script, caps: caps(sse: false))
    paced.pollPace = pace
    return paced
}

private func collect(_ follow: WatchEventFollower.Follow, until stop: (WatchEventFrame) -> Bool) async -> (frames: [WatchEventFrame], error: Error?) {
    var frames: [WatchEventFrame] = []
    do {
        for try await frame in follow.events {
            frames.append(frame)
            if stop(frame) { follow.cancel(); break }
        }
        return (frames, nil)
    } catch {
        return (frames, error)
    }
}

@Suite("Watch API: following events") struct WatchEventFollowerTests {
    @Test func anUnknownLongPoll403NeverBecomesSignInExpired() async {
        var caps = WatchCapabilities()
        caps.authority = true; caps.eventsPoll = true
        let transport = WatchEventsTransport(open: { _ in throw URLError(.unsupportedURL) }, poll: { _ in
            (Data("<html>Forbidden</html>".utf8), 403)
        })
        let follower = WatchEventFollower(transport: transport, capabilities: caps, makeRequest: { _, _ in
            URLRequest(url: URL(string: "https://example.com/events")!)
        }, retryDelay: .milliseconds(1), maxFailures: 1, pollPace: .zero)
        let follow = follower.follow(after: nil)
        defer { follow.cancel() }
        var failure: WatchFailure?
        do { for try await _ in follow.events { Issue.record("A refused poll supplied an event") } }
        catch { failure = error as? WatchFailure }
        #expect(failure == .unreachable)
    }
    @Test func aStreamGivesFramesAndCursors() async {
        let script = ScriptedTransport([.stream([": cursor e1:0\n\n", sse("turn.started", 1, ["admission_id": "a"]), sse("delta", 2, ["text": "Hi "]),
                                                  sse("delta", 3, ["text": "there"])], then: .hold)])
        let result = await collect(follower(script, caps: caps()).follow(after: "e1:0")) { $0.event == .delta("there") }
        #expect(result.frames.map(\.event) == [.turnStarted(admission: "a"), .delta("Hi "), .delta("there")])
        #expect(result.frames.map(\.id) == ["e1:1", "e1:2", "e1:3"])
        let request = script.requests[0]
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(request.url?.query?.contains("after=e1:0") == true)
    }

    @Test func aDroppedStreamOpensAgainFromTheLastCursorWithoutRepeats() async {
        let script = ScriptedTransport([
            .stream([sse("delta", 2, ["text": "one "]), sse("delta", 3, ["text": "two "])], then: .fail),
            .stream([sse("delta", 4, ["text": "three"])], then: .hold)])
        let result = await collect(follower(script, caps: caps()).follow(after: "e1:1")) { $0.event == .delta("three") }
        #expect(result.frames.compactMap { if case .delta(let t) = $0.event { t } else { nil } } == ["one ", "two ", "three"])
        #expect(script.requests.count == 2)
        #expect(script.requests[1].value(forHTTPHeaderField: "Last-Event-ID") == "e1:3")
        #expect(script.requests[1].url?.query?.contains("after=e1:3") == true)
    }

    @Test func aStreamClosedByTheGatewayOpensAgain() async {
        let script = ScriptedTransport([
            .stream([": ping\n\n", sse("delta", 2, ["text": "a"])], then: .end),
            .stream([sse("delta", 3, ["text": "b"])], then: .hold)])
        let result = await collect(follower(script, caps: caps()).follow(after: "e1:1")) { $0.event == .delta("b") }
        #expect(result.frames.count == 2)
        #expect(script.requests[1].value(forHTTPHeaderField: "Last-Event-ID") == "e1:2")
    }

    @Test func aGapEndsTheStreamAndIsTold() async {
        let script = ScriptedTransport([.stream([sse("gap", 0, ["snapshot_required": true, "cursor": "e2:0"], epoch: "e2"), sse("delta", 1, ["text": "never"], epoch: "e2")], then: .hold)])
        let result = await collect(follower(script, caps: caps()).follow(after: "e1:9")) { _ in false }
        #expect(result.error == nil)
        #expect(result.frames.map(\.event) == [.gap(cursor: "e2:0")])
    }

    @Test func aStreamThatFailsToOpenFallsBackToLongPolls() async {
        let poll = #"{"ok":true,"events":[{"seq":5,"type":"delta","text":"Hello"}],"cursor":"e1:5","snapshot_required":false}"#
        let script = ScriptedTransport([.status(429), .poll(200, poll)])
        let result = await collect(follower(script, caps: caps()).follow(after: "e1:4")) { $0.event == .delta("Hello") }
        #expect(result.frames.map(\.id) == ["e1:5"])
        #expect(script.requests[1].url?.query?.contains("wait=25") == true)
        #expect(script.requests[1].value(forHTTPHeaderField: "Accept") != "text/event-stream")
    }

    @Test func aPageInsteadOfAStreamFallsBackToLongPolls() async {
        let poll = #"{"ok":true,"events":[{"seq":1,"type":"delta","text":"x"}],"cursor":"e1:1"}"#
        let script = ScriptedTransport([.status(200, type: "text/html"), .poll(200, poll)])
        let result = await collect(follower(script, caps: caps()).follow(after: nil)) { _ in true }
        #expect(result.frames.count == 1)
    }

    @Test func longPollsGoOnFromTheReturnedCursor() async {
        let first = #"{"ok":true,"events":[{"seq":5,"type":"delta","text":"A"}],"cursor":"e1:5"}"#
        let empty = #"{"ok":true,"events":[],"cursor":"e1:5"}"#
        let last = #"{"ok":true,"events":[{"seq":6,"type":"turn.done","status":"complete","text":""}],"cursor":"e1:6"}"#
        let script = ScriptedTransport([.poll(200, first), .poll(200, empty), .poll(200, last)])
        let result = await collect(follower(script, caps: caps(sse: false)).follow(after: "e1:4")) { if case .done = $0.event { true } else { false } }
        #expect(result.frames.map(\.id) == ["e1:5", "e1:6"])
        #expect(script.requests.prefix(3).map { $0.url?.query ?? "" }.map { $0.contains("after=e1:4") ? 4 : $0.contains("after=e1:5") ? 5 : 0 } == [4, 5, 5])
    }

    @Test func longPollsThatBringEventsAreSpacedByThePace() async {
        let started = #"{"ok":true,"events":[{"seq":4,"type":"turn.started","admission_id":"a"}],"cursor":"e1:4"}"#
        let one = #"{"ok":true,"events":[{"seq":5,"type":"delta","text":"A"}],"cursor":"e1:5"}"#
        let two = #"{"ok":true,"events":[{"seq":6,"type":"delta","text":"B"}],"cursor":"e1:6"}"#
        let script = ScriptedTransport([.poll(200, started), .poll(200, one), .poll(200, two)])
        let began = ContinuousClock.now
        let result = await collect(pacedFollower(script, pace: .milliseconds(300)).follow(after: "e1:3")) { $0.event == .delta("B") }
        #expect(result.frames.count == 3)
        // One pause (after the poll with words), not two: the poll with `turn.started` was followed at once.
        let spent = ContinuousClock.now - began
        #expect(spent >= .milliseconds(280) && spent < .milliseconds(550))
    }

    @Test func aPollGapEndsTheFollow() async {
        let script = ScriptedTransport([.poll(200, #"{"ok":true,"events":[],"cursor":"e2:0","snapshot_required":true}"#)])
        let result = await collect(follower(script, caps: caps(sse: false)).follow(after: "e1:4")) { _ in false }
        #expect(result.frames.map(\.event) == [.gap(cursor: "e2:0")])
    }

    @Test func nothingWorkingEndsWithAnError() async {
        let script = ScriptedTransport([.failure(.notConnectedToInternet), .failure(.notConnectedToInternet), .failure(.notConnectedToInternet),
                                        .failure(.notConnectedToInternet), .failure(.notConnectedToInternet), .failure(.notConnectedToInternet)])
        let result = await collect(follower(script, caps: caps()).follow(after: "e1:4")) { _ in false }
        #expect(result.frames.isEmpty)
        #expect(result.error != nil)
        #expect(script.requests.count <= 6)
    }

    @Test func aPollRefusedWith503EndsAtOnce() async {
        let script = ScriptedTransport([.poll(503, #"{"ok":false,"error":"authority_unavailable"}"#)])
        let result = await collect(follower(script, caps: caps(sse: false)).follow(after: "e1:4")) { _ in false }
        #expect(result.error as? WatchFailure == .gateway(503))
        #expect(script.requests.count == 1)
    }

    @Test func cancellingClosesTheStream() async throws {
        let script = ScriptedTransport([.stream([sse("delta", 2, ["text": "a"])], then: .hold)])
        let follow = follower(script, caps: caps()).follow(after: "e1:1")
        var seen = 0
        for try await _ in follow.events { seen += 1; follow.cancel() }
        #expect(seen == 1)
        #expect(script.requests.count == 1)
    }
}

@Suite("Watch API: capability cache") struct WatchCapabilityCacheTests {
    @Test func anAnswerIsKeptTenMinutesAndAnUnsupportedOneToo() {
        nonisolated(unsafe) var clock = Date(timeIntervalSince1970: 1_000)
        let cache = WatchCapabilityCache(now: { clock })
        #expect(cache.lookup("g|otto") == nil)
        cache.store(caps(), for: "g|otto")
        cache.store(nil, for: "g|ivy")
        clock += 599
        #expect(cache.lookup("g|otto") == .some(caps()))
        #expect(cache.lookup("g|ivy") == .some(nil))
        clock += 2
        #expect(cache.lookup("g|otto") == nil)
        #expect(cache.lookup("g|ivy") == nil)
    }
}
