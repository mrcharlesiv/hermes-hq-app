import Foundation

// Made-up chat for `-WatchDemoScreen heavy` (DEBUG, the watch chat's performance check, #1149 v5): a bot with few but
// very long answers, 3,000 to 10,000 characters of Markdown each, with headings, lists, tables, code, quotes and
// links. Deterministic, example.com only.

nonisolated enum WatchDemoHeavy {
    /// Messages in the chat: every sixth is a short question, the rest long answers.
    static let count = 30

    static func chat(count: Int = count) -> [WatchMessage] {
        (1...max(count, 1)).map { n in
            n % 6 == 1
                ? WatchMessage(id: "heavy-\(n)", isUser: true, text: question(n))
                : WatchMessage(id: "heavy-\(n)", isUser: false, text: answer(n))
        }
    }

    /// How long answer `n` grows: 3,000 to 10,000 characters, spread over the chat.
    static func target(_ n: Int) -> Int { 3_000 + (n * 2_311) % 7_001 }

    static func question(_ n: Int) -> String {
        "Part \(n): write up the whole trail plan again, with the tables and the scripts."
    }

    static func answer(_ n: Int) -> String {
        var text = "# Trail report \(n)\n\nHere is the **full write-up** for part \(n), as asked.\n\n"
        var section = 0
        while text.utf8.count < target(n) {
            text += Self.section(n, section) + "\n\n"
            section += 1
        }
        return text
    }

    private static let places = ["North gate", "Visitor hall", "Lake hut", "Ridge top", "Old mill", "Pine camp",
                                 "River ford", "Quarry view", "Birch hollow", "Signal hill"]
    private static let gear = ["water, 2 litres", "a light layer", "rain shell", "map and compass", "head torch",
                               "first-aid kit", "snacks for two stops", "sun hat", "spare socks", "notebook"]

    private static func place(_ n: Int, _ k: Int) -> String { places[(n * 3 + k) % places.count] }

    private static func section(_ n: Int, _ s: Int) -> String {
        let here = place(n, s)
        switch s % 6 {
        case 0:
            return """
            ## \(here)

            Start at **\(here)** a little after seven, while the path is still in shade. The first stretch climbs \
            gently through *mixed woodland*; keep to the `blue` marks and ignore the forestry tracks that branch off \
            to the left. After about \(2 + s % 3) km the trees open onto a meadow with a bench and a view over the \
            valley, a good place for the first stop. The notes on the [trail page](https://example.com/trails/\(n)/\(s)) \
            list the seasonal closures, and https://example.com/weather/ridge has the morning forecast.

            From the meadow the path turns ~~east~~ north along the stream. In wet weather the stones by the ford are \
            slippery, so cross at the footbridge a hundred metres upstream instead. Count on \(40 + s * 5) minutes to \
            the next junction at an easy pace, more with a heavy pack.
            """
        case 1:
            let items = (0..<(6 + s % 5)).map { k -> String in
                let item = gear[(n + k) % gear.count]
                return k % 3 == 2 ? "  - \(item), packed at the top" : "- \(item)"
            }
            return "### Pack list\n\n" + items.joined(separator: "\n") + "\n- [x] boots checked\n- [ ] permit printed"
        case 2:
            let wide = (n + s) % 2 == 0
            let rows = (0..<(6 + (n + s) % 7)).map { k -> String in
                let stop = place(n, k + s)
                return wide
                    ? "| \(stop) | 0\(7 + k % 3):\(k % 2 == 0 ? "00" : "30") | \(1 + k % 4).\(k % 10) km | \(k % 3 == 0 ? "Free" : "$\(k + 1)") | \(k % 2 == 0 ? "Water tap" : "No shelter") |"
                    : "| \(stop) | \(1 + k % 4).\(k % 10) km | \(k % 2 == 0 ? "Easy" : "Steady climb") |"
            }
            let head = wide ? "| Stop | Opens | Distance | Fee | Notes |\n| --- | --- | ---: | --- | --- |"
                            : "| Stop | Distance | Terrain |\n| --- | ---: | --- |"
            return "Stops on this leg:\n\n" + head + "\n" + rows.joined(separator: "\n")
        case 3:
            let lines = (0..<(14 + (n * s) % 20)).map { k -> String in
                switch k % 5 {
                case 0: return "let leg\(k) = Leg(from: \"\(place(n, k))\", to: \"\(place(n, k + 1))\", km: \(1 + k % 4).\(k % 10))"
                case 1: return "    .adding(stop: Stop(name: \"Bench \(k)\", minutes: \(5 + k % 10)))"
                case 2: return "if leg\(k - 2).climb > 120 { plan.addBreak(after: leg\(k - 2), minutes: 10) }"
                case 3: return "// pace \(4 + k % 3).\(k % 10) km/h on the flat, slower on the steps after the ford"
                default: return "print(plan.estimate(pace: \(5 + k % 2).\(k % 10)), separator: \", \")"
                }
            }
            return "```swift\n" + lines.joined(separator: "\n") + "\n```"
        case 4:
            return """
            > [!NOTE]
            > Paths near \(here) close after storms. Check the board at the car park before you set off, and turn \
            back if the stream is over the stepping stones.

            1. Park at \(place(n, s + 1))
            2. Follow the blue marks to \(here)
            3. Take the left fork at the cairn
            4. Return by the lower path along the lake
            """
        default:
            return """
            More reading: [maps](https://example.com/maps/\(n)), [bus times](https://example.com/bus/\(s)) and \
            https://example.com/huts/\(here.lowercased().replacingOccurrences(of: " ", with: "-")).

            ---
            """
        }
    }
}
