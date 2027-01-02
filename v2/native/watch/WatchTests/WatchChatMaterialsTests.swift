import SwiftUI
import Testing
@testable import HermesWatch

@Suite("Chat materials: plain repeated rows, glass fixed controls")
struct WatchChatMaterialsTests {
    @Test @MainActor func aChatsRowsArePlainAndItsControlsAndWaitingCardsAreGlass() {
        let chat = EnvironmentValues().watchChatMaterials
        #expect(!chat.usesGlass(.row))
        #expect(chat.usesGlass(.control))
        #expect(chat.usesGlass(.pendingRequest))
    }

    @Test @MainActor func screenshotSampleIncludesAllFourRowKinds() {
        let store = WatchStore.launch(arguments: ["-WatchDemoScreen", "question", "-WatchBubbleSample"])
        let rows = store.messages(in: "scout")
        #expect(rows.count == 4)
        #expect(rows[0].isUser && !rows[1].isUser)
        #expect(rows[2].note && rows[3].question != nil)
    }
}
