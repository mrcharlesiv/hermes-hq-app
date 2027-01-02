import Foundation
import Testing
@testable import HermesWatch

@Suite("Watch unreachable gateway") struct WatchUnreachableTests {
    @Test func magicDNSNamesAreTailnet() {
        #expect(WatchTailnet.isTailnetHost("studio.tail1234.ts.net"))
        #expect(WatchTailnet.isTailnetHost("STUDIO.Tail1234.TS.NET."))
        #expect(!WatchTailnet.isTailnetHost("ts.net"))
        #expect(!WatchTailnet.isTailnetHost(".ts.net"))
        #expect(!WatchTailnet.isTailnetHost("studio.ts.net.example.com"))
        #expect(!WatchTailnet.isTailnetHost("notts.net"))
    }

    @Test func cgnatRangeEdges() {
        #expect(WatchTailnet.isTailnetHost("100.64.0.0"))
        #expect(WatchTailnet.isTailnetHost("100.64.0.1"))
        #expect(WatchTailnet.isTailnetHost("100.100.100.100"))
        #expect(WatchTailnet.isTailnetHost("100.127.255.255"))
        #expect(!WatchTailnet.isTailnetHost("100.63.255.255"))
        #expect(!WatchTailnet.isTailnetHost("100.128.0.0"))
        #expect(!WatchTailnet.isTailnetHost("101.64.0.1"))
        #expect(!WatchTailnet.isTailnetHost("10.0.0.5"))
        #expect(!WatchTailnet.isTailnetHost("192.168.1.20"))
    }

    @Test func malformedAndOtherHostsAreNot() {
        #expect(!WatchTailnet.isTailnetHost("100.64.1"))
        #expect(!WatchTailnet.isTailnetHost("100.64.0.1.5"))
        #expect(!WatchTailnet.isTailnetHost("100.64.0.256"))
        #expect(!WatchTailnet.isTailnetHost("100.64..1"))
        #expect(!WatchTailnet.isTailnetHost("100.64.0.-1"))
        #expect(!WatchTailnet.isTailnetHost("hermes.example.com"))
        #expect(!WatchTailnet.isTailnetHost("localhost"))
        #expect(!WatchTailnet.isTailnetHost(""))
        // IPv6, Tailscale's own fd7a:115c:a1e0::/48 included, stays false by the watch's rule.
        #expect(!WatchTailnet.isTailnetHost("fd7a:115c:a1e0::1"))
        #expect(!WatchTailnet.isTailnetHost("[fd7a:115c:a1e0::1]"))
        #expect(!WatchTailnet.isTailnetHost("::ffff:100.64.0.1"))
    }

    @Test func urlsAreReadByTheirHost() {
        #expect(WatchTailnet.isTailnet(URL(string: "https://studio.tail1234.ts.net:10000")!))
        #expect(WatchTailnet.isTailnet(URL(string: "http://100.101.102.103:9119/prefix")!))
        #expect(!WatchTailnet.isTailnet(URL(string: "https://hermes.example.com")!))
        #expect(!WatchTailnet.isTailnet(URL(string: "http://[fd7a:115c:a1e0::1]:9119")!))
    }

    @Test func noAnswerPicksTheWording() {
        #expect(WatchAppState.noAnswer(from: "studio.tail1234.ts.net") == .unreachableTailscale)
        #expect(WatchAppState.noAnswer(from: "100.90.1.2") == .unreachableTailscale)
        #expect(WatchAppState.noAnswer(from: "hermes.example.com") == .unreachable)
        #expect(WatchAppState.noAnswer(from: nil) == .unreachable)
        let tailnet = WatchAppState.unreachableTailscale.notice
        #expect(tailnet?.symbol == "iphone.radiowaves.left.and.right")
        #expect(tailnet?.title == "Can't reach this gateway")
        #expect(tailnet?.message == "It's only reachable through your iPhone (Tailscale). Keep your iPhone nearby.")
        #expect(tailnet?.action == .tryAgain)
        let other = WatchAppState.unreachable.notice
        #expect(other?.title == "Can't reach this gateway")
        #expect(other?.message == "Check your connection and try again.")
        #expect(other?.action?.title == "Try Again")
        // The no-gateway screens keep no button.
        #expect(WatchAppState.noGateway.notice?.action == nil)
        #expect(WatchAppState.sshOnly.notice?.action == nil)
    }

    @Test @MainActor func tryAgainWaitsOnceAndBringsTheBotsBack() async throws {
        let source = DemoWatchConversationSource()
        source.reconnectDelay = .milliseconds(200)
        let store = WatchStore(source: source)
        store.gatewayDidNotAnswer(host: "studio.tail1234.ts.net")
        #expect(store.appState == .unreachableTailscale)
        store.tryAgain()
        #expect(store.retryPhase == .trying)
        store.tryAgain()   // a second tap while asking does nothing
        try await Task.sleep(for: .milliseconds(600))
        #expect(store.retryPhase == .idle)
        #expect(store.appState == .bots)
    }

    @Test @MainActor func noAnswerAgainKeepsTheScreen() async throws {
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .bots)
        store.gatewayDidNotAnswer(host: "hermes.example.com")
        #expect(store.appState == .unreachable)
        store.tryAgain()
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.retryPhase == .idle)
        #expect(store.appState == .unreachable)
    }

    @Test @MainActor func tryAgainDoesNothingOffTheUnreachableScreens() {
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway)
        store.tryAgain()
        #expect(store.retryPhase == .idle)
        #expect(store.appState == .noGateway)
    }

    @Test @MainActor func debugUnreachableScreens() {
        #expect(WatchStore.launch(arguments: ["-WatchDemoScreen", "unreachable"]).appState == .unreachable)
        #expect(WatchStore.launch(arguments: ["-WatchDemoScreen", "unreachableTailscale"]).appState == .unreachableTailscale)
    }
}
