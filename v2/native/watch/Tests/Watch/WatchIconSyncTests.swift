import Foundation
import Testing
@testable import HermesHQNative

// #1149 v8: the icon the iPhone wears goes to the watch in the handoff, so the complication can wear it too.

struct WatchIconSyncTests {
    @Test func theHandoffCarriesTheIconWithOrWithoutAGateway() throws {
        #expect(WatchSync.handoff(saved: nil, roster: nil, icon: "AppIcon-Robot").icon == "AppIcon-Robot")
        let saved = SavedAccounts()
        let handoff = WatchSync.handoff(saved: saved, roster: nil, icon: "AppIcon-Matrix-Dark")
        #expect(handoff.icon == "AppIcon-Matrix-Dark")
        #expect(WatchHandoff.decode(try handoff.encoded())?.icon == "AppIcon-Matrix-Dark")
        #expect(WatchSync.handoff(saved: saved, roster: nil).icon == nil)    // not said: the watch keeps what it had
    }

    @Test func theComplicationsIconsAreTheAppsIcons() {
        #expect(WatchIcon.ids == AppIconChoice.all.map(\.id))
        #expect(WatchIcon.primary == AppIconChoice.primary)
    }

    @Test func everyIconInEveryLookIsNamedToTheWatchAsItsOwn() {
        for choice in AppIconChoice.all {
            for look in AppIconLook.allCases {
                let sent = choice.alternateName(look) ?? choice.id
                let parsed = WatchIcon.parse(sent)
                #expect(parsed.id == choice.id, "\(sent)")
                #expect(parsed.look == (look == .light ? .light : look == .dark ? .dark : .automatic), "\(sent)")
                // The name the iPhone itself reads back is the one it sent.
                #expect(AppIconChoice.worn(named: choice.alternateName(look)).choice.id == choice.id)
            }
        }
    }
}
