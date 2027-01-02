import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct TeammateWaitsSyncTests {
    private func defaults() -> (UserDefaults, String) {
        let suite = "teammates.sync.test.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    private func row(_ id: String, _ state: BotDeliveryState = .failed) -> BotDeliveryRow {
        BotDeliveryRow(deliveryId: id, target: "ivy", targetHandle: "Ivy", state: state, since: 100, preview: "Demo")
    }

    @Test func accountKeysMapWithoutGlobalOrCredentialKeys() {
        let key = TeammateDismissals.prefix + "phone"
        let wire = TeammateWaitsStore.stateKey
        #expect(SyncedSettingKeys.synced(key, accountId: "phone", library: false) == wire)
        #expect(SyncedSettingKeys.local(wire, accountId: "mac") == TeammateDismissals.prefix + "mac")
        #expect(SyncedSettingKeys.synced(key, accountId: "other", library: false) == nil)
        #expect(SyncedSettingKeys.synced(TeammateDismissals.prefix + "phone-other", accountId: "phone", library: false) == nil)
        #expect(SyncedSettingKeys.synced(key, accountId: "phone", library: true) == nil)
        #expect(SyncedSettingKeys.synced("hermes.teammate-waits.dismissed.v2", accountId: "phone", library: false) == nil)
        #expect(SyncedSettingKeys.synced(TeammateDismissals.prefix + "phone|secret", accountId: "phone", library: false) == nil)
    }

    @Test(arguments: [GatewaySyncMerge.firstContact, .replace, .rebase])
    func mergesPerDeliveryRegardlessOfWholeKeyStamp(_ mode: GatewaySyncMerge) {
        let (a, an) = defaults(), (b, bn) = defaults()
        defer { a.removePersistentDomain(forName: an); b.removePersistentDomain(forName: bn) }
        let left = TeammateWaitsStore(accountId: "phone", defaults: a)
        let right = TeammateWaitsStore(accountId: "mac", defaults: b)
        let sa = SettingsSync(library: false, accountId: "phone", defaults: a)
        let sb = SettingsSync(library: false, accountId: "mac", defaults: b)
        defer { sa.close(); sb.close() }
        sa.now = { 9000 }; sb.now = { 1000 }
        left.dismiss("a", now: 10)
        left.dismiss("same", state: .working, now: 10)
        right.dismiss("b", now: 20)
        right.dismiss("same", state: .waitingOnYou, now: 20)
        sa.checkNow(); sb.checkNow()
        sa.adoptSynced(sb.syncValue(), merge: mode, base: nil)
        sb.adoptSynced(sa.syncValue(), merge: mode, base: nil)
        #expect(left.dismissed == ["a", "b", "same"])
        #expect(right.dismissed == left.dismissed)
        #expect(left.isDismissed(row("same", .waitingOnYou)))
        #expect(!left.isDismissed(row("same", .working)))
        #expect(sa.syncValue() == sb.syncValue())
    }

    @Test func pullWithinDefaultsDebounceDoesNotLoseLocalDismissal() {
        let (a, an) = defaults(), (b, bn) = defaults()
        defer { a.removePersistentDomain(forName: an); b.removePersistentDomain(forName: bn) }
        let left = TeammateWaitsStore(accountId: "phone", defaults: a)
        let right = TeammateWaitsStore(accountId: "mac", defaults: b)
        let sa = SettingsSync(library: false, accountId: "phone", defaults: a)
        let sb = SettingsSync(library: false, accountId: "mac", defaults: b)
        defer { sa.close(); sb.close() }
        left.dismiss("local", now: 10)
        right.dismiss("remote", now: 20)
        sb.checkNow() // The receiver's 300 ms defaults scan has not happened yet.
        sa.adoptSynced(sb.syncValue(), merge: .replace, base: nil)
        #expect(left.dismissed == ["local", "remote"])
        sb.adoptSynced(sa.syncValue(), merge: .replace, base: nil)
        #expect(right.dismissed == left.dismissed)
    }

    @Test func appliedSettingsReloadExistingStoreAndNotifyActivityImmediately() {
        let (a, an) = defaults(), (b, bn) = defaults()
        defer { a.removePersistentDomain(forName: an); b.removePersistentDomain(forName: bn) }
        let source = TeammateWaitsStore(accountId: "mac", defaults: a)
        let receiver = TeammateWaitsStore(accountId: "phone", defaults: b)
        let other = TeammateWaitsStore(accountId: "other", defaults: b)
        let sa = SettingsSync(library: false, accountId: "mac", defaults: a)
        let sb = SettingsSync(library: false, accountId: "phone", defaults: b)
        defer { sa.close(); sb.close() }
        // Observe the same notice as an installed ChatActivityController. No polling/reopening is needed.
        final class Counter { var changes = 0 }
        let counter = Counter()
        let observer = NotificationCenter.default.addObserver(forName: TeammateWaitsStore.didChange, object: nil, queue: .main) { note in
            let changedStore = note.object as? TeammateWaitsStore
            MainActor.assumeIsolated {
                if changedStore === receiver { counter.changes += 1 }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        source.dismissAll([row("failed"), row("cancelled"), row("active", .working)], now: 200)
        sa.checkNow()
        sb.adoptSynced(sa.syncValue(), merge: .replace, base: nil)
        #expect(receiver.visible([row("failed"), row("cancelled"), row("active", .working)], now: 200).isEmpty)
        #expect(counter.changes == 1)
        #expect(other.dismissed.isEmpty)
        #expect(receiver.visible([row("active", .waitingOnYou)], now: 200).count == 1)
        #expect(receiver.visible([row("failed", .working)], now: 200).count == 1)
        sb.adoptSynced(sa.syncValue(), merge: .replace, base: nil)
        #expect(counter.changes == 1, "An unchanged pull does not repeatedly invalidate open chats")
    }

    @Test func openChatShelfReactsToSyncedDismissalWithoutAnotherDeliveryPoll() async throws {
        let accountId = "teammates-ui-\(UUID().uuidString)"
        let key = TeammateDismissals.prefix + accountId
        let account = GatewayAccount(id: accountId, baseURL: URL(string: "https://example.com")!,
                                     kind: .password, username: "demo", label: "Demo")
        let now = Date().timeIntervalSince1970
        let client = FakeGatewayClient()
        client.onCall { method, _ in
            if method == "bot_delivery.list" {
                return ["deliveries": [["delivery_id": "demo-failed", "target": "ivy", "state": "failed", "since": .number(now)]]]
            }
            return .object([:])
        }
        let session = LiveChatSession(client: client, account: account, profile: "default", storedSessionId: "demo-chat",
                                      title: "Demo", head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        session.menus.isBotChat = true
        session.connection = .ready
        let chat = ChatViewController(session: session)
        chat.loadViewIfNeeded()
        final class Refreshes { var count = 0 }
        let refreshes = Refreshes()
        let observer = NotificationCenter.default.addObserver(forName: TeammateWaitsStore.refreshRequested, object: nil, queue: .main) { note in
            let requestedAccount = note.userInfo?["accountId"] as? String
            MainActor.assumeIsolated { if requestedAccount == accountId { refreshes.count += 1 } }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        #expect(refreshes.count == 0, "An empty, hidden shelf does not request settings")
        chat.activity.setAttached(true)
        let settings = SettingsSync(library: false, accountId: accountId)
        defer {
            chat.activity.setAttached(false)
            chat.activity.uninstall()
            settings.close()
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: "hq.gatewaySync.stamps.settings|\(accountId)")
        }
        for _ in 0..<100 where chat.activity.teammateWaits.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.activity.shelf.summary.entries.contains { $0.kind == .teammates })
        #expect(refreshes.count == 1, "Rows appearing in a visible chat request settings once")
        chat.activity.stateChanged()
        #expect(refreshes.count == 1, "Ordinary shelf redraws do not poll settings")
        chat.activity.setAttached(false)
        chat.activity.setAttached(true)
        #expect(refreshes.count == 2, "Reopening a chat with rows requests a throttled refresh")
        let polls = client.calls("bot_delivery.list").count
        let encoded = try #require(SyncedDefaultsValue.encode(["demo-failed": ["state": "failed", "at": now]]))
        let incoming: JSONValue = .object([TeammateWaitsStore.stateKey: ["at": .number(now * 1000), "v": encoded]])
        settings.adoptSynced(incoming, merge: .replace, base: nil)
        #expect(!chat.activity.shelf.summary.entries.contains { $0.kind == .teammates })
        #expect(chat.activity.teammateWaits.count == 1, "The receipt is still present; only its synced dismissal changed")
        #expect(client.calls("bot_delivery.list").count == polls)
        chat.activity.setAttached(false)
        chat.activity.setAttached(true)
        #expect(refreshes.count == 2, "Reopening after every row was dismissed does not request settings")
    }

    @Test func concurrentDismissalsSurviveRealGatewaySyncRounds() async {
        let server = SyncFakeServer()
        let phone = GatewaySyncTests.Device("phone", server: server, accountId: "phone")
        let mac = GatewaySyncTests.Device("mac", server: server, accountId: "mac")
        defer { phone.sync.shutdown(); mac.sync.shutdown(); phone.settings.close(); mac.settings.close(); phone.library.close(); mac.library.close() }
        let left = TeammateWaitsStore(accountId: "phone", defaults: phone.defaults)
        let right = TeammateWaitsStore(accountId: "mac", defaults: mac.defaults)
        phone.start(); mac.start()
        await phone.round(); await mac.round()
        left.dismiss("a", now: 10); right.dismiss("b", now: 20)
        phone.settings.checkNow(); mac.settings.checkNow()
        await phone.round(); await mac.round(); await phone.round()
        #expect(left.dismissed == ["a", "b"])
        #expect(right.dismissed == left.dismissed)
        #expect(phone.settings.syncValue() == mac.settings.syncValue())
    }

    private final class HubDevice {
        let account: GatewayAccount
        let client = FakeGatewayClient()
        let hub = SyncHub()
        let bots: BotStore
        let sessions: SessionStore
        let directory = FileManager.default.temporaryDirectory.appending(path: "teammates-hub-\(UUID().uuidString)")

        init(server: SyncFakeServer) {
            account = GatewayAccount(id: "teammates-hub-\(UUID().uuidString)", baseURL: URL(string: "https://example.com")!,
                                     kind: .password, username: "demo", label: "Demo")
            client.onCall { method, params in server.handle(method, params) }
            bots = BotStore(client: client, account: account, cacheDirectory: directory, autoStart: false)
            sessions = SessionStore(client: client, account: account, cacheDirectory: directory, autoStart: false)
            hub.activated(account: account, client: client, bots: bots, sessions: sessions)
            hub.sync?.debounceNanoseconds = 60_000_000_000
        }

        func close() {
            hub.tearDown()
            bots.stop(); sessions.stop()
            SyncHub.forgetLists(accountId: account.id)
            GatewaySync.forget(accountId: account.id, documents: ["settings", "library", "pins", "hidden", "providers", "favorites"])
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.contains(account.id) {
                UserDefaults.standard.removeObject(forKey: key)
            }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func settle(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    private func remoteDismiss(_ id: String, server: SyncFakeServer, at: Double) throws {
        let key = GatewaySync.keyPrefix + "settings"
        var data = server.value(key)?["data"]?.object ?? [:]
        let encoded = try #require(SyncedDefaultsValue.encode([id: ["state": "failed", "at": at / 1000]]))
        data[TeammateWaitsStore.stateKey] = ["at": .number(at), "v": encoded]
        server.put(key, GatewaySyncEnvelope(at: at, by: "Other device", data: .object(data)).json)
    }

    @Test func noTrailingPullAfterShelfDemandEnds() async throws {
        let device = HubDevice(server: SyncFakeServer())
        defer { device.close() }
        let sync = try #require(device.hub.sync)
        sync.pullGap = .milliseconds(300)
        device.hub.appDidBecomeActive()
        try await settle { device.client.calls("profiles.list").count == 1 }
        try await Task.sleep(for: .milliseconds(30))
        await sync.flushNow()
        let before = device.client.calls("profiles.list").count
        TeammateWaitsStore.requestRefresh(accountId: device.account.id)
        // No subsequent visible poll: demand ceased before the cooldown expired.
        try await Task.sleep(for: .milliseconds(400))
        #expect(device.client.calls("profiles.list").count == before)
    }

    @Test func linkedDismissalWritesOnlyTheSourceCollection() async throws {
        let a = SyncFakeServer(), b = SyncFakeServer()
        let active = HubDevice(server: a)
        let source = GatewayAccount(id: "secondary-\(UUID().uuidString)", baseURL: URL(string: "https://example.org")!,
                                    kind: .password, username: "demo", label: "Secondary")
        let linked = FakeGatewayClient(account: source)
        linked.onCall { method, params in b.handle(method, params) }
        let key = GatewaySync.keyPrefix + "settings"
        let initial: JSONValue = ["at": 5, "v": "remote-only"]
        b.put(key, GatewaySyncEnvelope(at: 10, by: "Peer", data: ["another.preference": initial]).json)
        let session = LiveChatSession(client: linked, account: source, profile: "ivy", storedSessionId: "demo-chat",
                                      title: "Demo", head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        session.menus.isBotChat = true
        session.connection = .ready
        session.usesLinkedDraft = true
        session.validateLinkedSend = { true }
        session.deliveryOwner = { true }
        let chat = ChatViewController(session: session)
        chat.loadViewIfNeeded()
        defer {
            session.stopObserving(); active.close()
            SyncHub.forgetLists(accountId: source.id)
        }
        let before = a.writes
        let store = TeammateWaitsStore.of(accountId: source.id)
        store.dismiss("on-b")
        try await settle { b.writes == 1 }
        #expect(a.writes == before)
        #expect(b.value(key)?["data"]?["another.preference"] == initial)
        #expect(linked.calls("profiles.configure").first?.params["ui_meta_expected_revisions"]?[key] == 1)
        let peer = GatewaySyncTests.Device("Peer", server: b, accountId: source.id)
        defer { peer.sync.shutdown(); peer.settings.close(); peer.library.close() }
        peer.start(); await peer.round()
        #expect(TeammateWaitsStore(accountId: source.id, defaults: peer.defaults).dismissed == ["on-b"])
        session.deliveryOwner = { false }
        store.dismiss("after-removal")
        try await Task.sleep(for: .milliseconds(100))
        #expect(linked.calls("profiles.configure").count == 1)
        _ = chat.view
    }

    @Test func foregroundAndChatRefreshPullFreshSettingsWithAccountThrottle() async throws {
        let server = SyncFakeServer()
        let device = HubDevice(server: server)
        defer { device.close() }
        let receiver = TeammateWaitsStore.of(accountId: device.account.id)
        // No BotStore roster exists; foreground must fetch settings independently.
        device.hub.appDidBecomeActive()
        try await settle { device.client.calls("profiles.list").count == 1 }
        try await Task.sleep(for: .milliseconds(30))
        await device.hub.sync?.flushNow()
        let before = device.client.calls("profiles.list").count
        let at = Date().timeIntervalSince1970 * 1000 + 100_000
        try remoteDismiss("remote", server: server, at: at)
        device.hub.appDidBecomeActive() // force bypasses the ten-second window
        try await settle { receiver.dismissed.contains("remote") }
        #expect(device.client.calls("profiles.list").count == before + 1)
        #expect(device.bots.phase == .none)
        let sync = try #require(device.hub.sync)
        var clock = ContinuousClock.now
        sync.pullClock = { clock }
        // Let first-contact merged settings be published before the next pull.
        await sync.flushNow()
        try await Task.sleep(for: .milliseconds(30))
        let baseline = device.client.calls("profiles.list").count
        TeammateWaitsStore.requestRefresh(accountId: "another-account")
        TeammateWaitsStore.requestRefresh(accountId: device.account.id)
        try await Task.sleep(for: .milliseconds(30))
        #expect(device.client.calls("profiles.list").count == baseline)
        clock += .seconds(10)
        try remoteDismiss("newer", server: server, at: at + 100_000)
        for _ in 0..<20 { TeammateWaitsStore.requestRefresh(accountId: device.account.id) }
        try await settle { receiver.dismissed.contains("newer") }
        #expect(device.client.calls("profiles.list").count == baseline + 1)
        #expect(receiver.dismissed == ["remote", "newer"])
        #expect(device.client.calls("profiles.list").allSatisfy { $0.params["include_sessions"]?.bool == false })
    }

    @Test func deliveryPollRefreshRequiresVisibleNonemptyShelfAndSharesThrottle() async throws {
        let server = SyncFakeServer()
        let device = HubDevice(server: server)
        let deliveries = Mutex<[JSONValue]>([])
        device.client.onCall { method, params in
            if method == "bot_delivery.list" { return deliveries.withLock { ["deliveries": .array($0)] } }
            return server.handle(method, params)
        }
        let visibility = AppVisibility.shared.visibleOverride
        AppVisibility.shared.visibleOverride = true
        let session = LiveChatSession(client: device.client, account: device.account, profile: "default",
                                      storedSessionId: "demo-chat", title: "Demo", head: nil,
                                      cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        session.menus.isBotChat = true
        session.connection = .ready
        let chat = ChatViewController(session: session)
        chat.loadViewIfNeeded()
        defer {
            chat.activity.setAttached(false)
            chat.activity.uninstall()
            device.close()
            AppVisibility.shared.visibleOverride = visibility
        }
        chat.activity.setAttached(true)
        try await settle { device.client.calls("bot_delivery.list").count == 1 }
        chat.activity.refreshTeammateSettingsForDeliveryPoll()
        try await Task.sleep(for: .milliseconds(30))
        #expect(device.client.calls("profiles.list").isEmpty, "An empty shelf never requests a settings pull")

        let now = Date().timeIntervalSince1970
        deliveries.withLock { $0 = [["delivery_id": "demo-failed", "target": "ivy", "state": "failed", "since": .number(now)]] }
        chat.activity.setAttached(false)
        chat.activity.setAttached(true)
        try await settle { chat.activity.teammateWaits.count == 1 }
        try await settle { device.client.calls("profiles.list").count == 1 }
        await device.hub.sync?.flushNow()
        try await Task.sleep(for: .milliseconds(30))
        let sync = try #require(device.hub.sync)
        var clock = ContinuousClock.now
        sync.pullClock = { clock }
        let baseline = device.client.calls("profiles.list").count
        for _ in 0..<20 { chat.activity.refreshTeammateSettingsForDeliveryPoll() }
        try await Task.sleep(for: .milliseconds(30))
        #expect(device.client.calls("profiles.list").count == baseline, "Poll triggers retain the ten-second throttle")

        clock += .seconds(10)
        AppVisibility.shared.visibleOverride = false
        chat.activity.refreshTeammateSettingsForDeliveryPoll()
        try await Task.sleep(for: .milliseconds(30))
        #expect(device.client.calls("profiles.list").count == baseline, "Background/occluded chats do not request settings")
        AppVisibility.shared.visibleOverride = true
        chat.activity.setAttached(false)
        chat.activity.refreshTeammateSettingsForDeliveryPoll()
        try await Task.sleep(for: .milliseconds(30))
        #expect(device.client.calls("profiles.list").count == baseline, "A disappeared chat does not request settings")

        chat.activity.setAttached(true)
        try await settle { device.client.calls("profiles.list").count == baseline + 1 }
        try await Task.sleep(for: .milliseconds(30))
        clock += .seconds(10)
        let beforePoll = device.client.calls("profiles.list").count
        for _ in 0..<20 { chat.activity.refreshTeammateSettingsForDeliveryPoll() }
        try await settle { device.client.calls("profiles.list").count == beforePoll + 1 }
        try await Task.sleep(for: .milliseconds(30))
        #expect(device.client.calls("profiles.list").count == beforePoll + 1, "A burst shares the same single-flight pull")

        TeammateWaitsStore.of(accountId: device.account.id).dismiss("demo-failed", now: now)
        await sync.flushNow()
        clock += .seconds(10)
        let afterDismiss = device.client.calls("profiles.list").count
        chat.activity.refreshTeammateSettingsForDeliveryPoll()
        try await Task.sleep(for: .milliseconds(30))
        #expect(device.client.calls("profiles.list").count == afterDismiss, "Retained receipts are not visible shelf rows")
    }

    @Test func unchangedDeliveryPollAdoptsRemoteDismissalWhileChatStaysOpen() async throws {
        let server = SyncFakeServer()
        let device = HubDevice(server: server)
        let now = Date().timeIntervalSince1970
        device.client.onCall { method, params in
            if method == "bot_delivery.list" {
                return ["deliveries": [["delivery_id": "demo-failed", "target": "ivy", "state": "failed", "since": .number(now)]]]
            }
            return server.handle(method, params)
        }
        let visibility = AppVisibility.shared.visibleOverride
        let power = PowerState.shared.override
        AppVisibility.shared.visibleOverride = true
        PowerState.shared.override = false
        let session = LiveChatSession(client: device.client, account: device.account, profile: "default",
                                      storedSessionId: "demo-chat", title: "Demo", head: nil,
                                      cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        session.menus.isBotChat = true
        session.connection = .ready
        let chat = ChatViewController(session: session)
        chat.loadViewIfNeeded()
        defer {
            chat.activity.setAttached(false)
            chat.activity.uninstall()
            device.close()
            AppVisibility.shared.visibleOverride = visibility
            PowerState.shared.override = power
        }
        chat.activity.setAttached(true)
        try await settle { chat.activity.shelf.summary.entries.contains { $0.kind == .teammates } }
        try await settle { device.client.calls("profiles.list").count == 1 }
        await device.hub.sync?.flushNow()
        try await Task.sleep(for: .milliseconds(30))
        let sync = try #require(device.hub.sync)
        let readsBeforePoll = device.client.calls("profiles.list").count
        // Advance the throttle, not the delivery loop: the real next five-second wakeup must supply the trigger.
        let clock = ContinuousClock.now + .seconds(10)
        sync.pullClock = { clock }
        try remoteDismiss("demo-failed", server: server, at: now * 1000 + 100_000)
        for _ in 0..<200 {
            if !chat.activity.shelf.summary.entries.contains(where: { $0.kind == .teammates }) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(device.client.calls("bot_delivery.list").count >= 2)
        #expect(device.client.calls("profiles.list").count == readsBeforePoll + 1)
        #expect(chat.activity.teammateWaits.count == 1, "The delivery response never changed")
        #expect(!chat.activity.shelf.summary.entries.contains { $0.kind == .teammates })
    }

    @Test func dismissAndDismissAllFlushWithoutWaitingForDebounce() async throws {
        let server = SyncFakeServer()
        let device = HubDevice(server: server)
        defer { device.close() }
        let store = TeammateWaitsStore.of(accountId: device.account.id)
        let key = GatewaySync.keyPrefix + "settings"
        let wire = TeammateWaitsStore.stateKey
        // A 60-second debounce above makes an ordinary delayed publish fail this bounded wait.
        store.dismiss("single", now: 100)
        try await settle { server.value(key)?["data"]?[wire] != nil }
        let first = server.value(key)?["data"]?[wire]
        store.dismissAll([row("all-a"), row("all-b")], now: 200)
        try await settle { server.value(key)?["data"]?[wire] != first }
        let remote = try #require(server.value(key)?["data"]?[wire]?["v"])
        let decoded = TeammateDismissals.decode(SyncedDefaultsValue.decode(remote))
        #expect(Set(decoded.keys) == ["single", "all-a", "all-b"])
        let writes = device.client.calls("profiles.configure").count
        store.reloadStored() // adoption / no-op must not schedule an immediate push echo
        try await Task.sleep(for: .milliseconds(30))
        #expect(device.client.calls("profiles.configure").count == writes)
    }

    @Test func failedPullIsSingleFlightThrottledAndShutdownStopsReads() async throws {
        let client = FakeGatewayClient()
        client.onCall { _, _ in
            try await Task.sleep(for: .milliseconds(30))
            throw RPCError(code: -32000, message: "Demo offline")
        }
        let (d, name) = defaults()
        defer { d.removePersistentDomain(forName: name) }
        let sync = GatewaySync(client: client, accountId: "demo", deviceName: "Phone", defaults: d,
                               knownDirectory: nil, defaultRow: { nil })
        for _ in 0..<20 { sync.pullSoon(force: true) }
        try await Task.sleep(for: .milliseconds(80))
        #expect(client.calls("profiles.list").count == 1)
        sync.pullSoon()
        try await Task.sleep(for: .milliseconds(30))
        #expect(client.calls("profiles.list").count == 1)
        sync.pullSoon(force: true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(client.calls("profiles.list").count == 2)
        sync.shutdown()
        sync.pullSoon(force: true)
        try await Task.sleep(for: .milliseconds(30))
        #expect(client.calls("profiles.list").count == 2)
    }

    @Test func quickReopenNeedsRenewedVisibleDemandAfterTheCooldown() async throws {
        let client = FakeGatewayClient()
        let (d, name) = defaults()
        defer { d.removePersistentDomain(forName: name) }
        let sync = GatewaySync(client: client, accountId: "demo", deviceName: "Phone", defaults: d,
                               knownDirectory: nil, defaultRow: { nil })
        defer { sync.shutdown() }
        sync.pullGap = .milliseconds(150)
        sync.pullSoon()
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<20 { sync.pullSoon() }
        #expect(client.calls("profiles.list").count == 1)
        try await Task.sleep(for: .milliseconds(250))
        #expect(client.calls("profiles.list").count == 1)
        sync.pullSoon() // next visible delivery poll
        try await settle { client.calls("profiles.list").count == 2 }
        try await Task.sleep(for: .milliseconds(250))
        #expect(client.calls("profiles.list").count == 2, "A refresh never schedules itself again")
        sync.pullSoon(force: true)
        try await settle { client.calls("profiles.list").count == 3 }
        try await Task.sleep(for: .milliseconds(20))
        sync.pullSoon() // no extra read on teardown
        sync.shutdown()
        try await Task.sleep(for: .milliseconds(250))
        #expect(client.calls("profiles.list").count == 3)
    }

    @Test func deterministicMergeAndTrimKeepNewest256() {
        var a: [String: TeammateDismissals.Record] = [:]
        var b: [String: TeammateDismissals.Record] = [:]
        for n in 0..<400 {
            if n < 200 { a["d\(n)"] = .init(state: "failed", at: Double(n)) }
            else { b["d\(n)"] = .init(state: "working", at: Double(n)) }
        }
        a["tie"] = .init(state: "failed", at: 1000)
        b["tie"] = .init(state: "waiting_on_you", at: 1000)
        let merged = TeammateDismissals.joined(a, b)
        #expect(merged == TeammateDismissals.joined(b, a))
        #expect(merged.count == 256)
        #expect(merged["d144"] == nil)
        #expect(merged["d145"] != nil)
        #expect(merged["tie"]?.state == "waiting_on_you")
        #expect(TeammateDismissals.joined(merged, a) == merged)
    }

    @Test func localSaveAndReloadAreBoundedAndRedismissalAdvancesState() {
        let (d, name) = defaults()
        defer { d.removePersistentDomain(forName: name) }
        let store = TeammateWaitsStore(accountId: "phone", defaults: d)
        for n in 0..<300 { store.dismiss("d\(n)", now: Double(n)) }
        #expect(store.dismissed.count == 256)
        #expect(!store.dismissed.contains("d43"))
        #expect(store.dismissed.contains("d44"))
        store.dismiss("d299", state: .waitingOnYou, now: 1) // skewed clock must not undo the newer dismissal
        let loaded = TeammateWaitsStore(accountId: "phone", defaults: d)
        #expect(loaded.dismissed.count == 256)
        #expect(loaded.isDismissed(row("d299", .waitingOnYou)))
        #expect(!loaded.isDismissed(row("d299", .failed)))
        #expect(TeammateDismissals.decode(d.object(forKey: TeammateDismissals.prefix + "phone"))["d299"]!.at > 299)
    }

    @Test(arguments: [false, true]) func firstPublishKeepsBothPreviouslySyncedShelves(visitOne: Bool) async throws {
        let (d, suite) = defaults()
        let dir = BotsTest.tempDirectory()
        defer { d.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let server = SyncFakeServer(), client = FakeGatewayClient()
        client.onCall { method, params in server.handle(method, params) }
        let wire = TeammateWaitsStore.stateKey, local = TeammateDismissals.prefix + "phone"
        let key = GatewaySync.keyPrefix + "settings"
        func start() -> (GatewaySync, SettingsSync) {
            let sync = GatewaySync(client: client, accountId: "phone", deviceName: "Phone", defaults: d,
                                   knownDirectory: dir, defaultRow: { RosterProfile(json: server.row) })
            sync.debounceNanoseconds = 60_000_000_000
            let settings = SettingsSync(library: false, accountId: "phone", defaults: d)
            settings.syncChanged = { [weak sync] in sync?.changed("settings") }
            sync.register(settings)
            return (sync, settings)
        }
        let (old, settings) = start()
        let original = TeammateWaitsStore(accountId: "phone", defaults: d)
        original.dismiss("a", now: 10); original.dismiss("b", now: 20)
        settings.checkNow(); await old.flushNow(); old.shutdown(); settings.close()
        let prior = try #require(server.value(key)?["data"]?[wire]?["v"])
        try #require(d.dictionary(forKey: "hq.gatewaySync.stamps.settings|phone")?[wire] != nil)
        try #require(d.data(forKey: "hq.gatewaySync.settings|phone") != nil)
        // Previous releases persisted this collection globally. Keep the actual known file, stamp and base.
        d.set(d.object(forKey: local), forKey: wire); d.removeObject(forKey: local)
        let (sync, upgraded) = start()
        defer { sync.shutdown(); upgraded.close() }
        let store = TeammateWaitsStore(accountId: "phone", defaults: d)
        if visitOne { store.migrateLegacy([row("a")]) }
        d.set("dark", forKey: "hqn.appearance")
        upgraded.checkNow(); await sync.flushNow()
        let published = try #require(server.value(key)?["data"])
        #expect(published["hqn.appearance"]?["v"] != nil)
        #expect(published[wire]?["v"] == prior)
        let peer = GatewaySyncTests.Device("Peer", server: server)
        defer { peer.sync.shutdown(); peer.settings.close(); peer.library.close() }
        peer.start(); await peer.round()
        #expect(TeammateWaitsStore(accountId: peer.accountId, defaults: peer.defaults).dismissed == ["a", "b"])
    }

    @Test(arguments: [false, true]) func forgettingListsEvictsDismissalsAndRetiresExistingReferences(removing: Bool) async throws {
        let device = HubDevice(server: SyncFakeServer())
        defer { device.close() }
        let account = device.account.id, key = TeammateWaitsStore.stateKey
        let store = TeammateWaitsStore.of(accountId: account)
        store.dismiss("a")
        device.hub.rosterChanged()
        await device.hub.sync?.flushNow()
        device.hub.tearDown()
        let d = UserDefaults.standard, stamps = "hq.gatewaySync.stamps.settings|" + account
        try #require(d.dictionary(forKey: stamps)?[key] != nil)
        try #require(GatewaySync.readKnown(accountID: account)["settings"]?[key] != nil)
        if removing { SettingsHub.purge(device.account) }
        else { SyncHub.forgetLists(accountId: account) } // sign-out's list purge
        store.dismiss("late")
        #expect(d.object(forKey: TeammateDismissals.prefix + account) == nil)
        #expect(d.dictionary(forKey: stamps)?[key] == nil)
        #expect(GatewaySync.readKnown(accountID: account)["settings"]?[key] == nil)
        let fresh = TeammateWaitsStore.of(accountId: account)
        #expect(fresh !== store && fresh.dismissed.isEmpty)
        fresh.dismiss("new")
        #expect(store.dismissed.isEmpty)
    }

    @Test func unownedLegacyRecordsCannotIdentifyAGateway() {
        let (d, name) = defaults()
        defer { d.removePersistentDomain(forName: name) }
        d.set(["a": ["state": "working", "at": 10.0]], forKey: "hermes.teammate-waits.dismissed.v2")
        d.set(["b": 20.0], forKey: "hermes.teammate-waits.dismissed")
        for owner in ["phone", "other"] {
            let store = TeammateWaitsStore(accountId: owner, defaults: d)
            store.migrateLegacy([row("a", .working), row("b")])
            #expect(store.dismissed.isEmpty)
            #expect(!store.isDismissed(row("a", .working)))
            #expect(!store.isDismissed(row("b")))
        }
    }
}
