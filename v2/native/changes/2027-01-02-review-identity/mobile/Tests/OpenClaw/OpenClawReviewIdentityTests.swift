import Foundation
import Testing
@testable import HermesHQNative

@MainActor
struct OpenClawReviewIdentityTests {
    @Test func movingValuesBetweenLiteralKeysObjectsAndArrays() async throws {
        let client = FakeOpenClawNativeClient()
        let model = OpenClawConfigModel(client: client, account: client.account)
        let examples = [
            (#"{"a":{"0.b":1}}"#, #"{"a":[{"b":1}]}"#, #"a["0.b"]"#, "a[0].b"),
            (#"{"a":{"0":{"b":1}}}"#, #"{"a":[{"b":1}]}"#, #"a["0"].b"#, "a[0].b"),
            (#"{"a.b":1}"#, #"{"a":{"b":1}}"#, #"["a.b"]"#, "a.b"),
            (#"{"a[0].b":1}"#, #"{"a":[{"b":1}]}"#, #"["a[0].b"]"#, "a[0].b"),
            (#"{"":{"":1}}"#, #"{"":1}"#, #"[""][""]"#, #"[""]"#),
            (#"{"(root)":1}"#, "1", #"["(root)"]"#, "(root)"),
            (#"{"a\"b":1}"#, #"{"a":{"":1}}"#, #"["a\"b"]"#, #"a[""]"#)
        ]
        for (old, new, before, after) in examples {
            model.originalText = old
            model.rawText = new
            let changes = try #require(model.pendingChanges)
            #expect(changes.count == 2)
            #expect(Set(changes.map(\.id)).count == 2)
            #expect(changes.contains { $0.path == before && $0.old == "1" && $0.new == nil })
            #expect(changes.contains { $0.path == after && $0.old == nil && $0.new == "1" })
            let flat = await OpenClawEditorCompute.flattenJSON5Async(old)
            let comparison = await OpenClawEditorCompute.diffJSON5Async(originalFlattened: flat, rawText: new)
            #expect(comparison == changes)
            model.originalText = new
            model.rawText = old
            let reverse = try #require(model.pendingChanges)
            #expect(reverse.map(\.id) == changes.map(\.id))
            #expect(reverse.map(\.old) == changes.map(\.new))
            #expect(reverse.map(\.new) == changes.map(\.old))
        }
    }

    @Test func arrayChangesAndEmptyContainersKeepTheirPaths() throws {
        let client = FakeOpenClawNativeClient()
        let model = OpenClawConfigModel(client: client, account: client.account)
        model.originalText = #"{a:[{b:1}], "a[0].b":1, empty:{}}"#
        model.rawText = #"{a:[{b:2}], "a[0].b":2, empty:[]}"#
        let changes = try #require(model.pendingChanges)
        #expect(Set(changes.map(\.id)).count == 3)
        #expect(changes.map(\.path) == [#"["a[0].b"]"#, "a[0].b", "empty"])
        #expect(changes.last?.old == "{}")
        #expect(changes.last?.new == "[]")
        model.rawText = "// formatting\n" + model.originalText
        #expect(model.pendingChanges?.isEmpty == true)
    }

    @Test func reviewPreservesLineEndingsAndSendsTheUntouchedJSON5Draft() async throws {
        let client = FakeOpenClawNativeClient()
        client.on("config.get") { _, _ in
            ["raw": "{label:'old'}", "exists": true, "valid": true, "hash": "demo", "sourceConfig": .object([:])]
        }
        client.on("config.schema") { _, _ in ["schema": .object([:])] }
        client.on("config.set") { _, _ in ["hash": "updated"] }
        let model = OpenClawConfigModel(client: client, account: client.account)
        await model.load()
        for (escaped, expected) in [(#"\r"#, "\r"), (#"\n"#, "\n"), (#"\r\n"#, "\r\n")] {
            let draft = #"{label:"\#(escaped)"} // preserve this comment"#
            model.rawText = draft
            let rows = try #require(model.pendingChanges)
            #expect(rows.count == 1)
            let preview = try #require(rows.first?.new)
            let decoded = try JSONDecoder().decode(String.self, from: Data(preview.utf8))
            #expect(Array(decoded.utf8) == Array(expected.utf8))
            await model.saveRaw(apply: false)
            let sent = try #require(client.recordedCalls.last(where: { $0.method == "config.set" }))
            #expect(sent.params["raw"]?.string == draft)
        }
        #expect(client.recordedCalls.filter { $0.method == "config.set" }.count == 3)
    }
}
