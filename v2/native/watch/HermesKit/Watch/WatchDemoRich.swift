import Foundation

// Made-up chat for `-WatchDemoScreen rich…` (DEBUG captures) and the layout tests: every kind of block the watch draws,
// a few cards, and one it doesn't. example.com only.

nonisolated enum WatchDemoRich {
    static let chat: [WatchMessage] = [
        .init(id: "rich-user", isUser: true, text: "Give me the trail guide."),
        .init(id: "rich-1", isUser: false, text: """
        # Trail guide

        Start early and read the **short notes** below. Maps: https://example.com/maps/ridge and the [rules](https://example.com/rules).

        ## Pack list
        - Water, 2 litres
        - A light layer
          - Rain shell
        1. Park at the gate
        2. Follow the blue marks

        ```swift
        let loop = Trail(name: "Ridge", km: 6.4)
        print(loop.estimate(pace: 5.5))
        ```

        > Check the weather before you leave. Paths close after storms.

        ---
        """),
        .init(id: "rich-2", isUser: false, text: """
        | Day | Plan |
        | --- | ---: |
        | Saturday | Ridge walk |
        | Sunday | Garden |

        $$ t = d / v $$
        """),
        .init(id: "rich-wide", isUser: false, text: """
        Hours by site:

        | Site | Open | Close | Fee | Notes |
        | --- | --- | --- | --- | --- |
        | North gate | 07:00 | 19:00 | Free | Dogs on lead |
        | Visitor hall | 09:00 | 17:00 | $4 | Maps sold here |
        | Lake hut | 10:00 | 16:00 | $2 | Closed in winter |
        """),
        WatchMessage(id: "rich-cards", isUser: false, text: "Three things came in while you were out.", cards: [
            WatchCard(kind: .alert, title: "Dana Example", subtitle: "#trail-team", detail: "Can you confirm the Saturday meeting point before noon?",
                      trailing: "11:03", label: "Slack"),
            WatchCard(kind: .draft, title: "Saturday meeting point", subtitle: "To dana@example.com",
                      detail: "Hi Dana, the north gate at 8:00 works for me. See you there.", label: "Draft · Email"),
            WatchCard(kind: .product, title: "Trail Runner 2", subtitle: "Example Outfitters", detail: "4.5★", trailing: "$129.99", label: "Product"),
            WatchCard(kind: .flight, title: "SFO → JFK", subtitle: "Example Air EX 12", detail: "08:10 → 16:40 · 5h 30m · Nonstop",
                      trailing: "$240", label: "Flight"),
            WatchCard(kind: .hotel, title: "Example Inn", subtitle: "Old Town", detail: "8.6★", trailing: "€120/night", label: "Hotel")
        ]),
        WatchMessage(id: "rich-unsupported", isUser: false, text: """
        Here is the flow:

        ```mermaid
        graph TD; Gate-->Ridge; Ridge-->Lake
        ```
        """, cards: [.unsupported("Order")])
    ]
}
