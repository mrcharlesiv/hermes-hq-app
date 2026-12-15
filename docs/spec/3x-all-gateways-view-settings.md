# All Gateways: one set of view settings and a stable section order

While All Gateways is on, a page with a section per gateway has **one set of view settings for the whole page** (Bots:
Show, Activity, Sort By, Group By, Pinned Bots, Chats Under Bots). It is saved on the device under the page's own key
(`hqn.allGateways.view.<page>`), never the focused gateway's settings, and a focus change never alters it. The page's
Filter menu reads and writes it. It is seeded once from the settings in use (the focused gateway's) when it doesn't
exist yet, and only once the focused gateway's Sort By is known. Exception: Sort By › Manual, where each section keeps
its own gateway's manual order. One gateway mode is unchanged (each gateway its own settings). The section order stays
put across focus changes too. Sessions, Tasks, Tiles and later section pages take the same rule as they get sections.

## 1. What changes

- `AllGatewaysViewSettings<Settings>` (`HermesKit/Gateways/AllGatewaysViewSettings.swift`): a page's set, JSON under
  `hqn.allGateways.view.<page>`. `current(seed:)` reads it, seeding it the first time from the settings in use;
  `update(seed:_:)` is the Filter menu's write (`AllGatewaysView.didChange`, the page as object). A page brings its own
  `Settings` type; one that a newer build saved and this one can't fully read keeps what it knows.
- Bots: `BotsViewSettings` and `BotsView` (`App/Bots/BotsBarModel.swift`). Every read and write of Show, Activity,
  Sort By, Group By, Pinned Bots and Chats Under Bots (the list, its Filter menu, `BotsOrganizer`, the unified roster)
  goes through `BotsView`: the shared set while All Gateways is in effect, else today's places (Show and Activity for the
  session, Group By, Pinned Bots and Chats Under Bots on the device, Sort By on the gateway's `BotStore.rowsManual`).
  Before this the Filter menu's Sort By read and wrote the focused gateway's store, so a cross-gateway open changed it.
- Sort By and Group By reach `GatewayRosterBuilder.build(sort:groupBy:)`: Recent Activity orders every section by
  recency; Manual keeps each gateway's own order as it arrives (its saved row order, or its layout); Group By › None
  lists by activity even under Manual, as the one-gateway list's None does. A gateway section has no user-section
  sub-headers yet, so Sections with Recent Activity lists by recency too (#1254). Without a shared set (`nil`) each
  gateway's own Sort By applies, as #1254 built it.
- A bot's own Chats Under choice from its hold menu still wins over the page's (it is per bot, not a view setting).
- The section order: the saved accounts are most recently used first (`SavedAccounts.select` puts the gateway in use
  on top), so a gateway missing from `hqn.gatewayGroups.order` (all of them until someone reordered) jumped to the top
  on every focus. `GatewayGroupPrefs.settle` (`GatewaySectionOrder.settledOrder`) now saves every listed gateway into the order the first time the unified
  roster is built (new ones last), quietly, so a focus never reorders the sections.
- Tests: `Tests/Gateways/AllGatewaysViewSettingsTests.swift` (seeded once, unchanged by a focus switch, the menu's
  writes land in the shared set and not the gateway's, the shared Sort By in the builder, the order across a focus).
