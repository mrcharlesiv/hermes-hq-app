import Foundation
import Security
import Testing
@testable import HermesWatch

// The watch's Keychain item for the iPhone's handoff (#1149): kept on this watch only, and an item saved before that
// rule is still read and moved under it. A Keychain service of the test's own, made-up data.

@Suite("The handoff's Keychain item stays on this watch") struct WatchVaultTests {
    private let handoff = WatchHandoff(current: "a", accounts: [
        WatchAccount(id: "a", label: "Studio", url: "https://studio.example.com", bearer: "access-a",
                     bots: [WatchRosterBot(profile: "otto", name: "Otto", session: "20260101_090000_aa0001", unread: false)])
    ])

    private func vault() -> WatchVault { WatchVault(service: "ai.hermes.hqnative.watch.handoff.test-\(UUID().uuidString)") }

    private func query(_ vault: WatchVault) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: vault.service, kSecAttrAccount as String: vault.account]
    }

    @Test func aSavedHandoffIsKeptOnThisWatchOnly() {
        let vault = vault()
        defer { vault.clear() }
        #expect(vault.load() == nil && vault.protection == nil)
        #expect(vault.save(handoff))
        #expect(vault.protection == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect(vault.load() == handoff)
    }

    @Test func anItemSavedUnderTheOlderRuleIsReadAndMovedUnderTheNewOne() throws {
        let vault = vault()
        defer { vault.clear() }
        let older = query(vault).merging([kSecValueData as String: try handoff.encoded(),
                                          kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]) { _, new in new }
        #expect(SecItemAdd(older as CFDictionary, nil) == errSecSuccess)
        #expect(vault.protection == kSecAttrAccessibleAfterFirstUnlock as String)
        #expect(vault.load() == handoff)                                   // read as it is
        #expect(vault.protection == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect(vault.load() == handoff)                                   // and still there after the move
    }

    @Test func aNewHandoffOverAnOlderItemMovesItToo() throws {
        let vault = vault()
        defer { vault.clear() }
        let older = query(vault).merging([kSecValueData as String: Data("{}".utf8),
                                          kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]) { _, new in new }
        #expect(SecItemAdd(older as CFDictionary, nil) == errSecSuccess)
        #expect(vault.save(handoff))
        #expect(vault.protection == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect(vault.load() == handoff)
    }

    @Test func unreadAccountsDoNotEraseThePreviouslySavedHandoff() {
        let vault = vault()
        defer { vault.clear() }
        #expect(vault.save(handoff))
        var unread = WatchHandoff(current: nil, accounts: [])
        unread.accountsUnread = true
        #expect(vault.save(unread))
        #expect(vault.load() == handoff)
    }

    @Test @MainActor func theConsumerKeepsVaultFacesAndChatsForUnreadAccountsButClearsOnRealSignOut() throws {
        let vault = vault()
        defer { vault.clear() }
        let link = WatchLink(vault: vault)
        var pruned: [WatchHandoff] = [], applied: [WatchHandoff] = []
        link.pruneFiles = { pruned.append($0) }
        link.onHandoff = { applied.append($0) }
        link.take(try handoff.encoded())
        var unread = WatchHandoff(current: nil, accounts: [])
        unread.accountsUnread = true
        link.take(try unread.encoded())
        #expect(vault.load() == handoff)
        #expect(pruned == [handoff] && applied == [handoff])
        let signedOut = WatchHandoff(current: nil, accounts: [])
        link.take(try signedOut.encoded())
        #expect(vault.load() == nil)
        #expect(pruned == [handoff, signedOut] && applied == [handoff, signedOut])
    }

    @Test @MainActor func aHandoffAlreadyOnDiskStillAppliesOnceToTheRunningConsumer() throws {
        let vault = vault()
        defer { vault.clear() }
        #expect(vault.save(handoff))
        let link = WatchLink(vault: vault)
        var applied: [WatchHandoff] = []
        link.pruneFiles = { _ in }
        link.onHandoff = { applied.append($0) }
        link.take(try handoff.encoded())
        link.take(try handoff.encoded())
        #expect(applied == [handoff])
    }

    @Test func anEmptyHandoffDeletesTheItem() {
        let vault = vault()
        #expect(vault.save(handoff))
        #expect(vault.save(WatchHandoff(current: nil, accounts: [])))
        #expect(vault.load() == nil && vault.protection == nil)
    }
}
