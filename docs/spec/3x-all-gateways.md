# All Gateways: pages, sections and the gateway selectors

Status: phase 1 in progress (branch `feat/all-gateways-phase1`, which carries the open PRs #1249, #1253, #1259, #1266 and #1267).
The decisions below were proposed by a contributor; the owner has not signed them off yet.
Supersedes the "one gateway at a time, no All Gateways" decisions in `3x-botslist.md` §17 and `3x-groups.md` D2 for
devices where All Gateways is on.

All Gateways (Settings › Gateways, or the Mac sidebar's foot) lists every saved Hermes gateway at once. One gateway is
still "in use" at a time (its client is `AppModel.client`; the others stay connected in `MultiGatewayPool`), and opening
a chat on another gateway focuses that one (`AppModel.focusGatewayForUnifiedOpen`). OpenClaw gateways are never part
of it.

## 1. Decisions (proposed by a contributor, for the owner to confirm)

| # | Decision |
|---|---|
| D1 | One section order for every page, saved on the device (`GatewayGroupPrefs.order`, `hqn.gatewayGroups.order`). It can be changed from any page's section header: Move Up / Move Down in the header menu, the same two as VoiceOver actions, and on the Mac by dragging a header onto another's place (`GatewayGroupPrefs.move(_:to:among:)`). |
| D2 | A section's fold is saved per page (`GatewayPageState.collapsedKey`: `hqn.gatewayGroups.collapsed.<page>`; Bots keeps `hqn.gatewayGroups.collapsed`). |
| D3 | While All Gateways is on, a page's gateway selector filters **that page only**: All Gateways (sections) or one gateway. It never switches the whole app and never turns All Gateways off. Switching the whole app stays in the sidebar's foot and in Settings. |
| D4 | Pages that can't take sections share one "pages gateway": the gateway their one-gateway selector picks, the one the Mac's "Tools · *Gateway*" heading names. Opening a chat on another gateway does not move it (see §6 for what phase 1 does). |
| D5 | While All Gateways is on, the places (Settings › Tabs order, the sidebar's separators, the iPhone bar) follow one layout for every Hermes gateway (`SidebarLayout.unifiedId`, `hqn.tabOrder.all-gateways`, as the workspace tabs' `WorkspaceTabList.unifiedStorageKey`). It starts once as the gateway in use's layout. With All Gateways off each gateway's own layout comes back. |
| D9 | A gateway that is offline, sleeping, signed out or not set up always keeps its section header with its status dot, and one row under it with what to do (Reconnect, Wake Gateway, Sign In Again…; "Connecting…" while it connects). **Phase 1: no page draws that row yet** (it is only in the sections building block and its tests, and the scaffold branch's demo); Bots keeps its own header with the status dot and offers the same actions in the header menu. |
| D10 | While All Gateways is on, a page with gateway sections has **one set of view settings for the whole page** (Bots: Show, Activity, Sort By, Group By, Pinned Bots, Chats Under Bots). It is saved on the device under the page's own key (`hqn.allGateways.view.<page>`), never the focused gateway's settings, and a focus change never alters it. The page's Filter menu reads and writes it. It is seeded once from the settings in use (the focused gateway's) when it doesn't exist yet. No per-gateway exceptions, except Sort By › Manual: each section keeps its own gateway's manual order. One gateway mode is unchanged (each gateway its own settings). The section order (D1) stays put across focus changes too. Sessions, Tasks, Tiles and later section pages take the same rule as they get sections. |
| D11 | A sections page's selector can offer a third choice, **All in One List**: every gateway's items merged into one list with no gateway sections, each row labelled with its gateway. It is the page's own choice like D3's filter, beside its D10 settings. Only pages that draw it offer it; one-gateway pages never do. |

## 2. The selectors (proposed 2026-12-14)

| Where | One gateway mode | All Gateways mode |
|---|---|---|
| Sidebar foot (Mac) and Settings › Gateways | The app's mode: All Gateways, or one gateway (= the whole app on it, as before). Add Gateway…, Manage Gateways… | Same: the app's mode. |
| Page top, a page that takes sections (Bots; Sessions, New Chat, Tasks, Tiles in phase 2) | **No page selector.** The title is the gateway switcher it always was (a button opening the gateway menu, id `gateway-switcher`); one gateway mode is unchanged. | **All Gateways** (sections) plus each Hermes gateway (that page shows only that one). The page's own filter (D3). **All in One List** too on a page that draws it (D11, phase 2). |
| Page top, a page that shows one gateway (Terminal, Files, Changes, Kanban, Star Map, Spawn Tree, Settings and the Gateway page, Messaging, Marketplace / Capabilities / Connectors, plugin pages, Import Sessions; Jobs and More) | **No page selector.** Jobs, More and Kanban keep the gateway switcher they had; a page tab shows nothing. | **Phase 1: the same switcher as in one gateway mode** (its gateway menu). Phase 2: each Hermes gateway only, **no All Gateways item**; the pick is the shared pages gateway (D4). |

Rules:

1. The foot and Settings hold the global mode. One gateway means the whole app is on that gateway.
2. A page's own selector exists only while All Gateways is in effect (two or more Hermes gateways saved, a Hermes one in
   use), and in phase 1 only on a sections page (Bots). `GatewayPageSelector.isShown(_:allGatewaysInEffect:)`.
   Everywhere else the title is the gateway switcher it always was.
3. A sections page offers All Gateways plus each gateway. `GatewayPageSelector.items(.sections, …)`.
4. A one-gateway page will offer each gateway only (`GatewayPageSelector.items(.single, …)`), moving that page's
   gateway and nothing else (D3, D4). Until phase 2 draws that, it keeps the switcher: a pick there would switch the
   whole app and contradict D3.
5. A sections page that draws All in One List (D11) offers it between All Gateways and the gateways:
   `GatewayPageSelector.items(.sections, …, mergedList: true)`, `GatewayTitleSwitcher(mergedList:)`. No page draws it
   in phase 1, so no menu shows it yet; a saved One List on a page that doesn't draw it shows the sections.
6. Bots is the one page with its own selector in phase 1. Before this change its title menu was the global switcher: it
   offered "All Gateways" whenever two Hermes gateways were saved, also in one gateway mode, and picking a gateway
   turned All Gateways off. Now, in one gateway mode, every page's title is the switcher exactly as before (the
   gateway menu, `GatewayTitleSwitcher.menuContent()`, id `gateway-switcher`); in All Gateways mode the Bots title
   filters the Bots page only.

A page's line names what the page shows: "All Gateways" only on a sections page showing sections. Sessions said "All
Gateways" while it listed one gateway; until it takes sections (phase 2) it is a one-gateway page and names that gateway.

Where the line goes: under the page's large or inline title (the Bots list, Sessions); under a centred title on an
iPhone page whose title is never large (Files, Changes: `subtitleView`); on the Mac, a place's first page leads its bar
with its title or its own items (Tasks' view picker, Files' name and bot pop-up) and draws no large subtitle, so the
line is a bar item after them (`MacPlaceTitle.setSelector`), put back at once when the page sets its items again.

The page menus hold only these choices. Add Gateway…, Hermes Cloud…, Manage Agent and Manage Gateways… stay in the
foot's menu and in Settings. On the iPhone and iPad (no sidebar foot) the app's mode is changed in Settings › Gateways.

## 3. The gateway sections building block

- `HermesKit/Gateways/GatewaySections.swift` (pure, unit-tested in `Tests/Gateways/GatewaySectionsTests.swift`):
  `GatewaySections.build` (shared order, the page's folds and filter, Move Up / Move Down availability over the whole
  order), `GatewaySection` (header facts, the D9 action, the spoken line), `GatewayPageFilter`, `GatewayPageState`
  (per-page folds and filter, `GatewayPageState.didChange` with the page as object), `GatewayPageSelector` (§2's rules)
  and `UnifiedGatewayRoster.filtered(to:)`.
- Not in phase 1 (kept on `feat/all-gateways-phase2-scaffold` until a page uses them): `GatewaySectionsSource` (the
  sections for one page, rebuilt on pool, focus, mode, order and page-state changes), `GatewayPageAdapter` (a
  `PagesServices` for one gateway, so a page can be built for a gateway other than the one in use) and the section
  headers in UIKit and SwiftUI (`GatewaySectionHeaderView`, `GatewaySectionHeader`; header menu, drag to reorder on the
  Mac, VoiceOver actions). The header menu itself (`AppModel.gatewayHeaderMenu`) is used by Bots.
- Bots keeps its own header (`BotSectionHeaderView` and the Mac sidebar's `MacSidebarHeading`) in phase 1: it already
  draws the same facts and uses the same menu, and moving the busiest list onto a new header is phase 2 work with its
  own screenshots. It does take the page filter (D3) and reorders the shared order (D1) the same three ways: Move Up /
  Move Down in the header menu, the same two as VoiceOver actions, and on the Mac a header dragged onto another
  gateway's section (the Bots list, `BotsOrganizer`'s gateway drag, and the sidebar's headings,
  `MacSidebar.gatewayLanding`).

## 3a. One set of view settings per page (D10)

- `AllGatewaysViewSettings<Settings>` (`HermesKit/Gateways/GatewaySections.swift`): a page's set, JSON under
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
  on every focus. `GatewayGroupPrefs.settle` now saves every listed gateway into the order the first time the unified
  roster is built (new ones last), quietly, so a focus never reorders the sections.
- Tests: `Tests/Gateways/AllGatewaysViewSettingsTests.swift` (seeded once, unchanged by a focus switch, the menu's
  writes land in the shared set and not the gateway's, the shared Sort By in the builder, the order across a focus,
  D11's selector items).

## 3b. All in One List (D11)

Modelled in phase 1 (`GatewayPageFilter.merged`, stored as `merged` in the page's filter key; `GatewayPageSelector`
items and checks; the switcher's item), drawn by no page yet. Rules for a page that draws it:

- The page's D10 settings apply to the one list.
- Sort By › Recent Activity: every gateway's items by recency. Sort By › Manual: the gateways in the shared order (D1),
  each gateway's items in its own manual order.
- Each row names its gateway, as the Pinned block already does ("Otto · Mac Studio").
- Group By › Sections in a merged list (user sections across gateways) is out of scope; the merged list is one block.
- One-gateway pages never offer it.

Bots (a flat roster sorted by the shared Sort By, rows labelled with their gateway), Sessions, Tasks and Tiles draw it
in phase 2.

## 4. Page inventory

| Page | Kind | Phase 1 | Target |
|---|---|---|---|
| Bots | sections | sections; selector All Gateways + each (filter); one set of view settings (D10) | All in One List (D11, phase 2) |
| Sessions | sections | one gateway (the one in use); the gateway switcher | sections (phase 2) |
| New Chat | sections | one gateway | sections (phase 2) |
| Tasks | sections | one gateway (pages gateway); no selector yet | sections (phase 2) |
| Tiles | sections | one gateway (pages gateway); no selector yet | sections (phase 2) |
| Jobs, More | one gateway | the gateway switcher (selector in phase 2) | — |
| Files, Terminal, Changes | one gateway | the gateway switcher (selector in phase 2) | — |
| Kanban, Star Map, Spawn Tree | one gateway | the gateway switcher (selector in phase 2) | — |
| Settings, the Gateway page | one gateway | the gateway switcher (selector in phase 2) | — |
| Messaging, Marketplace, Capabilities, Connectors, plugin pages | one gateway | the gateway switcher (selector in phase 2) | — |
| Import Sessions | one gateway | the gateway switcher (selector in phase 2) | — |

Every page tab built by `PagesTabs.pageTab` is wired for the selector (`PagesTabs.attachTitleSwitcher`,
`labelsInOneGatewayMode: false`: nothing new in one gateway mode); it shows nothing until phase 2 draws it.

## 5. The Mac sidebar on a cross-gateway open (phase 1)

Opening a chat on another gateway used to rebuild the whole sidebar (`MainTabController.setViewControllers` called
`MacSidebar.rebuild()` every time), glide the bots' rows and fold and unfold the usage block. Now:

- `MacSidebar.placesChanged()` rebuilds only when the places look different (order, names, Tools, separators);
  otherwise each row is pointed at its new controller where it stands and the Tools heading's words change in place.
- A focus hop (`MacSidebar.gatewayFocusChanged`) changes the bots' rows without the glide for two seconds.
- The usage block holds every gateway's accounts, keyed per gateway and bot (#1164, `SidebarUsageEngine` scopes), so a
  hop changes only which accounts are marked current: the block neither empties nor asks the gateways again. (Phase 1
  first kept a settled cache per gateway and swapped it on a hop; #1164's per-scope model replaced that.)
- A gateway whose Kanban was never probed on the device starts from the previous gateway's answer on a hop
  (`PagesTabs(unprobedKanban:)`), so the Kanban place doesn't leave the sidebar and come back when the probe lands (a
  cold hop rebuilt the sidebar twice for that). A gateway that really has no Kanban still changes the places: the
  pages follow the gateway in use until phase 2 (§6).
- DEBUG counters `MacSidebar.debugRebuilds` / `debugGlides` and `debugRebuildNotes` (why each rebuild ran); the
  `-HQDemoAllGateways` tour prints them around a cross-gateway open. On an unsigned Mac build the tour keeps its
  stand-in accounts in memory (`AccountVault.memoryOnly`, DEBUG), as the build has no Keychain to save the hop in.

## 6. Phases

**Phase 1** (this branch): §5; the building block (§3); the selectors (§2) on Bots, Sessions, Jobs, More, Kanban and
every page tab; Sessions' line fixed; D5; D10 on Bots and the stable section order (§3a); D11 modelled (§3b); this spec.

Chats under bots use a `SessionStore` per warm gateway in `MultiGatewayPool`, transferred with the live runtime on
focus hops. The Mac sidebar and Bots list group those cached lists by gateway and profile, honour gateway-scoped
choices and shortcuts, and focus the owning gateway before opening a chat or its “N more” list. Redraws do no network
work; the pool starts/refreshes each store once, using SessionStore's existing single-flight reads and lifecycle.
Offline contexts keep their settled chats; a cold context without a session list shows bots only.

Left from phase 1 for phase 2: **the pages gateway does not yet stay put when a chat on another gateway opens.** The
pages are still rebuilt for the focused gateway on a focus hop (now without the sidebar rebuilding or moving), so D4
holds for the one-gateway selector's pick but a chat open still moves it. The blocker: `AppModel` makes chats only on
the gateway in use (`chat(for:)`, `newChat`, `tileChat`, `taskChat` and `wire(_:)` read its single `client`,
`botStore` and `sessionStore`), and 17 places in the pages open chats through `PagesServices`. A page kept on gateway A
while B is in use would open A's chats on B. Phase 2 makes chats for any gateway (per-gateway stores in the pool, or a
focus hop before the open), then stops rebuilding pages on focus and builds them through `GatewayPageAdapter`.

**Phase 2**: Sessions, New Chat, Tasks and Tiles as sections pages (`GatewaySectionsSource` + the shared header); Bots
on the shared header; the pages gateway kept across chat opens (above).

**Phase 3**: the remaining one-gateway pages reviewed for sections where it helps (Files across gateways, Kanban
boards per gateway), search across gateways on every page, and the iPad sidebar's foot.
