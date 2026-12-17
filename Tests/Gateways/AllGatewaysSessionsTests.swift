import Foundation
import Testing
@testable import HermesHQNative

@Suite struct AllGatewaysSessionsTests {
    private func session(_ id: String, time: TimeInterval, pinned: Bool = false, running: Bool = false) -> SessionSummary {
        var row = SessionSummary(id: id, profile: "default", title: id, preview: "Example chat", lastActive: Date(timeIntervalSince1970: time), source: "desktop", unread: false, isRunning: running)
        row.pinned = pinned
        return row
    }
    private func source(_ owner: String, _ rows: [SessionSummary]) -> AllGatewaysSessions.Source {
        .init(accountId: owner, gatewayTitle: owner == "a" ? "Mac Studio" : "Cloud", sessions: rows)
    }
    @Test func orderingIsGlobalAndStableAcrossSourceOrder() {
        let a = source("a", [session("old", time: 1), session("tie", time: 10)])
        let b = source("b", [session("new", time: 20), session("tie", time: 10)])
        let rows = AllGatewaysSessions.rows([a, b])
        #expect(rows.map(\.session.id) == ["new", "tie", "tie", "old"])
        #expect(rows == AllGatewaysSessions.rows([b, a]))
    }
    @Test func sameSessionAndProfileIdsHaveDifferentOwners() {
        let rows = AllGatewaysSessions.rows([source("a", [session("same", time: 1)]), source("b", [session("same", time: 1)])])
        #expect(rows.count == 2)
        #expect(Set(rows.map(\.id)).count == 2)
        #expect(Set(rows.map(\.gatewayTitle)) == ["Mac Studio", "Cloud"])
    }
    @Test func independentPagesDeduplicateOnlyWithinTheirOwnerAndKeepNewerRows() {
        let old = session("same", time: 1), new = session("same", time: 30)
        let a = source("a", [old, session("older", time: 0)])
        let b = source("b", [old])
        let first = AllGatewaysSessions.rows([a, b])
        var deeper = a
        deeper.sessions += [old, new, session("deep", time: -1)]
        let second = AllGatewaysSessions.rows([deeper, b])
        #expect(first.count == 3)
        #expect(second.count == 4)
        #expect(Set(first.map(\.id)).isSubset(of: Set(second.map(\.id))))
        #expect(second.first?.session.lastActive == new.lastActive)
        #expect(second.filter { $0.accountId == "b" }.count == 1)
    }
    @Test func ownerFilterAndMergedSearchCannotLeakTheTwinProfile() {
        let sources = [source("a", [session("same", time: 1)]), source("b", [session("same", time: 1)])]
        #expect(AllGatewaysSessions.rows(sources, bot: .init(accountId: "b", profile: "default")).map(\.accountId) == ["b"])
        #expect(AllGatewaysSessions.rows(sources, query: "Cloud").map(\.accountId) == ["b"])
        #expect(AllGatewaysSessions.rows(sources, query: "Example").count == 2)
    }
    @Test func sectionsKeepActivePinnedAndDateBucketsWithoutCopies() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rows = AllGatewaysSessions.rows([source("a", [session("active", time: now.timeIntervalSince1970, pinned: true, running: true), session("pinned", time: 1, pinned: true), session("today", time: now.timeIntervalSince1970), session("earlier", time: 0)])])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let sections = AllGatewaysSessions.sections(rows, now: now, calendar: calendar)
        #expect(sections.map(\.id) == ["active", "pinned", "today", "none"])
        #expect(sections.flatMap(\.rows).count == 4)
    }
    @Test func signOutRemovingASourceRemovesOnlyItsRows() {
        let a = source("a", [session("same", time: 1)])
        let b = source("b", [session("same", time: 1)])
        #expect(AllGatewaysSessions.rows([a, b]).count == 2)
        #expect(AllGatewaysSessions.rows([b]).map(\.accountId) == ["b"])
    }
    @Test func rowOwnerCarriesTheAccountAndProfileNotJustTheSessionId() throws {
        let row = try #require(AllGatewaysSessions.rows([source("b", [session("same", time: 1)])]).first)
        #expect(row.owner == ScopedBotKey(accountId: "b", profile: "default"))
        #expect(row.owner != ScopedBotKey(accountId: "a", profile: "default"))
    }
}
