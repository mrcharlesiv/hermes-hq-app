import Testing
@testable import HermesHQNative

@Suite("Reviewed team changes")
struct HQTeamChangeTests {
    private func team(_ members: [JSONValue] = ["ivy"]) throws -> HQChatTeam {
        try #require(HQChatTeam([
            "lead": "otto", "revision": "v1", "editable": true, "members": .array(members),
            "bots": [["id": "otto", "name": "Otto", "available": true], ["id": "ivy", "name": "Ivy", "available": true],
                     ["id": "wren", "name": "Wren", "available": true]],
            "tasks": [["id": "t1", "goal": "Compare beans", "bot": "ivy", "name": "Ivy", "status": "working"],
                      ["id": "t2", "goal": "Check frost", "bot": "ivy", "name": "Ivy", "status": "review"],
                      ["id": "t3", "goal": "Old", "bot": "ivy", "name": "Ivy", "status": "done"]]
        ]))
    }

    @Test func switchesStageOneChangeAndUndoItself() throws {
        let team = try self.team()
        let added = try #require(HQStagedTeam.toggling("wren", on: true, in: team, from: nil))
        #expect(added.members == ["ivy", "wren"])
        let swapped = try #require(HQStagedTeam.toggling("ivy", on: false, in: team, from: added))
        #expect(swapped.members == ["wren"])
        #expect(swapped.base == ["ivy"])
        let back = HQStagedTeam.toggling("ivy", on: true, in: team, from: swapped)
        #expect(HQStagedTeam.toggling("wren", on: false, in: team, from: back) == nil)
    }

    @Test func theReviewNamesWhatChangesAndWhatStops() throws {
        let team = try self.team()
        let staged = HQStagedTeam(base: ["ivy"], members: ["wren"])
        let review = HQTeamReview(team, staged)
        #expect(review.added == ["Wren"])
        #expect(review.removed == ["Ivy"])
        #expect(review.lead == "Otto")
        #expect(review.active.map(\.id) == ["t1", "t2"])
        #expect(review.params["revision"]?.string == "v1")
        #expect(review.params["members"]?.array?.compactMap(\.string) == ["wren"])
        #expect(review.params["active"]?.array?.compactMap(\.string) == ["t1", "t2"])
    }

    @Test func orderAloneIsNotAChange() {
        #expect(HQStagedTeam.same(["ivy", "wren"], ["wren", "ivy"]))
        #expect(!HQStagedTeam.same(["ivy"], ["wren"]))
        #expect(!HQStagedTeam.same(["ivy"], ["ivy", "wren"]))
    }
}
