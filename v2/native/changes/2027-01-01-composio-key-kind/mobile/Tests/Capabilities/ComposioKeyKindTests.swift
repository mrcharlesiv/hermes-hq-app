import Foundation
import Testing
@testable import HermesHQNative

@MainActor
struct ComposioKeyKindTests {
    @Test func otherKindsOfKeyNameTheOneHQNeeds() {
        for key in ["ck_example_only", "uak_example_only", "oak_example_only"] {
            #expect(ComposioKeychain.refusal(key) == ComposioKeychain.projectKeyHelp)
        }
        #expect(ComposioKeychain.refusal("ak_example_only") == nil)
        #expect(ComposioKeychain.refusal("EXAMPLE_ONLY_ck_") == nil, "only the start says what kind it is")
        #expect(ComposioKeychain.refusal("ak example") == "That doesn’t look like a Composio key.")
    }

    @Test func setupExplainsTheWrongKeyAndKeepsTheSavedOne() async throws {
        let keys = ComposioKeychain(service: "tests.composio.kind.\(UUID().uuidString)")
        defer { keys.clear() }
        try keys.save("ak_example_saved")
        let model = ComposioModel(services: TabRecordingServices(), keys: keys)
        await model.runSetUp(typed: "  ck_example_only\n")
        #expect(model.setupNotice?.title == "Key Not Accepted")
        #expect(model.setupNotice?.message == ComposioKeychain.projectKeyHelp)
        #expect(model.settingUp == false)
        #expect(keys.read() == "ak_example_saved")
    }
}
