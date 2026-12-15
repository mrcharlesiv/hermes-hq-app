// Limits uses the same direction as the sheet, without changing which allowance warns or leads.
import Foundation
import SwiftUI
import Testing
import XCTest
@testable import HermesHQNative

@Suite("Usage & Limits · direction")
struct UsageLimitsDirectionTests {
    @Test(arguments: UsageBarDirection.allCases)
    func wordsAndVoiceOverFollowDirection(_ direction: UsageBarDirection) {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let glance = UsageGlance(title: "Session", left: 0.84, resetsAt: nil, provider: "Claude", level: .fine)
        let expected = direction == .left ? "84% left" : "16% used"
        #expect(glance.line(now: now, direction: direction) == "Session \(expected)")
        for size in QuickTileSize.allCases {
            #expect(LimitsTileWords.spoken(glances: [glance], size: size, dimmed: false, loading: false,
                                          online: true, now: now, direction: direction) == "Claude. Session \(expected)")
        }
        #expect(abs(direction.fill(left: glance.left) - (direction == .left ? 0.84 : 0.16)) < 0.00001)
    }

    @Test(arguments: UsageBarDirection.allCases)
    func resetAndEmptyStateDoNotChange(_ direction: UsageBarDirection) {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let glance = UsageGlance(title: "Session", left: 0.84, resetsAt: now.addingTimeInterval(3600), provider: "Claude", level: .fine)
        #expect(glance.line(now: now, direction: direction).contains(" · resets "))
        #expect(LimitsTileWords.spoken(glances: [], size: .small, dimmed: false, loading: true, online: true,
                                      now: now, direction: direction) == LimitsTileWords.loading)
    }

    @Test(arguments: UsageBarDirection.allCases)
    func everyVisibleAllowanceUsesDirectionAndKeepsItsWarning(_ direction: UsageBarDirection) {
        let gauges = [UsageGauge(id: "session", title: "Session", left: 0.84), UsageGauge(id: "weekly", title: "Weekly", left: 0.06)]
        let blocks = [UsageBlock(id: "anthropic", provider: "anthropic", title: "Claude", account: nil,
                                 current: true, gauges: gauges, notes: [])]
        let glances = UsageGlances.all(blocks)
        #expect(glances.map(\.title) == ["Weekly", "Session"])
        #expect(glances.map(\.level) == [.low, .fine])
        let said = LimitsTileWords.spoken(glances: glances, size: .wide, dimmed: false, loading: false, online: true,
                                         now: Date(), direction: direction)
        #expect(said.contains(direction == .left ? "Weekly 6% left" : "Weekly 94% used"))
        #expect(said.contains(direction == .left ? "Session 84% left" : "Session 16% used"))
    }
}

@MainActor @Suite("Usage & Limits · More subtitle", .serialized)
struct UsageLimitsMoreRowTests {
    @Test(arguments: UsageBarDirection.allCases)
    func cachedSubtitleFollowsDirection(_ direction: UsageBarDirection) throws {
        let services = FakeAppServices()
        let client = FakeGatewayClient()
        let account = GatewayAccount(id: "limits-subtitle-\(UUID().uuidString)", baseURL: URL(string: "http://127.0.0.1:9734")!,
                                     kind: .password, username: "tester", label: "fixture")
        let context = MorePages.Context(services: services, pages: services, client: client, account: account,
                                        makeChat: { _ in UIViewController() })
        #expect(UsageLimitsLauncher.subtitle(context: context, direction: direction) == nil)
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"model":"claude-sonnet-5-5","provider":"anthropic","providers":[
          {"slug":"anthropic","name":"Anthropic","authenticated":true,"models":["claude-sonnet-5-5"],
           "usage":{"windows":[{"label":"Session","used_percent":16}]}}]}
        """.utf8))
        let key = ModelCatalogCache.Key(account: account.id, profile: UsageLimitsLauncher.glanceProfile(context: context), scope: "global")
        ModelCatalogCache.shared.store(ModelOptions(json: answer), for: key)
        #expect(UsageLimitsLauncher.subtitle(context: context, direction: direction) ==
                (direction == .left ? "Session 84% left" : "Session 16% used"))
        #expect(client.calls("model.options").isEmpty)
        #expect(MoreTileDetails.changeNotifications.contains(UsageBarDirection.didChange))
        #expect(MoreTileDetails.changeNotifications.contains(ModelCatalogCache.didStore))
    }
}

/// The shipping Favorites card, rendered on the fresh simulator with invented plan data only.
nonisolated final class UsageLimitsDirectionSnapshotTests: XCTestCase {
    @MainActor func testShowUsedTile() async throws {
        let saved = UsageBarDirection.chosen
        defer { UsageBarDirection.chosen = saved }
        UsageBarDirection.chosen = .used
        let client = FakeGatewayClient()
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"model":"claude-sonnet-5-5","provider":"anthropic","providers":[
          {"slug":"anthropic","name":"Anthropic","authenticated":true,"models":["claude-sonnet-5-5"],
           "usage":{"windows":[{"label":"Session","used_percent":16}]}}]}
        """.utf8))
        client.onCall { _, _ in answer }
        let model = FavoritesLiveModel()
        await model.loadLimits(force: true, source: .init(account: "fixture-limits-direction", profile: "default",
                                                         client: client, isOnline: { true }))
        XCTAssertEqual(model.limitsGlances.count, 1)
        let tile = QuickTile(kind: .limits, size: .small)
        let host = UIHostingController(rootView: FavoriteLimitsCard(tile: tile, model: model, size: .small, dimmed: false)
            .frame(width: 180, height: 190)
            .background(Color.hqFill3, in: RoundedRectangle(cornerRadius: 18))
            .padding(24))
        host.safeAreaRegions = []   // A tile capture has no phone notch or home-indicator inset.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 228, height: 238)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let data = try XCTUnwrap(image.jpegData(compressionQuality: 0.95))
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.jpeg")
        attachment.name = "limits-tile-used.jpg"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
