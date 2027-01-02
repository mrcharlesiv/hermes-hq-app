import Testing
@testable import HermesHQNative

@Suite("Messaging setup drafts")
struct HQMessagingDraftTests {
    private var filled: HQMessagingDraft {
        var draft = HQMessagingDraft()
        draft.fields = ["senders": " U111 ", "room": "", "clientId": "12.34", "redirect": "https://install.example.com/done",
                        "callback": "https://install.example.com/done?code=fictional", "clientSecret": "fictional-client",
                        "appToken": "xapp-fictional", "token": "xoxb-fictional"]
        draft.oauth = true
        draft.installed = true
        return draft
    }
    private func refusal(_ data: JSONValue?) -> RPCError { RPCError(code: -32602, message: "Check it", data: data) }

    @Test func switchingTheMethodKeepsEveryFieldAndSendsOnlyItsOwn() {
        var draft = filled
        #expect(Set(draft.params("enable", service: "slack").keys) == ["senders", "room", "callback", "clientSecret", "appToken"])
        draft.oauth = false
        let params = draft.params("enable", service: "slack")
        #expect(Set(params.keys) == ["senders", "room", "token", "appToken"])
        #expect(params["senders"]?.string == "U111")
        draft.oauth = true
        #expect(draft.installed)
        #expect(draft.fields["appToken"] == "xapp-fictional")
        #expect(Set(draft.params("install", service: "slack").keys) == ["senders", "room", "clientId", "redirect"])
        #expect(draft.params("remove", service: "slack").isEmpty)
    }

    @Test func aSignInThatStillWorksKeepsWhatWasTyped() {
        var draft = filled
        draft.enableFailed(refusal(["signInValid": true]))
        #expect(draft.installed)
        #expect(draft.fields["callback"] != nil)
        #expect(draft.fields["clientSecret"] == "fictional-client")
        // Nothing left this device, so nothing was used up.
        draft.enableFailed(HQMacProblem(words: "No passcode"))
        #expect(draft.installed)
    }

    /// An older HQ says nothing about it.
    @Test(arguments: [true, false]) func aUsedSignInDropsOnlyItsOwnCredentials(saysSo: Bool) {
        let data: JSONValue? = saysSo ? ["signInValid": false] : nil
        var draft = filled
        draft.enableFailed(refusal(data))
        #expect(!draft.installed)
        #expect(draft.signInAgain)
        #expect(draft.fields["callback"] == nil)
        #expect(draft.fields["clientSecret"] == nil)
        #expect(draft.fields["appToken"] == "xapp-fictional")
        #expect(draft.fields["clientId"] == "12.34")
        #expect(draft.trimmed("senders") == "U111")
        draft.opened()
        #expect(draft.installed && !draft.signInAgain)
        #expect(!draft.ready && filled.ready)
    }

    @Test func onlySomethingTypedIsWorthAsking() {
        var draft = HQMessagingDraft()
        draft.oauth = true
        draft.fields["senders"] = ""
        #expect(!draft.changed)
        draft.fields["token"] = "xoxb-fictional"
        #expect(draft.changed)
        #expect(filled.changed)
    }
}
