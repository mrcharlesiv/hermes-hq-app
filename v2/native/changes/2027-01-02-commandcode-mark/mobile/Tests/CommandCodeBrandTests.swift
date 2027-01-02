import Testing
@testable import HermesHQNative

@Suite struct CommandCodeBrandTests {
    @Test(arguments: ["commandcode", "commandcode-chat", "commandcode-anthropic",
                      "commandcode-claude", "commandcode-oauth", "commandcode-alpha"])
    func commandCodeUsesTheSameMarkAcrossConnections(_ provider: String) {
        #expect(ProviderBrand.resolve(provider: provider) == .commandcode)
    }
}
