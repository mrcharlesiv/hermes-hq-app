import Foundation
import Testing
@testable import HermesWatch

@Suite("Watch first screen") struct WatchAppStateTests {
    @Test func noGatewayFromThePhoneShowsTheNotice() {
        #expect(WatchAppState.launch(gateways: []) == .noGateway)
        let notice = WatchAppState.noGateway.notice
        #expect(notice?.symbol == "iphone")
        #expect(notice?.title == "Open HQ on your iPhone")
        #expect(notice?.message == "Your bots will show up here.")
    }

    @Test func onlySSHGatewaysGetTheirOwnSentence() {
        #expect(WatchAppState.launch(gateways: [.sshOnPhone]) == .sshOnly)
        #expect(WatchAppState.launch(gateways: [.sshOnPhone, .sshOnPhone]) == .sshOnly)
        #expect(WatchAppState.sshOnly.notice?.message
                == "This gateway can't be used on Apple Watch.")
    }

    @Test func aUsableGatewayShowsTheBots() {
        #expect(WatchAppState.launch(gateways: [.direct]) == .bots)
        #expect(WatchAppState.launch(gateways: [.sshOnPhone, .direct]) == .bots)
        #expect(WatchAppState.bots.notice == nil)
    }

    @Test @MainActor func aPlainLaunchHasNoGatewayAndNoDemoData() {
        let store = WatchStore.launch(arguments: [])
        #expect(store.appState == .noGateway)
        #expect(store.bots.isEmpty)
        #expect(store.environmentName.isEmpty)
    }

    @Test @MainActor func debugScreensPickTheirState() {
        #expect(WatchStore.launch(arguments: ["-WatchDemoScreen", "empty"]).appState == .noGateway)
        #expect(WatchStore.launch(arguments: ["-WatchDemoScreen", "emptySSH"]).appState == .sshOnly)
        let demo = WatchStore.launch(arguments: ["-WatchDemoScreen", "bots"])
        #expect(demo.appState == .bots)
        #expect(demo.environmentName == "Demo")
        #expect(WatchStore.launch(arguments: ["-WatchDemoScreen", "chat"]).appState == .bots)
        // The sign-in preview is gone: its old seam is just an unknown screen now.
        #expect(WatchDemoScreen(arguments: ["-WatchDemoScreen", "signin"]) == nil)
        #expect(WatchStore.launch(arguments: ["-WatchDemoScreen", "signin"]).appState == .noGateway)
        #expect(WatchDemoScreen(arguments: ["-WatchDemoScreen"]) == nil)
    }
}
