import SwiftUI

/// Member switches kept on this device until they are reviewed. `base` is the team they started from.
nonisolated struct HQStagedTeam: Equatable, Sendable {
    let base: [String]
    let members: [String]

    static func same(_ a: [String], _ b: [String]) -> Bool { a.count == b.count && Set(a) == Set(b) }

    /// Nothing is left to review once the switches are back where they started.
    static func toggling(_ id: String, on: Bool, in team: HQChatTeam, from staged: Self?) -> Self? {
        let base = staged?.base ?? team.members
        let kept = (staged?.members ?? base).filter { $0 != id }
        let members = on ? kept + [id] : kept
        return same(base, members) ? nil : Self(base: base, members: members)
    }
}

/// What the person is shown and agrees to. A later change on the computer is refused instead of joining this.
nonisolated struct HQTeamReview: Identifiable, Sendable {
    let id = UUID()
    let revision: String
    let members: [String]
    let active: [HQChatTeam.Assignment]
    let added: [String]
    let removed: [String]
    let lead: String

    init(_ team: HQChatTeam, _ staged: HQStagedTeam) {
        func name(_ id: String) -> String { team.bots.first { $0.id == id }?.name ?? id }
        revision = team.revision
        members = staged.members
        active = team.tasks.filter(\.live)
        added = staged.members.filter { !team.members.contains($0) }.map(name)
        removed = team.members.filter { !staged.members.contains($0) }.map(name)
        lead = name(team.lead)
    }

    var params: [String: JSONValue] {
        ["revision": .string(revision), "members": .array(members.map { .string($0) }),
         "active": .array(active.map { .string($0.id) })]
    }
}

struct HQTeamReviewPage: View {
    let review: HQTeamReview
    let chat: String
    let apply: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(review.added, id: \.self) { Text(HQMacWords.fill("Add %@", $0)) }
                    ForEach(review.removed, id: \.self) { Text(HQMacWords.fill("Remove %@", $0)) }
                } header: {
                    Text(HQMacWords.fill("Change the team in %@?", chat)).textCase(nil)
                } footer: {
                    Text(HQMacWords.fill("The new team can’t see earlier assignments or reports. You and %@ still see them in this chat.", review.lead))
                }
                if !review.active.isEmpty {
                    Section(review.active.count == 1 ? hqText("This stops 1 assignment")
                            : HQMacWords.fill("This stops %@ assignments", String(review.active.count))) {
                        ForEach(review.active) { task in
                            VStack(alignment: .leading) {
                                Text(task.owner + " · " + task.state).font(Font.hq(.headline))
                                Text(task.goal)
                            }
                        }
                    }
                }
                Section {
                    Button(hqText(review.active.isEmpty ? "Change team" : "Stop work and change team"),
                           role: review.active.isEmpty ? nil : .destructive) {
                        dismiss()
                        apply()
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("hq-team.apply")
                }
            }
            .hqGroupedPage()
            .navigationTitle(hqText("Review changes"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(hqText("Cancel")) { dismiss() } } }
        }
    }
}
