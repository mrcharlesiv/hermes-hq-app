import Foundation

nonisolated extension ShareDestination {
    /// An actual name can look like a generated handle. Resolve this once per Bot for all its chats.
    static func ownerLabels(_ bots: [ShareBot]) -> [String] {
        let names = Dictionary(grouping: bots, by: { $0.name.lowercased() })
        var owners = bots.map { bot in
            names[bot.name.lowercased()]?.count == 1 ? bot.name : bot.name + " @" + bot.profile
        }
        let groups = Dictionary(grouping: owners.indices, by: { owners[$0].lowercased() })
        var used = Set(groups.keys)
        for group in groups.values where group.count > 1 {
            for index in group.sorted(by: { bots[$0].profile < bots[$1].profile }) {
                let bot = bots[index]
                owners[index] = reserve(bot.name + " [@" + bot.profile + "]", used: &used)
            }
        }
        return owners
    }

    /// Check the combined Send label too. A separator or generated chat suffix can be part of a literal title.
    static func distinctLabels(_ rows: [Self]) -> [Self] {
        let groups = Dictionary(grouping: rows.indices, by: { rows[$0].label.lowercased() })
        var used = Set(groups.keys)
        var result = rows
        for group in groups.values where group.count > 1 {
            let profiles = Dictionary(grouping: group, by: { rows[$0].bot.profile })
            for index in group.sorted(by: { rows[$0].id < rows[$1].id }) {
                let row = rows[index]
                let bot = row.bot
                let identifier = profiles[bot.profile]?.count == 1 || row.main ? "@" + bot.profile : bot.session
                let title = reserve(row.title + " [" + identifier + "]", prefix: row.owner + " · ", used: &used)
                result[index] = Self(bot: bot, owner: row.owner, title: title, pinned: row.pinned, main: row.main)
            }
        }
        return result
    }

    /// A literal label can even include our fallback. Reserve every original and each new label.
    private static func reserve(_ text: String, prefix: String = "", used: inout Set<String>) -> String {
        var candidate = text
        var number = 1
        while !used.insert((prefix + candidate).lowercased()).inserted {
            number += 1
            candidate = "\(text) #\(number)"
        }
        return candidate
    }
}
