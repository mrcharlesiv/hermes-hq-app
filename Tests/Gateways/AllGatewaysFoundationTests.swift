// [all-gateways] Milestone 1 foundation tests: scoped identity keys, gateway ordering/disambiguation,
// optional toggle preferences, and multi-account isolation in BotFaces and BotMoods.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite(.serialized)
struct AllGatewaysFoundationTests {
    private let folder = BotsTest.tempDirectory()

    private static let accountA = GatewayAccount(
        id: "https://mac.example.com|user-a",
        baseURL: URL(string: "https://mac.example.com")!,
        kind: .password,
        username: "user-a",
        label: "Mac Studio"
    )

    private static let accountB = GatewayAccount(
        id: "https://cloud.example.com|user-b",
        baseURL: URL(string: "https://cloud.example.com")!,
        kind: .nous,
        username: "user-b",
        label: "Cloud"
    )

    private func loadedPhotoStore(_ avatars: [String: String], account: GatewayAccount) async -> BotPhotoStore {
        let gateway = PhotoGateway(account: account, avatars: avatars)
        let store = BotPhotoStore(client: gateway.client, account: account, cacheDirectory: folder, timing: .fast)
        store.start()
        let names = avatars.keys.sorted()
        store.rowsArrived(names.map { PhotoGateway.profile($0) }, order: names, issuedAt: Date())
        await BotsTest.waitUntil(.seconds(5)) { store.isIdle }
        BotPhotoDisk.shared.flush()
        return store
    }

    /// The decoded photo, waiting for the off-main decode when the first-paint budget did not cover it.
    private func settledPhoto(_ faces: BotFaces, _ profile: String, _ accountId: String) async -> UIImage? {
        _ = faces.photo(for: profile, accountId: accountId)
        await BotsTest.waitUntil(.seconds(5)) { faces.photo(for: profile, accountId: accountId) != nil }
        return faces.photo(for: profile, accountId: accountId)
    }

    private func centerPixel(_ image: UIImage) -> PhotoTest.RGBA? {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        guard let c = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = c.data else { return nil }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let x = w / 2, y = h / 2
        let p = data.assumingMemoryBound(to: UInt8.self) + (y * w + x) * 4
        return PhotoTest.RGBA(r: Int(p[0]), g: Int(p[1]), b: Int(p[2]), a: Int(p[3]))
    }

    // MARK: - Scoped keys

    @Test func scopedKeysRoundTripAndStayDisjoint() {
        let bot = ScopedBotKey(accountId: "gw-a", profile: "default")
        #expect(ScopedBotKey(wireKey: bot.wireKey) == bot)
        #expect(ScopedBotKey(wireKey: "plain") == nil)
        #expect(ScopedBotKey(wireKey: "\u{1F}default") == nil)
        #expect(ScopedBotKey(wireKey: "gw-a\u{1F}") == nil)

        let room = ScopedRoomKey(accountId: "gw-a", roomId: "team-1")
        #expect(ScopedRoomKey(wireKey: room.wireKey) == room)
        #expect(ScopedRoomKey(wireKey: bot.wireKey) == nil)

        let session = ScopedSessionKey(accountId: "gw-a", sessionId: "sess-42")
        #expect(ScopedSessionKey(wireKey: session.wireKey) == session)
        #expect(ScopedSessionKey(wireKey: room.wireKey) == nil)
    }

    // MARK: - Disambiguation and ordering

    @Test func disambiguationLabelQualifiesOnlyWithMultipleGateways() {
        #expect(GatewayDisambiguation.label(name: "Otto", gateway: "Mac Studio", multipleGateways: true) == "Otto · Mac Studio")
        #expect(GatewayDisambiguation.label(name: "Otto", gateway: "Mac Studio", multipleGateways: false) == "Otto")
        #expect(GatewayDisambiguation.label(name: "Otto", gateway: "  ", multipleGateways: true) == "Otto")
        #expect(GatewayDisambiguation.label(name: "Otto", gateway: nil, multipleGateways: true) == "Otto")
    }

    @Test func gatewayOrderPreservesSavedOrderAndHiddenSlots() {
        #expect(GatewayDisambiguation.mergedOrder(saved: ["b", "a"], current: ["a", "b", "c"]) == ["b", "a", "c"])
        #expect(GatewayDisambiguation.mergedOrder(saved: ["b", "gone", "a"], current: ["a", "b"]) == ["b", "a"])

        // Move visible gateway "c" up above "a" while keeping non-visible "hidden" in place.
        let movedUp = GatewayDisambiguation.reordered(saved: ["a", "hidden", "c"], visible: ["a", "c"], moving: "c", by: -1)
        #expect(movedUp == ["c", "hidden", "a"])

        // Drag "a" onto "c" across 3 visible gateways.
        let dragged = GatewayDisambiguation.reordered(saved: ["a", "b", "c"], visible: ["a", "b", "c"], moving: "a", to: "c")
        #expect(dragged == ["b", "c", "a"])
    }

    // MARK: - Preferences

    @Test func allGatewaysModeDefaultsOffAndRequiresMultipleGateways() {
        UserDefaults.standard.removeObject(forKey: AllGatewaysMode.key)
        defer { UserDefaults.standard.removeObject(forKey: AllGatewaysMode.key) }

        #expect(!AllGatewaysMode.isOn)
        #expect(!AllGatewaysMode.effective(accountCount: 2))

        var notified = 0
        let token = NotificationCenter.default.addObserver(forName: AllGatewaysMode.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { notified += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        AllGatewaysMode.isOn = true
        #expect(AllGatewaysMode.isOn)
        #expect(!AllGatewaysMode.effective(accountCount: 1))
        #expect(AllGatewaysMode.effective(accountCount: 2))
        #expect(notified == 1)

        // Setting the same value does not double-notify.
        AllGatewaysMode.isOn = true
        #expect(notified == 1)
    }

    @Test func gatewayGroupPrefsPersistOrderCollapseAndPrune() {
        UserDefaults.standard.removeObject(forKey: GatewayGroupPrefs.orderKey)
        UserDefaults.standard.removeObject(forKey: GatewayGroupPrefs.collapsedKey)
        defer {
            UserDefaults.standard.removeObject(forKey: GatewayGroupPrefs.orderKey)
            UserDefaults.standard.removeObject(forKey: GatewayGroupPrefs.collapsedKey)
        }

        GatewayGroupPrefs.order = ["b", "a"]
        #expect(GatewayGroupPrefs.ordered(["a", "b", "c"], id: { $0 }) == ["b", "a", "c"])

        GatewayGroupPrefs.toggleCollapsed("a")
        #expect(GatewayGroupPrefs.isCollapsed("a"))
        GatewayGroupPrefs.toggleCollapsed("a")
        #expect(!GatewayGroupPrefs.isCollapsed("a"))

        GatewayGroupPrefs.setCollapsed("b", true)
        GatewayGroupPrefs.prune(keeping: ["a"])
        #expect(GatewayGroupPrefs.order == ["a"])
        #expect(!GatewayGroupPrefs.isCollapsed("b"))
    }

    // MARK: - Multi-account BotFaces

    @Test func botFacesIsolatesSameProfileNameAcrossGateways() async {
        let storeA = await loadedPhotoStore(["default": PhotoTest.photoA], account: Self.accountA)
        let storeB = await loadedPhotoStore(["default": PhotoTest.photoB], account: Self.accountB)
        defer { storeA.stop(); storeB.stop() }

        let faces = BotFaces()
        faces.use(storeA)
        faces.registerSecondary(storeB)

        #expect(faces.primaryAccountId == Self.accountA.id)
        #expect(faces.hasStore(for: Self.accountA.id))
        #expect(faces.hasStore(for: Self.accountB.id))

        let primaryDefault = faces.photo(for: "default")
        let explicitA = faces.photo(for: "default", accountId: Self.accountA.id)
        let explicitB = faces.photo(for: "default", accountId: Self.accountB.id)

        #expect(primaryDefault != nil)
        #expect(explicitA === primaryDefault)
        #expect(explicitB != nil)
        #expect(explicitA !== explicitB)

        // Photo A is red, Photo B is blue: confirm zero cross-account leakage.
        let rgbA = primaryDefault.flatMap { centerPixel($0) }
        let rgbB = explicitB.flatMap { centerPixel($0) }
        #expect((rgbA?.r ?? 0) > 200 && (rgbA?.b ?? 255) < 50)
        #expect((rgbB?.b ?? 0) > 200 && (rgbB?.r ?? 255) < 50)

        // Promoting secondary B to primary keeps its decoded image immediately.
        faces.use(storeB)
        #expect(faces.primaryAccountId == Self.accountB.id)
        #expect(faces.photo(for: "default") === explicitB)
        #expect(faces.photo(for: "default", accountId: Self.accountA.id) == nil)

        // Clearing primary drops everything cleanly.
        faces.use(nil)
        #expect(faces.photo(for: "default") == nil)
        #expect(!faces.hasStore(for: Self.accountB.id))
    }

    /// Focusing another gateway (opening a chat on it in All Gateways) demotes the old primary into the pool and promotes
    /// the new one, in the order `AppModel.activatePromoted` does it: `demotePrimary()` first, then the new primary is
    /// set. The old primary's bots must keep their own pictures, both ways.
    @Test func botFacesKeepsDemotedPrimaryPicturesWhenAnotherGatewayIsFocused() async {
        let storeA = await loadedPhotoStore(["otto": PhotoTest.photoA], account: Self.accountA)
        let storeB = await loadedPhotoStore(["ivy": PhotoTest.photoB], account: Self.accountB)
        defer { storeA.stop(); storeB.stop() }

        let faces = BotFaces()
        faces.use(storeA)
        faces.registerSecondary(storeB)
        let before = await settledPhoto(faces, "otto", Self.accountA.id)
        #expect(before != nil)
        _ = await settledPhoto(faces, "ivy", Self.accountB.id)

        // Focus B: A is demoted into the pool, B becomes primary.
        faces.demotePrimary()
        faces.use(storeB)
        #expect(faces.primaryAccountId == Self.accountB.id)
        #expect(faces.hasStore(for: Self.accountA.id))
        #expect(faces.showsPhoto("otto", accountId: Self.accountA.id))
        #expect(faces.photo(for: "otto", accountId: Self.accountA.id) === before)
        #expect(faces.photo(for: "ivy", accountId: Self.accountB.id) != nil)

        // Focus A again: B is demoted, A is promoted back; neither loses its pictures.
        faces.demotePrimary()
        faces.use(storeA)
        #expect(faces.primaryAccountId == Self.accountA.id)
        #expect(faces.photo(for: "otto", accountId: Self.accountA.id) === before)
        #expect(faces.photo(for: "ivy", accountId: Self.accountB.id) != nil)

        // Dropping the pool still leaves the primary alone.
        faces.clearSecondaryStores()
        #expect(faces.photo(for: "otto", accountId: Self.accountA.id) != nil)
        #expect(!faces.hasStore(for: Self.accountB.id))
    }

    /// Without `demotePrimary()` the old behaviour stays: `use(_:)` detaches the old primary (sign-out, a plain switch).
    @Test func botFacesDropsThePrimaryItReplacesUnlessItWasDemoted() async {
        let storeA = await loadedPhotoStore(["otto": PhotoTest.photoA], account: Self.accountA)
        let storeB = await loadedPhotoStore(["ivy": PhotoTest.photoB], account: Self.accountB)
        defer { storeA.stop(); storeB.stop() }

        let faces = BotFaces()
        faces.use(storeA)
        faces.use(storeB)
        #expect(!faces.hasStore(for: Self.accountA.id))
        #expect(faces.photo(for: "otto", accountId: Self.accountA.id) == nil)
        #expect(faces.photo(for: "ivy", accountId: Self.accountB.id) != nil)
    }

    /// The demoted gateway is removed from the pool (deleted, signed out): its pictures go, the new primary's stay.
    @Test func botFacesUnregisterSecondaryDropsTheDemotedGateway() async {
        let storeA = await loadedPhotoStore(["otto": PhotoTest.photoA], account: Self.accountA)
        let storeB = await loadedPhotoStore(["ivy": PhotoTest.photoB], account: Self.accountB)
        defer { storeA.stop(); storeB.stop() }

        let faces = BotFaces()
        faces.use(storeA)
        faces.registerSecondary(storeB)
        faces.demotePrimary()
        faces.use(storeB)
        #expect(faces.hasStore(for: Self.accountA.id))

        faces.unregisterSecondary(accountId: Self.accountA.id)
        #expect(!faces.hasStore(for: Self.accountA.id))
        #expect(faces.photo(for: "otto", accountId: Self.accountA.id) == nil)
        #expect(storeA.onChange == nil)
        #expect(faces.primaryAccountId == Self.accountB.id)
        #expect(faces.photo(for: "ivy") != nil)
    }

    /// The demoted store stays hooked up: when one of its bots' pictures changes, the faces are told and draw the new one.
    @Test func botFacesDemotedStoreStillUpdatesItsFaces() async {
        let gatewayA = PhotoGateway(account: Self.accountA, avatars: ["otto": PhotoTest.photoA])
        let storeA = BotPhotoStore(client: gatewayA.client, account: Self.accountA, cacheDirectory: folder, timing: .fast)
        storeA.start()
        storeA.rowsArrived([PhotoGateway.profile("otto")], order: ["otto"], issuedAt: Date())
        await BotsTest.waitUntil(.seconds(5)) { storeA.isIdle }
        let storeB = await loadedPhotoStore(["ivy": PhotoTest.photoB], account: Self.accountB)
        defer { storeA.stop(); storeB.stop() }

        let faces = BotFaces()
        faces.use(storeA)
        faces.registerSecondary(storeB)
        let before = await settledPhoto(faces, "otto", Self.accountA.id)
        #expect(before != nil)
        faces.demotePrimary()
        faces.use(storeB)
        #expect(storeA.onChange != nil)

        // The bot's picture changes on its gateway; the demoted store hears the new roster.
        gatewayA.set("otto", PhotoTest.photoB)
        let version = faces.version
        storeA.rowsArrived([PhotoGateway.profile("otto", bots: 2)], order: ["otto"], issuedAt: Date())
        await BotsTest.waitUntil(.seconds(5)) { storeA.isIdle }
        await BotsTest.waitUntil(.seconds(5)) {
            faces.photo(for: "otto", accountId: Self.accountA.id).flatMap { self.centerPixel($0) }.map { $0.b > 200 && $0.r < 50 } ?? false
        }
        #expect(faces.version != version)
        let after = faces.photo(for: "otto", accountId: Self.accountA.id)
        #expect(after !== before)
        #expect((after.flatMap { centerPixel($0) }?.b ?? 0) > 200)
    }

    @Test func botFacesUnregisterSecondaryLeavesPrimaryUntouched() async {
        let storeA = await loadedPhotoStore(["otto": PhotoTest.photoA], account: Self.accountA)
        let storeB = await loadedPhotoStore(["otto": PhotoTest.photoB], account: Self.accountB)
        defer { storeA.stop(); storeB.stop() }

        let faces = BotFaces()
        faces.use(storeA)
        faces.registerSecondary(storeB)
        #expect(faces.photo(for: "otto", accountId: Self.accountB.id) != nil)

        faces.unregisterSecondary(accountId: Self.accountB.id)
        #expect(faces.photo(for: "otto", accountId: Self.accountB.id) == nil)
        #expect(faces.photo(for: "otto", accountId: Self.accountA.id) != nil)
    }

    // MARK: - Multi-account BotMoods

    @Test func botMoodsIsolatesPrimaryAndSecondaryAccounts() {
        let moods = BotMoods()
        moods.usesTimers = false
        moods.primaryAccountId = Self.accountA.id

        // Primary account accepts both nil and explicit primaryAccountId interchangeably.
        moods.started("default")
        #expect(moods.mood(for: "default") == .thinking)
        #expect(moods.mood(for: "default", accountId: Self.accountA.id) == .thinking)

        // Secondary account keeps its own independent mood for the same "default" profile.
        #expect(moods.mood(for: "default", accountId: Self.accountB.id) == nil)
        moods.setAsking("default", true, accountId: Self.accountB.id)
        #expect(moods.mood(for: "default", accountId: Self.accountB.id) == .asking)
        #expect(moods.mood(for: "default", accountId: Self.accountA.id) == .thinking)

        // Resetting secondary B clears only B, leaving primary A intact.
        moods.reset(accountId: Self.accountB.id)
        #expect(moods.mood(for: "default", accountId: Self.accountB.id) == nil)
        #expect(moods.mood(for: "default") == .thinking)
    }

    /// The primary changes: the leaving primary's moods go (its bare keys), the new primary starts with none, so its
    /// "default" bot never inherits the other gateway's mood, and a third pooled gateway keeps its own.
    @Test func botMoodsSwitchPrimaryClearsBothSidesAndKeepsThePool() {
        let accountC = "https://third.example.com|user-c"
        let moods = BotMoods()
        moods.usesTimers = false
        moods.switchPrimary(to: Self.accountA.id)
        #expect(moods.primaryAccountId == Self.accountA.id)

        moods.started("default")                                              // A's, bare key
        moods.setAsking("default", true, accountId: Self.accountB.id)         // B's, scoped key
        moods.setAsking("default", true, accountId: accountC)                 // C's, scoped key
        #expect(moods.mood(for: "default", accountId: Self.accountA.id) == .thinking)

        moods.switchPrimary(to: Self.accountB.id)
        #expect(moods.primaryAccountId == Self.accountB.id)
        #expect(moods.mood(for: "default") == nil)                                       // B does not inherit A's
        #expect(moods.mood(for: "default", accountId: Self.accountB.id) == nil)
        #expect(moods.mood(for: "default", accountId: Self.accountA.id) == nil)          // nothing of A's left behind
        #expect(moods.mood(for: "default", accountId: accountC) == .asking)               // the pool is untouched

        // And back: A starts clean, B's bare moods go.
        moods.started("default")
        moods.switchPrimary(to: Self.accountA.id)
        #expect(moods.mood(for: "default") == nil)
        #expect(moods.mood(for: "default", accountId: Self.accountB.id) == nil)
        #expect(moods.mood(for: "default", accountId: accountC) == .asking)

        moods.switchPrimary(to: nil)
        #expect(moods.primaryAccountId == nil)
        #expect(moods.mood(for: "default", accountId: accountC) == .asking)
    }

    // MARK: - Focus moving between gateways, through the real AppModel and pool

    /// Three saved gateways with a session each, as the pool's reconcile reads them, and an app model on them.
    private struct SavedGateways {
        let vault: AccountVault
        let model: AppModel
        let a: GatewayAccount, b: GatewayAccount, c: GatewayAccount
    }

    private func savedGateways(faces: BotFaces, moods: BotMoods) throws -> SavedGateways {
        let vault = AccountVault(service: "hqn.tests.faces.\(UUID().uuidString)", signedOutKey: "hqn.tests.faces.out.\(UUID().uuidString)")
        let store = AccountStore(vault: vault)
        func saved(_ host: String, _ user: String) throws -> GatewayAccount {
            let stored = StoredAccount(url: "https://\(host).example.com", username: user,
                                       cookies: [SavedCookie(name: "s", value: "1", domain: "\(host).example.com")])
            try store.save(stored)
            return try #require(stored.gatewayAccount)
        }
        let a = try saved("mac", "user-a"), b = try saved("cloud", "user-b"), c = try saved("third", "user-c")
        let model = AppModel(signIn: SignInService(store: store))
        model.faces = faces
        model.moods = moods
        AllGatewaysMode.isOn = true
        return SavedGateways(vault: vault, model: model, a: a, b: b, c: c)
    }

    /// A stand-in gateway that answers the roster too, so a bot store that refreshes (activation does) keeps its bots.
    private func rosterGateway(_ avatars: [String: String], account: GatewayAccount) -> PhotoGateway {
        let gateway = PhotoGateway(account: account, avatars: avatars)
        let names = avatars.keys.sorted()
        gateway.client.on("profiles.list") { _ in BotsTest.profilesResult(names.map { PhotoGateway.row($0) }) }
        return gateway
    }

    private func warmRuntime(_ avatars: [String: String], account: GatewayAccount) async -> GatewayRuntimeTransfer {
        let gateway = rosterGateway(avatars, account: account)
        let bots = BotStore(client: gateway.client, account: account, cacheDirectory: folder, timing: .fast, photoTiming: .fast,
                            autoStart: false)
        bots.photos.start()
        let names = avatars.keys.sorted()
        bots.photos.rowsArrived(names.map { PhotoGateway.profile($0) }, order: names, issuedAt: Date())
        await BotsTest.waitUntil(.seconds(5)) { bots.photos.isIdle }
        BotPhotoDisk.shared.flush()
        return GatewayRuntimeTransfer(account: account, client: gateway.client, botStore: bots, liveStatus: nil)
    }

    /// Opening a chat on a warm pooled gateway: `adoptDemotedPrimary`, `demotePrimary`, then `activate(promoted:)`, with
    /// the face and mood stores handed in. The demoted gateway keeps its pictures and the promoted one has its own.
    @Test func focusingAWarmPooledGatewayKeepsEveryGatewaysPictures() async throws {
        defer { UserDefaults.standard.removeObject(forKey: AllGatewaysMode.key) }
        let faces = BotFaces(), moods = BotMoods()
        moods.usesTimers = false
        let g = try savedGateways(faces: faces, moods: moods)
        defer { g.model.gatewayPool.tearDownAll(); g.vault.removeAll() }

        let runtimeB = await warmRuntime(["ivy": PhotoTest.photoB], account: g.b)
        let runtimeA = await warmRuntime(["otto": PhotoTest.photoA], account: g.a)
        // B is primary first, then A takes the focus and B drops into the pool.
        g.model.activate(g.b, promoted: runtimeB)
        g.model.activatePromoted(g.a, transfer: runtimeA)
        #expect(faces.primaryAccountId == g.a.id)
        #expect(faces.hasStore(for: g.b.id))
        let ivy = await settledPhoto(faces, "ivy", g.b.id)
        let otto = await settledPhoto(faces, "otto", g.a.id)
        #expect(ivy != nil && otto != nil)

        // Now B is focused again: its warm runtime comes out of the pool, A drops in.
        let back = try #require(g.model.gatewayPool.takeForPromotion(accountId: g.b.id))
        g.model.activatePromoted(g.b, transfer: back)
        #expect(faces.primaryAccountId == g.b.id)
        #expect(faces.hasStore(for: g.a.id))
        #expect(faces.showsPhoto("otto", accountId: g.a.id))
        #expect(faces.photo(for: "otto", accountId: g.a.id) === otto)
        #expect(faces.photo(for: "ivy") != nil)
        #expect(faces.photo(for: "ivy", accountId: g.b.id) != nil)
    }

    /// The target gateway is not live in the pool (nil transfer): `activate` builds it new. The demoted gateway and every
    /// other pooled gateway keep their pictures and moods; the new primary's "default" inherits nothing.
    @Test func focusingAGatewayThatIsNotInThePoolKeepsThePoolsPicturesAndMoods() async throws {
        defer { UserDefaults.standard.removeObject(forKey: AllGatewaysMode.key) }
        let faces = BotFaces(), moods = BotMoods()
        moods.usesTimers = false
        let g = try savedGateways(faces: faces, moods: moods)
        defer { g.model.signIn.debugClientFactory = nil; g.model.gatewayPool.tearDownAll(); g.vault.removeAll() }

        let runtimeA = await warmRuntime(["otto": PhotoTest.photoA, "default": PhotoTest.photoA], account: g.a)
        let runtimeC = await warmRuntime(["wren": PhotoTest.photoB], account: g.c)
        let gatewayB = rosterGateway(["ivy": PhotoTest.photoB], account: g.b)
        let idB = g.b.id
        g.model.signIn.debugClientFactory = { account in account.id == idB ? gatewayB.client : nil }

        g.model.activate(g.a, promoted: runtimeA)
        g.model.gatewayPool.adoptDemotedPrimary(runtimeC)          // C is a warm pooled gateway
        #expect(faces.hasStore(for: g.c.id))
        moods.started("default")                                   // A's "default" is working
        moods.setAsking("default", true, accountId: g.c.id)
        let otto = await settledPhoto(faces, "otto", g.a.id)
        let wren = await settledPhoto(faces, "wren", g.c.id)
        #expect(otto != nil && wren != nil)

        g.model.activatePromoted(g.b, transfer: nil)

        #expect(faces.primaryAccountId == g.b.id)
        #expect(faces.hasStore(for: g.a.id))
        #expect(faces.hasStore(for: g.c.id))
        #expect(faces.photo(for: "otto", accountId: g.a.id) === otto)
        #expect(faces.photo(for: "wren", accountId: g.c.id) === wren)
        #expect(runtimeA.botStore.photos.onChange != nil)
        #expect(runtimeC.botStore.photos.onChange != nil)
        #expect(moods.mood(for: "default", accountId: g.c.id) == .asking)
        #expect(moods.mood(for: "default") == nil)
        #expect(moods.mood(for: "default", accountId: g.a.id) == nil)
    }

    @Test func productionApprovalWireSurvivesAToBToAWithCollidingTransportIds() async throws {
        defer { UserDefaults.standard.removeObject(forKey: AllGatewaysMode.key) }
        let faces = BotFaces(), moods = BotMoods()
        moods.usesTimers = false
        let g = try savedGateways(faces: faces, moods: moods)
        let a = PromptFakeClient(accountId: g.a.id), b = PromptFakeClient(accountId: g.b.id)
        let ca = ServerRequestCenter(client: a, enabled: true), cb = ServerRequestCenter(client: b, enabled: true)
        let ba = BotStore(client: a, account: g.a, cacheDirectory: folder, autoStart: false)
        let bb = BotStore(client: b, account: g.b, cacheDirectory: folder, autoStart: false)
        defer { g.model.gatewayPool.tearDownAll(); ca.shutdown(); cb.shutdown(); ba.stop(); bb.stop(); g.vault.removeAll() }
        ca.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: "default", storedId: "stored")
        cb.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: "default", storedId: "stored")
        let fixture = ApprovalReceiptProvenanceTests()
        fixture.deliver(ca); fixture.deliver(cb)
        let ra = GatewayRuntimeTransfer(account: g.a, client: a, botStore: ba, liveStatus: nil, serverRequests: ca)
        let rb = GatewayRuntimeTransfer(account: g.b, client: b, botStore: bb, liveStatus: nil, serverRequests: cb)
        g.model.activate(g.a, promoted: ra)
        g.model.gatewayPool.adoptDemotedPrimary(rb)
        let chat = LiveChatSession(client: b, account: g.b, profile: "default", storedSessionId: "stored", title: "Demo",
                                   head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        chat.runtimeSessionId = "runtime"
        g.model.wire(chat)
        #expect(chat.promptLink?.center === cb)
        g.model.activatePromoted(g.b, transfer: try #require(g.model.gatewayPool.takeForPromotion(accountId: g.b.id)))
        #expect(g.model.serverRequests === cb)
        #expect(g.model.debugNeedsInputSessions.contains("stored"))
        g.model.activatePromoted(g.a, transfer: try #require(g.model.gatewayPool.takeForPromotion(accountId: g.a.id)))
        #expect(g.model.serverRequests === ca)
        #expect(g.model.debugNeedsInputSessions.contains("stored"))
        #expect(g.model.gatewayPool.context(for: g.b.id)?.serverRequests === cb)
        try await chat.answerApproval("srq-live", .deny)
        #expect(a.answers.isEmpty)
        #expect(b.answers.map(\.id) == ["srq-live"])
        #expect(ca.entry("srq-live")?.state == .open)
    }

    // MARK: - Hermes-only AllGatewaysMode scoping

    @Test func allGatewaysModeExcludesOpenClawAndSuspendsWhenOpenClawIsFocused() {
        let hermesA = GatewayAccount(id: "https://a.example.com|me", baseURL: URL(string: "https://a.example.com")!, kind: .password, username: "me", label: "Studio", engine: .hermes)
        let hermesB = GatewayAccount(id: "https://b.example.com|me", baseURL: URL(string: "https://b.example.com")!, kind: .password, username: "me", label: "Cloud", engine: .hermes)
        let openClaw = GatewayAccount(id: "https://oc.example.com|me", baseURL: URL(string: "https://oc.example.com")!, kind: .openclaw, username: nil, label: "OpenClaw Lab", engine: .openclaw)

        // 1 Hermes + 1 OpenClaw -> cannot enable (only 1 Hermes gateway).
        #expect(!AllGatewaysMode.canEnable(accounts: [hermesA, openClaw]))
        #expect(!AllGatewaysMode.effective(isOn: true, accounts: [hermesA, openClaw], activeAccount: hermesA))

        // 2 Hermes + 1 OpenClaw -> eligible accounts exclude OpenClaw; active only while focused on Hermes.
        let fleet = [hermesA, hermesB, openClaw]
        #expect(AllGatewaysMode.eligibleAccounts(fleet).map(\.id) == [hermesA.id, hermesB.id])
        #expect(AllGatewaysMode.canEnable(accounts: fleet))
        #expect(AllGatewaysMode.effective(isOn: true, accounts: fleet, activeAccount: hermesA))
        #expect(!AllGatewaysMode.effective(isOn: true, accounts: fleet, activeAccount: openClaw))
        #expect(!AllGatewaysMode.effective(isOn: false, accounts: fleet, activeAccount: hermesA))
    }

    // MARK: A focus hop that did not land opens nothing

    @Test func aFocusHopOpensTheTargetOnlyOnTheGatewayItAskedFor() {
        let a = Self.accountA.id, b = Self.accountB.id
        #expect(AppModel.focusLanded(on: b, current: b))
        #expect(!AppModel.focusLanded(on: b, current: a), "another hop was running: the switch returned without moving")
        #expect(!AppModel.focusLanded(on: b, current: nil), "signed out under the hop")
    }
}
