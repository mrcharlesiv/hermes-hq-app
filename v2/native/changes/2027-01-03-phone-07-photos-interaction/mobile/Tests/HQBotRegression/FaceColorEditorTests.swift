import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized)
struct FaceColorEditorTests {
    // The existing fixture handlers use unowned self; keep them alive through best-effort mirror tasks.
    private static var gateways: [PictureSaveGateway] = []
    // Photos load at low priority, so a busy simulator can take seconds to start the read.
    private static let patience: Duration = .seconds(30)
    private func setup(photo: Bool = true, saved: Bool = true, account: GatewayAccount = .botsTestAccount) async throws -> (PictureSaveGateway, BotStore, EditHeadModel) {
        let gateway = PictureSaveGateway(["default": [:], "ivy": ["imageKind": "photo", "title": "Ivy"]],
                                         avatars: photo ? ["ivy": PhotoTest.photoA] : [:])
        Self.gateways.append(gateway)
        if saved {
            var head = HeadRecord.defaultRecord(profile: "ivy")
            head.color = "sky"
            _ = try await gateway.client.call("profiles.configure", ["name": "ivy", "ui_meta": ["dispatch-head": head.stored]], timeout: .seconds(2))
        }
        let store = BotStore(client: gateway.client, account: account, cacheDirectory: BotsTest.tempDirectory(), timing: .fast, photoTiming: .fast)
        try #require(await BotsTest.waitUntil(Self.patience) { store.phase == .full && store.photos.isIdle && store.photos.verdict(for: "ivy") != nil })
        let bot = try #require(store.bot(named: "ivy"))
        return (gateway, store, EditHeadModel(bot: bot, editing: StoreBotEditing(store: store)))
    }

    @Test func retainedBubbleRepaintsWhenOnlyChatColorTraitChanges() async throws {
        let bubble = BubbleShapeView(frame: CGRect(x: 0, y: 0, width: 240, height: 60))
        bubble.allowsGlass = false
        bubble.traitOverrides[ChatColourTrait.self] = ChatColourTrait.code(.face(0x8257E6))
        bubble.fill = ChatPalette.meBubble
        let before = bubble.shapeLayer.fillColor
        bubble.traitOverrides[ChatColourTrait.self] = ChatColourTrait.code(.face(0x2875D5))
        bubble.updateTraitsIfNeeded()
        try await Task.sleep(for: .milliseconds(30))
        #expect(bubble.shapeLayer.fillColor == ChatPalette.meBubble.resolvedColor(with: bubble.traitCollection).cgColor)
        #expect(bubble.shapeLayer.fillColor != before)
    }

    @Test(arguments: ["zh-Hans", "zh-Hant"]) func photoColorVoiceOver(script: String) async throws {
        let (_, _, model) = try await setup()
        let url = try #require(Bundle.main.url(forResource: script, withExtension: "lproj"))
        let bundle = try #require(Bundle(url: url))
        for (color, name) in HeadLabels.colors {
            model.set { $0.color = color }
            let value = model.photoColorValue { bundle.localizedString(forKey: $0, value: nil, table: nil) }
            #expect(value != name)
            if color == "pink" { #expect(value == (script == "zh-Hans" ? "泡泡糖粉" : "泡泡糖粉紅")) }
        }
    }

    @Test func oldMirrorCannotOverwriteAnInFlightPhoto() async throws {
        let gateway = PictureSaveGateway(["default": [:], "ivy": [:]], avatars: ["ivy": PhotoTest.mirror])
        Self.gateways.append(gateway)
        let store = BotStore(client: gateway.client, account: .botsTestAccount, cacheDirectory: BotsTest.tempDirectory(), timing: .fast, photoTiming: .fast)
        try #require(await BotsTest.waitUntil(Self.patience) { store.phase == .full && store.photos.isIdle && store.photos.verdict(for: "ivy") != nil })
        try #require(store.photos.verdict(for: "ivy") == .mirror)
        let model = EditHeadModel(bot: try #require(store.bot(named: "ivy")), editing: StoreBotEditing(store: store))
        let reads = gateway.client.calls("profiles.get_asset").count
        gateway.assets.state.mutate { $0.delay = .milliseconds(900) }
        gateway.otherDevice("ivy", avatar: PhotoTest.photoB)
        await store.refresh()
        await BotsTest.waitUntil(Self.patience) { gateway.client.calls("profiles.get_asset").count > reads }
        try #require(gateway.client.calls("profiles.get_asset").count > reads)
        try #require(store.photos.verdict(for: "ivy") == .mirror)
        model.pickColor(model.draft.color == "peach" ? "sky" : "peach")
        #expect(await model.save(model.draft))
        await BotsTest.waitUntil(Self.patience) { store.photos.isIdle }
        await store.refresh()
        await BotsTest.waitUntil(Self.patience) { store.photos.isIdle }
        #expect(gateway.assets.uploads.isEmpty)
        #expect(gateway.assets.state.value.avatars["ivy"] == PhotoTest.photoB)
        #expect(store.photos.hasPhoto("ivy"))
    }

    @Test func invalidationClearsPixelsAndBothWritersBeforeSaving() async throws {
        let (_, _, source) = try await setup()
        var writes = 0
        let model = EditHeadModel(bot: source.bot, description: nil, opened: source.opened) { _, revision in
            writes += 1
            return revision + 1
        }
        model.bindPhoto(UIImage()) { _, revision in writes += 1; return revision + 1 }
        var visible = true
        model.sourceIsVisible = { visible }
        try #require(model.previewShowsPhoto)
        visible = false
        model.validateSource()
        #expect(model.linkedPhoto == nil && !model.previewShowsPhoto)
        visible = true // a new identity cannot revive this editor
        #expect(await model.save(model.draft) == false)
        #expect(await model.save(nil) == false)
        #expect(writes == 0)
    }

    @Test func failedSourceCheckRevokesTheOpenPhotoWithoutFallback() async throws {
        let (foreground, _, source) = try await setup()
        let initial = foreground.client.calls("profiles.configure").count
        let bytes = try #require(Data(base64Encoded: String(PhotoTest.photoB.split(separator: ",").last!)))
        var attempts = 0, replacements = 0
        let model = EditHeadModel(bot: source.bot, description: nil, opened: source.opened) { _, revision in
            replacements += 1
            return revision + 1
        }
        model.bindPhoto(try #require(UIImage(data: bytes))) { _, _ in
            attempts += 1
            throw GatewayFailure.connectionChanged
        }
        model.pickColor("peach")
        try #require(model.previewShowsPhoto)
        #expect(await model.save(model.draft) == false)
        #expect(model.linkedPhoto == nil && !model.previewShowsPhoto)
        #expect(await model.save(model.draft) == false)
        #expect(attempts == 1 && replacements == 0)
        #expect(foreground.client.calls("profiles.configure").count == initial)
        #expect(foreground.assets.uploads.isEmpty)
    }

    @Test func colorSavedBeforeThePhotoArrivedDoesNotOverwriteIt() async throws {
        let gateway = PictureSaveGateway(["default": [:], "ivy": [:]], avatars: ["ivy": PhotoTest.photoA])
        Self.gateways.append(gateway)
        gateway.assets.state.mutate { $0.delay = .milliseconds(900) }
        let store = BotStore(client: gateway.client, account: .botsTestAccount, cacheDirectory: BotsTest.tempDirectory(), timing: .fast, photoTiming: .fast)
        await BotsTest.waitUntil(Self.patience) { store.phase == .full }
        #expect(store.photos.verdict(for: "ivy") == nil)
        let model = EditHeadModel(bot: try #require(store.bot(named: "ivy")), editing: StoreBotEditing(store: store))
        model.pickColor(model.draft.color == "peach" ? "sky" : "peach")
        #expect(await model.save(model.draft))
        try await Task.sleep(for: .milliseconds(150))
        #expect(gateway.assets.uploads.isEmpty)
        await BotsTest.waitUntil(Self.patience) { store.photos.hasPhoto("ivy") }
        #expect(store.photos.hasPhoto("ivy"))
        #expect(gateway.assets.state.value.avatars["ivy"] == PhotoTest.photoA)
    }

    @Test func colorOnlyKeepsPhotoAndWritesExistingFaceRecord() async throws {
        let (gateway, store, model) = try await setup()
        model.set { $0.color = "peach" }
        #expect(await model.save(model.draft))
        await Task.yield()
        #expect(store.photos.hasPhoto("ivy"))
        #expect(gateway.assets.uploads.isEmpty)
        #expect(gateway.assets.state.value.avatars["ivy"] == PhotoTest.photoA)
        let write = try #require(gateway.client.calls("profiles.configure").last)
        #expect(write.params["ui_meta"]?.object.map { Set($0.keys) } == ["dispatch-head"])
        #expect(HeadRecord.parse(write.params["ui_meta"]?["dispatch-head"])?.color == "peach")
        #expect(write.params["ui_meta_expected_revisions"] == ["dispatch-head": 1])
        await store.refresh()
        await BotsTest.waitUntil(Self.patience) { store.photos.isIdle }
        let reopened = EditHeadModel(bot: try #require(store.bot(named: "ivy")), editing: StoreBotEditing(store: store))
        #expect(reopened.draft.color == "peach")
        #expect(store.photos.hasPhoto("ivy"))
    }

    @Test func photoWithoutSavedFaceKeepsPhoto() async throws {
        let (gateway, store, model) = try await setup(saved: false)
        model.set { $0.color = $0.color == "peach" ? "sky" : "peach" }
        #expect(await model.save(model.draft))
        #expect(store.photos.hasPhoto("ivy"))
        #expect(gateway.assets.uploads.isEmpty)
    }

    @Test func colorThenShapeReplacesPhoto() async throws {
        let (gateway, store, model) = try await setup()
        model.set { $0.color = "peach" }
        model.set { $0.form = $0.form == "hex" ? "circle" : "hex" }
        #expect(await model.save(model.draft))
        #expect(!store.photos.hasPhoto("ivy"))
        await BotsTest.waitUntil(Self.patience) { !gateway.assets.uploads.isEmpty }
        #expect(!gateway.assets.uploads.isEmpty)
    }

    @Test func undoAndCancelDoNotWrite() async throws {
        let (gateway, store, model) = try await setup()
        let before = gateway.client.calls("profiles.configure").count
        model.setWhole(EditHeadModel.themed(model.draft, "robot"))
        model.undoLast()
        #expect(!model.hasChanges)
        model.set { $0.color = "peach" }
        // Leaving without save discards the model; no network operation is scheduled by selection.
        #expect(gateway.client.calls("profiles.configure").count == before)
        #expect(store.photos.hasPhoto("ivy"))
    }

    @Test func themeAndShuffleStillReplacePhoto() async throws {
        for shuffle in [false, true] {
            let (_, store, model) = try await setup()
            if shuffle { model.shuffle() } else { model.pickTheme("robot") }
            #expect(await model.save(model.draft))
            #expect(!store.photos.hasPhoto("ivy"))
        }
    }

    @Test func anAbsentAvatarCanBecomeAPhotoBeforeTheNextRoster() async throws {
        let (gateway, store, model) = try await setup(photo: false)
        try #require(store.photos.verdict(for: "ivy") == BotPicture.Verdict.none)
        gateway.otherDevice("ivy", avatar: PhotoTest.photoB)
        model.pickColor("peach")
        #expect(await model.save(model.draft))
        await Task.yield()
        await store.refresh()
        await BotsTest.waitUntil(Self.patience) { store.photos.isIdle }
        #expect(gateway.client.calls("profiles.set_asset").isEmpty)
        #expect(gateway.assets.state.value.avatars["ivy"] == PhotoTest.photoB)
        #expect(store.photos.hasPhoto("ivy"))
        #expect(gateway.revision("ivy", "dispatch-head") == 2)
    }

    @Test func aLinkedColorEditCannotClearAnOutdatedMirror() async throws {
        let client = FakeGatewayClient()
        let profile = try #require(RosterProfile(json: ["name": "ivy", "has_avatar": true]))
        let opened = LinkedFaceState(profile, overlay: nil)
        var state = BotDeviceState()
        let mirror = BotPicture.classify(found: true, dataURL: PhotoTest.mirror)
        let fresh = BotPicture.classify(found: true, dataURL: PhotoTest.photoB)
        var draft = HeadRecord.defaultRecord(profile: "ivy")
        draft.color = "peach"
        let revision = try await LinkedFaceSaveGate.saveOpenClawFace(
            lockKey: "fixture\0ivy", id: "ivy", record: draft, opened: opened,
            existing: mirror, image: nil, withClient: { try await $0(client, profile) },
            readPicture: { _, _ in (fresh, PhotoTest.photoB) },
            readState: { state }, writeState: { state = $0 }, revertMemoryState: { _, _, _ in },
            readDiskState: { state }, adoptLocalPhoto: { _ in Issue.record("unexpected photo write") },
            flush: {}, check: { _ in }, rememberFace: { _ in }, needsPreFlush: false, keepingPhoto: true)
        #expect(revision == opened.head.revision + 1)
        #expect(state.headOverlay?["ivy"]?.head == draft.stored)
        #expect(client.calls("profiles.set_asset").isEmpty)
    }

    @Test func noPhotoStillMirrorsFace() async throws {
        let (gateway, _, model) = try await setup(photo: false)
        // Mirroring requires an explicit drawing edit. A color is not a request to change an asset.
        model.set { $0.color = "peach"; $0.seed += 1 }
        #expect(await model.save(model.draft))
        await BotsTest.waitUntil(Self.patience) { !gateway.assets.uploads.isEmpty }
        #expect(!gateway.assets.uploads.isEmpty)
    }

    @Test func staleRevisionKeepsPhotoAndDraft() async throws {
        let (gateway, store, model) = try await setup()
        var other = model.start
        other.color = "green"
        _ = try await gateway.client.call("profiles.configure", ["name": "ivy", "ui_meta": ["dispatch-head": other.stored]], timeout: .seconds(2))
        model.set { $0.color = "peach" }
        #expect(await model.save(model.draft) == false)
        #expect(model.draft.color == "peach")
        #expect(model.notice != nil)
        #expect(store.photos.hasPhoto("ivy"))
        #expect(gateway.assets.uploads.isEmpty)
    }

    @Test func colorUndoRestoresThePhotoPreviewWithoutWriting() async throws {
        let (gateway, _, model) = try await setup()
        let before = gateway.client.calls("profiles.configure").count
        model.pickColor("peach")
        #expect(model.previewShowsPhoto)
        model.undoLast()
        #expect(!model.hasChanges)
        #expect(model.previewShowsPhoto)
        #expect(gateway.client.calls("profiles.configure").count == before)
        model.setWhole(EditHeadModel.themed(model.draft, "robot"))
        #expect(!model.previewShowsPhoto)
        model.undoLast()
        #expect(model.previewShowsPhoto)
    }

    @Test func resettingStillLeavesAPhotoAlone() async throws {
        let (gateway, store, model) = try await setup()
        #expect(await model.save(nil))
        await BotsTest.waitUntil(Self.patience) { !gateway.client.calls("profiles.get_asset").isEmpty }
        #expect(store.photos.hasPhoto("ivy"))
        #expect(gateway.assets.uploads.isEmpty)
    }

    @Test func everyNonColorFieldCausesReplacement() async throws {
        let (_, _, model) = try await setup()
        for field in [\HeadRecord.form, \.theme, \.tile, \.look, \.specs, \.mouth, \.shape, \.face,
                      \.visor, \.shell, \.antenna, \.ears, \.hair, \.pattern, \.glyph] {
            var next = model.start
            next[keyPath: field] += "-different"
            #expect(!model.changesOnlyColor(next))
        }
        var next = model.start
        next.seed += 1
        #expect(!model.changesOnlyColor(next))
        next = model.start; next.accentDot.toggle()
        #expect(!model.changesOnlyColor(next))
    }

    @Test func anotherGatewayWithTheSameBotIsUntouched() async throws {
        let other = GatewayAccount(id: "https://beta.example.com|demo", baseURL: URL(string: "https://beta.example.com")!,
                                   kind: .password, username: "demo", label: "Beta")
        let (alpha, alphaStore, _) = try await setup()
        let (beta, betaStore, model) = try await setup(account: other)
        let before = alpha.client.calls("profiles.configure").count
        model.pickColor("peach")
        #expect(await model.save(model.draft))
        #expect(alpha.client.calls("profiles.configure").count == before)
        #expect(alphaStore.headState(name: "ivy").revision == 1)
        #expect(betaStore.headState(name: "ivy").revision == 2)
        #expect(alphaStore.photos.hasPhoto("ivy") && betaStore.photos.hasPhoto("ivy"))
        #expect(alpha.assets.uploads.isEmpty && beta.assets.uploads.isEmpty)
        #expect(model.photoEditing?.faceAccountId == other.id)
    }

    @Test func lostSaveReplyKeepsPhotoAndAllowsExplicitRetry() async throws {
        let (gateway, store, model) = try await setup()
        gateway.loseNextConfigureReply()
        model.set { $0.color = "peach" }
        #expect(await model.save(model.draft) == false)
        #expect(model.notice != nil)
        #expect(store.photos.hasPhoto("ivy"))
        #expect(gateway.assets.uploads.isEmpty)
        #expect(gateway.revision("ivy", "dispatch-head") == 2)
        // No blind replay: an explicit retry discovers the already-committed revision through CAS.
        #expect(await model.save(model.draft) == false)
        #expect(model.revision == 2)
        #expect(store.photos.hasPhoto("ivy"))
        #expect(await model.save(model.draft))
        #expect(store.photos.hasPhoto("ivy"))
        #expect(gateway.assets.state.value.avatars["ivy"] == PhotoTest.photoA)
    }
    @Test func boundWriterKeepsTheSourcePhotoOnlyForColorChanges() async throws {
        let (_, _, source) = try await setup()
        var replacements = 0
        var colors: [HeadRecord] = []
        let model = EditHeadModel(bot: source.bot, description: nil, opened: source.opened) { _, revision in
            replacements += 1
            return revision + 1
        }
        model.bindPhoto(UIImage()) { record, revision in
            colors.append(record)
            #expect(revision == source.opened.revision)
            return revision + 1
        }
        model.pickColor("peach")
        #expect(model.previewShowsPhoto)
        #expect(await model.save(model.draft))
        #expect(colors.map(\.color) == ["peach"] && replacements == 0)
        model.set { $0.seed += 1 }
        #expect(!model.previewShowsPhoto)
        #expect(await model.save(model.draft))
        #expect(colors.count == 1 && replacements == 1)
    }
}
