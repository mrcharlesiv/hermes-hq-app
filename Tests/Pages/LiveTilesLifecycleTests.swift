import Foundation
import Testing
import UIKit
import WebKit
@testable import HermesHQNative

@Suite(.serialized) @MainActor
struct LiveTilesLifecycleTests {
    @Test func lateReadCannotResurrectTileAfterBackgroundDrop() async {
        let fixture = Fixture()
        fixture.start()
        await fixture.waitForRead()
        fixture.active = false
        fixture.live.dropAll()
        fixture.finishRead()
        await fixture.settle()
        #expect(fixture.webs.isEmpty, "a suspended app must not create a replacement WKWebView")
        #expect(!fixture.live.isRunning(fixture.pin.id))
        fixture.active = true
        // The independent lifecycle observer must work even when the host throttles file catch-up.
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await fixture.waitForRead()
        fixture.finishRead()
        await fixture.settle()
        #expect(fixture.webs.count == 1)
    }

    @Test func inactiveCellReconfigurationDoesNotStartRead() async {
        let fixture = Fixture()
        fixture.active = false
        fixture.start()
        await fixture.settle()
        #expect(fixture.reads == 0)
        #expect(fixture.webs.isEmpty)
    }

    @Test func lateReadCannotResurrectTileAfterTabSwitch() async {
        let fixture = Fixture()
        fixture.start()
        await fixture.waitForRead()
        fixture.live.watch(false)
        fixture.finishRead()
        await fixture.settle()
        fixture.live.recoverVisible()
        #expect(fixture.webs.isEmpty)
    }

    @Test func obsoleteReadCannotClearNewForegroundRead() async {
        let fixture = Fixture()
        fixture.start()
        await fixture.waitForRead()
        fixture.active = false
        fixture.live.dropAll()
        fixture.active = true
        fixture.live.recoverVisible()
        await fixture.waitForRead(count: 2)
        fixture.finishRead(at: 0)  // cancelled loader deliberately ignores cancellation
        await fixture.settle()
        #expect(fixture.webs.isEmpty)
        fixture.start()
        await fixture.settle()
        #expect(fixture.reads == 2, "the obsolete completion must not remove the new in-flight entry")
        fixture.finishRead()
        await fixture.settle()
        #expect(fixture.webs.count == 1)
    }

    @Test func freshButUnfinishedNavigationIsRetriedOnCatchUp() async throws {
        let fixture = Fixture()
        let web = try await fixture.loadedFile()
        #expect(web.alpha == 0)
        #expect(web.loads == 1)
        let recovered = fixture.live.catchUp(olderThan: 600)
        #expect(recovered, "file age is not proof that its WebKit load completed")
        #expect(web.loads == 2)
        #expect(fixture.reads == 1, "reuse the local file instead of another network read")
        fixture.live.webView(web, didFinish: nil)
        _ = fixture.live.catchUp(olderThan: 600)
        #expect(web.loads == 2, "a successfully loaded tile is not reloaded on every catch-up")
        #expect(web.alpha == 1)
    }

    @Test func failuresStayRecoverableAndDroppedCallbacksAreIgnored() async throws {
        let fixture = Fixture()
        let web = try await fixture.loadedFile()
        fixture.live.webView(web, didFinish: nil)
        fixture.live.webView(web, didFailProvisionalNavigation: nil, withError: URLError(.networkConnectionLost))
        fixture.live.recoverVisible()
        #expect(web.loads == 2)
        fixture.live.webView(web, didFinish: nil)
        fixture.live.webView(web, didFail: nil, withError: URLError(.cannotLoadFromNetwork))
        fixture.live.recoverVisible()
        #expect(web.loads == 3)
        fixture.active = false
        fixture.live.dropAll()
        web.alpha = 0
        fixture.live.webView(web, didFinish: nil)
        #expect(web.alpha == 0, "an obsolete navigation cannot reveal a dropped web view")
    }

    @Test func terminationInBackgroundWaitsForActiveAndVisiblePage() async throws {
        let fixture = Fixture()
        let web = try await fixture.loadedFile()
        fixture.active = false
        fixture.live.webViewWebContentProcessDidTerminate(web)
        await fixture.settle()
        #expect(!fixture.live.isRunning(fixture.pin.id))
        #expect(fixture.reads == 1)
        fixture.active = true
        fixture.visible = false
        fixture.live.recoverVisible()
        await fixture.settle()
        #expect(fixture.reads == 1, "offscreen tiles must not wake WebKit")
        fixture.visible = true
        fixture.live.recoverVisible()
        await fixture.waitForRead()
        fixture.finishRead()
        await fixture.settle()
        #expect(fixture.webs.count == 2)
    }

    @Test func terminationWhileVisibleReplacesTheDeadView() async throws {
        let fixture = Fixture()
        let web = try await fixture.loadedFile()
        fixture.live.webViewWebContentProcessDidTerminate(web)
        await fixture.waitForRead()
        fixture.finishRead()
        await fixture.settle()
        #expect(fixture.webs.count == 2)
        #expect(fixture.live.isRunning(fixture.pin.id))
    }

    @Test func backgroundReloadAndThemeChangeWaitForReturn() async throws {
        let fixture = Fixture()
        let web = try await fixture.loadedFile()
        fixture.live.webView(web, didFinish: nil)
        fixture.active = false
        fixture.live.reload(fixture.pin.id)
        fixture.live.updateTheme(HTMLPageSheet.pageTraits(dark: true))
        await fixture.settle()
        #expect(fixture.reads == 1)
        #expect(web.loads == 1)
        fixture.active = true
        fixture.live.recoverVisible()
        await fixture.waitForRead()
        fixture.finishRead()
        await fixture.settle()
        #expect(web.loads == 2)
    }

    @Test func backgroundDropCannotRestartThroughCellCallback() async throws {
        let fixture = Fixture()
        _ = try await fixture.loadedFile()
        fixture.live.onChange = { [unowned fixture] _ in fixture.start() }
        fixture.active = false
        fixture.live.dropAll()
        await fixture.settle()
        #expect(fixture.reads == 1)
        #expect(fixture.webs.count == 1)
    }

    @Test func unfinishedRealWebViewLoadsOnReturn() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "tile-lifecycle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "tile.html")
        try Data("<!doctype html><meta charset=utf-8><title>Demo tile</title><body>Demo ready</body>".utf8).write(to: file)
        let fixture = Fixture()
        var web: WKWebView?
        let live = LiveTiles(host: fixture.host, canRun: { fixture.active }, loadFile: { _, _, _ in file },
                             makeWeb: { config in
                                 let made = WKWebView(frame: CGRect(x: 0, y: 0, width: 180, height: 180), configuration: config)
                                 web = made
                                 return made
                             }, pageHead: { _, _ in TileNames.head("<meta name=\"hq-tile-refresh\" content=\"30\">") })
        live.context = fixture.live.context
        live.pin = fixture.live.pin
        live.onScreen = fixture.live.onScreen
        live.watch(true)
        _ = live.view(for: fixture.pin, traits: HTMLPageSheet.pageTraits(dark: false))
        for _ in 0..<100 where web == nil { await Task.yield() }
        let realWeb = try #require(web)
        realWeb.stopLoading()   // deterministically leave the first load without didFinish
        fixture.active = false
        #expect(!live.recoverVisible())
        fixture.active = true
        #expect(live.recoverVisible())
        for _ in 0..<100 where realWeb.alpha == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(realWeb.alpha == 1)
        #expect(try await realWeb.evaluateJavaScript("document.readyState") as? String == "complete")
        #expect(try await realWeb.evaluateJavaScript("document.body.textContent") as? String == "Demo ready")
        live.watch(false)
    }

    private final class Fixture {
        let host = UIViewController()
        let pin = ArtifactPin(ArtifactRecord(id: "demo", kind: .file, value: "/demo/tile.html", href: "",
                                             label: "tile.html", sessionId: "s-demo", profile: "otto",
                                             sessionTitle: "Demo", timestamp: 1000))
        var active = true
        var visible = true
        var reads = 0
        var webs: [FakeWeb] = []
        var pending: [CheckedContinuation<URL, any Error>] = []
        lazy var live: LiveTiles = {
            let live = LiveTiles(host: host, canRun: { [unowned self] in active },
                                 loadFile: { [unowned self] _, _, _ in
                                     reads += 1
                                     return try await withCheckedThrowingContinuation { pending.append($0) }
                                 }, makeWeb: { [unowned self] config in
                                     let web = FakeWeb(frame: .zero, configuration: config)
                                     webs.append(web)
                                     return web
                                 }, pageHead: { _, _ in TileNames.head("<meta name=\"hq-tile-refresh\" content=\"30\">") })
            live.context = { _ in MediaContext(accountId: MediaContext.demoAccount, profile: "otto") }
            live.pin = { [unowned self] id in id == pin.id ? pin : nil }
            live.onScreen = { [unowned self] in visible ? [pin.id] : [] }
            return live
        }()
        func start() { live.watch(true); _ = live.view(for: pin, traits: HTMLPageSheet.pageTraits(dark: false)) }
        func waitForRead(count: Int = 1) async {
            for _ in 0..<100 where pending.count < count { await Task.yield() }
            #expect(pending.count >= count)
        }
        func finishRead(at index: Int = 0) {
            guard pending.indices.contains(index) else { Issue.record("no pending demo read"); return }
            pending.remove(at: index).resume(returning: URL(fileURLWithPath: "/demo/tile.html"))
        }
        func settle() async { for _ in 0..<30 { await Task.yield() } }
        func loadedFile() async throws -> FakeWeb {
            start()
            await waitForRead()
            finishRead()
            await settle()
            return try #require(webs.first)
        }
    }

    private final class FakeWeb: WKWebView {
        var loads = 0
        override func loadFileURL(_ URL: URL, allowingReadAccessTo readAccessURL: URL) -> WKNavigation? {
            loads += 1
            return nil
        }
        override func loadHTMLString(_ string: String, baseURL: URL?) -> WKNavigation? { nil }
    }
}
