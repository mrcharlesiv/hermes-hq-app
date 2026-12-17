# All Gateways Sessions and bot-picker audit

## Current acceptance: Step 1 green; remaining pickers deferred

The owner reprioritized this continuation to finish **Step 1 only** tonight; Steps 2–3 are optional and remain deferred. A normal-subject commit now admits the merged Sessions list, not the unimplemented picker families below.

- Signed native `build-for-testing` passed, then all 18 selected Sessions*, AllGateways*, ChatsUnderBots*, PaneSameProfileGateways*, TasksScopeMenu* and SessionListPipeline* suites passed: **158 methods / 183 executions, 0 failures, 0 skips** (`step1-unit-2-summary.json`). SameProfile suites are absent from this feature base and were verified on the integration composition instead.
- Both SameProfile suites and seven related projection/mutation/routing/filter/pane suites passed on the full nightly-order composition: **38 methods / 41 executions, 0 failures, 0 skips** (`integration-final-summary.json`). The composition's `build-for-testing` also passed.
- Sessions UI capture suite passed **3 tests, 0 failures, 0 skips** (`ui-final-2-summary.json`). Its **4 final screenshots** were exported and personally inspected: merged three-gateway rows, Home Server/Juno filter, the full gateway-subtitled bot menu with duplicate Hermes names, and unchanged single-gateway presentation. No clipped menu choices or private data. Stable files: `screenshots/step1-{merged,filtered,menu,single}-final.png` under ignored `build/evidence-ag-sessions3` outside the worktree.
- Unsigned Catalyst `build-for-testing` passed with `CODE_SIGNING_ALLOWED=NO` (`catalyst-build.log`, exit 0). Its source checkpoint is `82b3e0d4`; the subsequent `fd481dcb` changes only UI-test row counting, not Mac/product code. Final native unit code is the same checkpoint; the final UI source is `fd481dcb`.
- Fixed test setup, not production behavior: start the mutation store before refreshing; expect the demo's `All Hermes Gateways` label; count `session-row-` cells rather than counting section headers as sessions. Added a DEBUG-only single-gateway demo option and a real single-gateway UI capture test. Earlier RED receipts remain below and in ignored evidence.
- Learned the push/watch conflicts in a **throwaway worktree**, with shared `rerere.enabled` and `rerere.autoupdate` enabled. The AppModel/pool transfer retains **both `serverRequests` and `sessionStore`**, preserving the critical approval fixes at `cbd55e40`. Watch resolutions retain roster/vault notifications, helper status and Tasks panel behavior. Neither push nor watch was merged into this feature branch.
- Final nightly-order composition: pinned `origin/main` `83273eb8`, then `origin/watch` `5d86924f`, then **51 eligible local branches including this branch last**; **4 WIP refs skipped**. Full manifest: `nightly-final/result.json`. Compiled commit `a4b66e4dbc85d07262d965857bdae4bf263d6e2e`, tree `aca51305b310c591642290d4209aafda0835201f`. A second **52-attempt replay** (watch included) required no manual edits and produced the identical tree (`nightly-final/replay.json`).
- Initial low-disk and Xcode/CoreSimulator mismatch blockers were superseded by the passing receipts. Final native/UI/integration runs used one task build at a time through the slot wrapper, `nice -n 15`, English/US flags, and DerivedData under `/Volumes/QBuild/dd/ag-sessions`; the integration runner waits when two other wrappers are queued. No disk-gate override, snapshot deletion, unrelated cleanup, push or upload.
- All task-owned Q Sessions AG 3 simulator incarnations have been deleted. No Catalyst host was launched or created. Final cleanup retains evidence outside disposable worktrees. Model: `gpt-6.1-sol`.

## Historical continuation receipts (superseded by the green acceptance above)

### Runtime continuation, before the final native/UI reruns

- Fresh signed native `build-for-testing` passed on `f9982213`. Required existing/new suites executed: **158 methods / 183 parameter-expanded executions**, 154 methods passed and 4 failed (176 executions passed, 7 failed), no skips. Receipt: ignored `build/evidence-ag-sessions3/step1-unit-summary.json` outside the worktree.
- Failures identified: the mutation fixture called `refresh()` before `start()` (a guarded no-op), and two tests expected `All Gateways` although the demo contains an OpenClaw account and correctly labels the selector `All Hermes Gateways`. Corrected those fixture/expectation issues, but the corrections are **not executed yet**. Added a DEBUG-only single-gateway demo option and an authored, unexecuted UI capture regression.
- Four simulator screenshots were captured and personally inspected from the originally compiled candidate: merged three-gateway Sessions, full owner-qualified bot menu, Juno/Home Server filter, and single-gateway Sessions after switching mode through the real menu. Generic demo names only, no clipped choices. These are manual simulator evidence, **not a passing UI test receipt**; files are under `build/evidence-ag-sessions3/screenshots` outside the worktree.
- Enabled shared `rerere` and learned integration in a detached throwaway worktree only. The new AppModel resolution transfers **both** the approval `serverRequests` center and the `sessionStore` on gateway demotion; the pool resolution retains both fields. Existing watch resolutions preserve watch roster/vault notifications, helper status and Tasks panel behavior. No push/watch branch was merged into this feature branch.
- A pinned nightly-order dry composition (`origin/main` + `origin/watch` + 50 non-WIP local feature/fix attempts including this branch last; 2 other refs skipped) had no unresolved conflicts and passed native `build-for-testing`. Compiled commit `4924dd61fad2779691d1c711b0f76892d296938b`, tree `08a8f9e3587be32863e77a00f651b272c66a7974`. A second **51-attempt** replay (watch included) needed no manual edits and produced the identical tree. Pinned manifest and per-merge logs are in `build/evidence-ag-sessions3`; this composition predates the unexecuted fixture corrections.
- Subsequent native retry and SameProfile integration test attempt did not reach xcodebuild while the wrapper was below its 25 GB disk gate (18–24 GB free). Removing only this task's integration DerivedData did not reliably recover enough free space. No gate override, snapshot deletion or unrelated cleanup was attempted. Space later recovered to 40 GB, but native retries then failed destination discovery: Xcode reported CoreSimulator 1174.21.0 is older than its required 1215.3.0, disabling simulator support even with the exact simulator confirmed booted. Component installation reported authentication required. SameProfile tests are absent on the feature branch and remain unexecuted on the composition. UI capture suite remains unexecuted.
- Final unsigned Catalyst `build-for-testing` **passed, exit 0**, on source checkpoint `82b3e0d4`, with the required English/US flags and `CODE_SIGNING_ALLOWED=NO`. `catalyst-build.log` contains `TEST BUILD SUCCEEDED`. Two earlier foreground attempts were interrupted by the tool's 600-second limit; the final tracked run completed. No native Mac host was launched or created.
- Step 1 is **not green** and no normal-subject commit is justified. Steps 2–3 remain untouched. Resume after the Xcode/CoreSimulator environment is repaired, run corrected native suites, SameProfile integration tests and the capture suite, then inspect final screenshots before promotion. Both task-owned incarnations of Q Sessions AG 3 were deleted; no Catalyst host exists.


- Continued from `fd540205` in `build/wt-ag-sessions`; merged `fix/chats-under-all-gateways` as WIP commit `33766139` to reuse its per-owner session stores/runtime transfer rather than duplicate their lifecycle.
- Added `AllGatewaysSessions` read-only projection: account + profile + session identity, recency ordering, Active/Pinned/date sections, independent complete-store snapshot merging, owner bot filter and in-list search. Added a routed mutation adapter for Pin/Archive/Rename/Delete that captures and validates the owner's store before any suspension. No fallback to the focused store.
- Production Sessions now uses the projection under All Gateways, its page-specific gateway selector and subtitle, owner-labelled rows, owner-qualified bot choices, and per-owner latest-message prioritization. File drops/manual row order are disabled for the merged surface until their destination contracts are owner-qualified. Single-gateway list pipeline remains unchanged.
- Sessions' chip payloads carry optional gateway subtitles through the shared rail. This is rendering support needed for Step 1, **not completion of Step 2**: Task plain filters and the other shared-rail callers still need the expanded rosters and destination review.
- Step 3 has NOT been started. All creation-picker gaps in the historical table below remain open, including New Chat / Tile / Task / goal team/lead. No New Chat acceptance screenshot exists for this continuation.
- Auth-parked/signed-out gateways are excluded by a common signed-in-owner projection. The demo can keep all three in-memory Hermes gateways awake with `-HQDemoMergedSessions YES`; `-HQDemoMergedSessionsCompact YES` limits its sidebar rows to one per gateway for the Sessions acceptance capture (the full bot roster is untouched).
- Authored projection, owner-client mutation, real AppModel merged/filter/search/removal/open routing tests, and a UI capture test. These are **authored, not passing receipts** until the queued native build and actual executions finish. The older evidence below applies only to `fd540205`, not to this candidate.
- Parent priority hold: no new xcodebuild was started during 17:44–18:59 CET. First candidate build was queued after that window and initially waited for slots. Its exact log is `build/evidence-ag-sessions/merged-build-1.log` outside this worktree. No successful new test count or screenshots are claimed.
- Native `build-for-testing` finished with exit 0 and `TEST BUILD SUCCEEDED` (`merged-build-1.log`) on the Step 1 candidate. The focused `test-without-building` attempt (`merged-focused-1.log`) never reached xcodebuild: it remained at `q-xcode-slot: slots busy, waiting` and was cancelled at the time-budget boundary. **Executed tests: 0. New screenshots: 0.** Step 1 is therefore not green, and Steps 2–3 were not started.
- Static checks at code checkpoint `0f083728`: `git diff --check` PASS; leak_check against `origin/main` PASS (`No private-looking lines.`). Merge-tree checks: chats-under PASS, same-profile-followups PASS; push-every-gateway CONFLICT in `App/AppModel.swift` and `App/Gateways/MultiGatewayPool.swift`; origin/watch CONFLICT in `App/AppModel.swift`, `App/Bots/BotListModel.swift`, `App/Pages/Tasks/TasksViewController.swift`, `HermesKit/Contracts.swift`, `HermesKit/Model/RosterLayout.swift`, and `HermesKit/Net/Keychain.swift`. No conflict resolution was silently chosen, and no integration success is claimed.
- Keep the branch tip WIP. Do not admit it to the private nightly before the required runtime suites, inspected screenshots, Catalyst gate, leak check, diff check and four merge checks are complete.

## Historical checkpoint: verified subset at fd540205, expanded picker requirement incomplete

Branch: `fix/all-gateways-sessions`, base `feat/all-gateways-phase1` (`801b68ba`).
Model: `gpt-6.1-sol`.

The owner's expanded requirement (every bot picker/filter must offer all signed-in gateways, owner-qualified and gateway-labelled) is stronger than the phase-1 design. The existing spec explicitly says its decisions were proposed, not signed off (`docs/spec/3x-all-gateways.md:4`). The expanded requirement supersedes that limitation for pickers; this patch DOES NOT yet implement every picker.

## Build provenance and cause

- `build/nightly-last-upload.txt` identifies build `202612161113`; `build/nightly-report.txt` starts at 11:13:45 and includes phase1 `801b68ba` using a recorded resolution, chats-under `0b958a78`, push-every-gateway `3621e811`, pinned-cross-gateway `d0fd46e9`, same-profile-followups `d75fe6e8`, reconnect `d09bb79a`. Its composed `roubox/nightly` tip is `625629341a190d68be6c11b52ed63f1e55c65043`, timestamp 11:13:50.
- `AllGatewaysMode` persists a device-local Boolean under `hqn.allGateways` and posts `hqn.allGateways.didChange`: `App/Settings/AppPreferences.swift:468-510`.
- AppModel observes it to reconcile secondary connections, not to combine Sessions: `App/AppModel.swift:235-253`. `isAllGatewaysActive` uses saved accounts and the focused account: `App/Gateways/AppModel+AllGateways.swift:6-10`.
- The focused account still owns `AppModel.sessionStore`; `AppModel.sessions` is exactly `sessionStore?.sessions ?? []`: `App/AppModel.swift:341`. Sessions reads that single store at `App/Sessions/SessionsViewController.swift:324`, and its list rebuild uses its live rows, or `services.sessions`: same file `2089-2102` on the base.
- Checked the actual composed nightly, phase1, chats-under, both 1263 branches, push-every-gateway, reconnect and phase2-scaffold: ALL have this same single-store Sessions input. Initial All Gateways commit `3cc13593` did too (`SessionsViewController.swift:283,1966` at that commit). No evidence that merged Sessions was removed by rerere.
- Historical misleading UI did exist: `3cc13593` added the global mode to the title switcher; `791dee1a` added selectors; `c28e739a` deliberately restored the global switcher on non-section pages and changed Sessions' subtitle to the actual focused gateway. Phase1 never added merged Sessions.
- The specification explicitly defers Sessions sections to phase2: `docs/spec/3x-all-gateways.md:31,53-54,128,163-180`. D11's flat merged list is also phase2 (`:108-121`).
- Chats-under adds secondary `SessionStore`s to `MultiGatewayPool`, but no merged Sessions controller/model. Full Sessions merging is not just the Bots roster: needs account-qualified session row IDs, owner-qualified projects, search, archive/delete/read/manual-order actions and chat opens, loading/offline states, plus shared per-page view settings. Reuse those pool stores rather than duplicating their lifecycles.

## Top-level page and gateway picker inventory

Evidence references the branch base where indicated; new helper/selection code is in the candidate.

| Page / surface | Follows All Gateways? | Intended in existing spec / expanded requirement | Evidence |
|---|---|---|---|
| Bots | Yes: gateway sections; its selector filters only Bots | Phase1 yes (D3/D10) | `App/Bots/BotsViewController.swift:370`; `App/Gateways/AppModel+AllGateways.swift:14-115`; spec `:127` |
| Sessions | No merged data. Candidate explicitly says `Gateway A only` and explains the limitation under global All Gateways | Sections/merged list phase2; honest actual scope now | `App/AppModel.swift:341`; `App/Sessions/SessionsViewController.swift:324,358`; spec `:53-54,128` |
| Tasks | One focused gateway, page rebuilt on focus; no page-level selector in phase1 | Sections phase2; all-owner bot filters required now | `App/Pages/PagesTabs.swift:203-218,537,737-745`; spec `:130` |
| Tiles / Artifacts | One focused gateway; not merged | Sections phase2; all-owner bot filters required now | `App/Pages/PagesTabs.swift:124-127,601-608`; spec `:131` |
| Jobs | One gateway; global gateway switcher | Single gateway, independent pages-gateway deferred | `App/Pages/PagesTabs.swift:228-253`; spec `:132` |
| More | One gateway's tools and configuration; gateway switcher global | Single gateway | `App/Pages/PagesTabs.swift:235-260`; spec `:132` |
| Settings / Gateway | Global toggle accurately controls mode; gateway-specific settings remain focused | Single gateway; device settings global | `App/Settings/GatewayPageView.swift:174-187,505-512`; `App/Pages/PagesTabs.swift:768-784`; spec `:135` |
| Files / Terminal / Changes | One gateway; page-tab selectors hidden in phase1 | Single gateway | `App/Pages/PagesTabs.swift:537,737-745`; spec `:133,139-140` |
| Kanban / Star Map / Spawn Tree | One gateway | Single gateway | same page-tab attachment; spec `:134` |
| Messaging / Marketplace / Capabilities / Connectors / plugin pages | One gateway | Single gateway pages, but all-owner bot pickers required by added scope | same page-tab attachment; spec `:136` |
| Import Sessions | One gateway's importer | Single gateway; owner-qualified destination picker now required | spec `:137`; `App/Pages/More/ImportSessions/ImportSessionsPage.swift:133` |
| Search / Open Quickly bots | Yes, uses unified roster for nonempty search | Cross-owner bot search already implemented | `App/Pages/More/MoreSearchUI.swift:313-342` |
| Search / Open Quickly sessions and recent chats | No; `context.services.sessions` is the focused gateway only | Not described as merged in phase1; added picker scope must not imply all-owner session search | `App/Pages/More/MoreSearchUI.swift:343-365` |
| Mac sidebar bots and foot | Yes: unified bot roster; foot is global mode switcher | Phase1 yes | `App/Mac/MacSidebar.swift:1448,2014`; spec `:30,142-156` |
| Mac sidebar Tools / Sessions | Tools rebuild for focus; Sessions single store. Candidate adds actual gateway line to Sessions on Mac too | D4 stable pages-gateway is explicitly deferred | `App/Root/MainTabController.swift:251-254`; spec `:174-180` |
| iPad layouts | Same Sessions/Bots/Pages controllers, not a second merged data model | Same scope semantics as iPhone; two panes only affect presentation | `App/Root/MainTabController.swift:193-247`; `Tests/IPad/PaneSameProfileGatewaysTests.swift:7` |

## Every bot-filter/picker family found

“Candidate” below identifies implemented code. Sessions' owner-routing and the shared scope model are covered by the final green runs below; rows marked **not fixed** remain acceptance gaps.

| Picker / filter | All-owner support and remaining work | Evidence |
|---|---|---|
| Sessions All Bots dropdown, Mac scope dropdown, Projects bot submenu | Candidate uses unified signed-in roster, gateway subtitles, `ScopedBotKey(accountId,profile)`, revalidates owner, focuses B before setting B's `SessionStore.botFilter`. No merged All Bots data. | `App/Gateways/GatewayBotPicker.swift`; `App/Sessions/SessionsHeaderView.swift:1709`; `App/Sessions/SessionsViewController.swift` `allGatewaysBotMenu`, `installHeader` |
| Sessions bot-chip rail / project-card quick bot choices | Still focused gateway; **not fixed**. Single-local-bot header visibility also needs coverage. | `App/Sessions/SessionsViewController.swift:3003-3006,3686`; `App/Sessions/SessionsHeaderView.swift:941`; `App/Sessions/ProjectCard.swift:1519` |
| Tasks filter menu / Jobs scope / Tiles scope | Candidate updates central `ScopeMenu` to all-owner choices; after focus writes the new owner's namespaced `PagesScope`, notifying new page instances instead of invoking old-client closures. | `App/Pages/Jobs/JobRowView.swift:347-381,415-461`; `App/Pages/PagesServices.swift:51-110`; `App/Pages/Tasks/TasksViewController.swift:1743`; `App/Pages/Artifacts/ArtifactsViewController.swift:198`; `App/Pages/Jobs/JobsViewController.swift:429` |
| Task New / helper assignment | Focused `model.bots`, **not fixed**. Existing task owner cannot be silently changed; need explicit scoped destination and keep writes on the task owner or explicit transfer semantics. | `App/Pages/Tasks/NewTodoSheet.swift:745` |
| Task list settings / per-bot suggestions / task settings | Focused bots, **not fixed** | `App/Pages/Tasks/TaskListViews.swift:367`; `App/Pages/Tasks/TodoSettingsSheet.swift:271,459,509` |
| Task plain-view bot filters | Focused `bots`, **not fixed** | `App/Pages/Tasks/TaskPlainView.swift:388,395` |
| Goal New / team / lead selectors | Focused `model.bots`, **not fixed**; persisted team members are profile strings tied to one goal owner | `App/Pages/Goals/NewGoalSheet.swift:312`; `App/Pages/Goals/GoalTeamSheet.swift:230`; `App/Pages/Goals/GoalSheets.swift:501` |
| New Tile bot chips | Focused `model.bots`, **not fixed**; choosing B must create on B, never mutate A's store | `App/Pages/Artifacts/NewTile.swift:190,197` |
| Shared bot pill rail | Focused bots, **not fixed** | `App/Pages/BotPillRail.swift:54` |
| New Chat go-to sheet / Choose a Bot / project picker | Focused bots, **not fixed**. Destination must focus its owner before loading that owner's projects and creating the chat. Must not reuse gateway A's folder/project key on B. | `App/Sessions/SessionsOrganizer.swift:557-575,580-630,781-819,1313,1415` |
| Phone bot-chats drawer scope | Focused bots, **not fixed**; drawer already pins its account and must be dismissed/recreated for owner switch | `App/Chat/PhoneBotChatsDrawer.swift:2041-2067` |
| Search bot results | Existing all-owner roster and account-qualified item IDs; already supported | `App/Pages/More/MoreSearchUI.swift:313-342` |
| Sessions search scope | Current store's bot/project filters only; **not fixed** beyond choosing B through Sessions dropdown first | `App/Sessions/SessionsViewController.swift:2867,3009,3160` on base |
| Favorites / Quick Actions setup bot choices | Profile-only choices, **not fixed**. Its persisted tile/action destination must acquire account identity before cross-owner writes. | `App/QuickActions/QuickActionSetup.swift:860,1150,1173,1212`; `App/QuickActions/FavoritesLiveModel.swift:14-26,1269` |
| Mac sidebar bots | Existing scoped unified roster, already supported; sidebar Tools still gateway-scoped | `App/Mac/MacSidebar.swift:1448-1475` |
| Settings config bot selector | Focused bots, **not fixed** | `App/Settings/Config/SettingsBotScope.swift:69` |
| Settings New Chat keyboard default / shortcut default | Focused bots, **not fixed**; existing account-scoped preference must preserve owner on selection/execution | `App/Settings/SettingsRootView.swift:169-204` |
| Proactivity bot pop-up | Focused profile choices, **not fixed** | `App/Settings/ProactivityBetaPage.swift:178,1412-1425` |
| Capabilities bot selector | Shared `MoreBotPicker` over focused roster, **not fixed** | `App/Capabilities/CapabilitiesViewController.swift:189` |
| Marketplace bot selectors | Focused model bots, **not fixed** | `App/Capabilities/Marketplace.swift:791,1653` |
| Files / Changes workspace bot selector | Shared `MoreBotPicker` over page-owned roster, **not fixed** | `App/Pages/More/Workspace/MoreWorkspacePages.swift:1095` |
| Star Map bot selector | Shared `MoreBotPicker` over page-owned roster, **not fixed** | `App/Pages/More/StarMap/StarMapPage.swift:64` |
| Import destination bot selector | Shared `MoreBotPicker` over importer owner, **not fixed** | `App/Pages/More/ImportSessions/ImportSessionsPage.swift:133` |
| Messaging bot selector | Shared `MoreBotPicker` over page owner, **not fixed** | `App/Pages/More/Messaging/MessagingPages.swift:169` |
| Shared More page bot row (Connectors and other callers) | Focused roster, **not fixed**; changing only the list is unsafe because its `Binding<String>` still targets A's model/client | `App/Pages/More/Kit/MorePageKit.swift:173,193-302,314-326` |
| Job editor bot / delivery selectors | Focused model/group bots, **not fixed** | `App/Pages/Jobs/JobEditorView.swift:182,621` |
| Connect Apps Choose Bots | Focused model bots, **not fixed** | `App/ConnectApps/ConnectAppsViews.swift:689` |
| Group New / Add or Remove Bots | Deliberately gateway-local, **not fixed**; groups currently persist local profile names and cannot drive remote seats. Owner requirement needs contract/design work, not a roster substitution. | `App/Groups/GroupBotsPicker.swift:85-101,306`; spec `docs/spec/3x-groups.md:56` |
| Plugin web-page Show For selector | Focused `otherBots`; **not fixed**; selecting another profile reconstructs only this gateway's plugin page | `App/Capabilities/PluginPages/PluginWebPage.swift:322-335` |
| GBrain Show For selector | Focused `bots`; **not fixed**; saves a gateway-local MoreBotChoice | `App/Capabilities/PluginPages/GBrainHome.swift:237-252` |
| Mac start-page bot selector | Focused `model.bots`; **not fixed** | `App/Root/MainTabController+LaunchChat.swift:338-363` |
| Project drawer Default Bot selector | Owner-bound project bot profiles; **not fixed**, cross-owner project identity requires an explicit destination | `App/Chat/DrawerActions.swift:110-118` |
| Mac workspace overflow Bots | This is an open-tab switcher rather than the full bot roster; tabs may be multi-owner, but labels look up the focused roster and lack gateway subtitles. **Not fixed** | `App/Mac/MacWorkspaceBar.swift:348-365` |
| OpenClaw Skill Workshop / usage agent picker | OpenClaw explicitly outside All Gateways' effective Hermes mode, not a Hermes merged picker | `App/OpenClaw/OpenClawSkillWorkshopView.swift:773`; `App/Pages/More/CommandCenter/OpenClawUsageEnhancements.swift:1160`; `App/Settings/AppPreferences.swift:484-502` |

## Verification receipt so far

Evidence directory (outside worktree): `build/evidence-ag-sessions`.

- Baseline build-for-testing completed after correcting one test-fixture compile error (`account.label` is nonoptional).
- Baseline RED `red.xcresult` / `red.log`: 3 tests, 2 failed, 1 passed, 7 issues. Six issues concern the missing explicit scope notice. One was a fixture assertion using an unqualified snapshot key; corrected to inspect `list.groups` session IDs for the subsequent green runs.
- A candidate build initially waited at the 25 GB gate (15 GB free). The wait was stopped, not bypassed. Space later recovered to 98 GB and verification resumed. No other worktree or Time Machine snapshot was removed.
- Final native `build-for-testing`: PASS (`verified-build.log`). Two candidate compilation errors were corrected before this run: the subtitle hint's undefined `rows` local, and a Swift 6 non-Sendable Notification capture.
- Final focused run: `focused-final.xcresult` / `focused-final-summary.json`: 6 passed, 0 failed, 0 skipped.
- Final existing suites: `existing-final.xcresult` / `existing-final-summary.json`: 136 test methods, 158 parameter-expanded executions, 0 failed, 0 skipped. The suite selection covers Sessions*, AllGateways*, ChatsUnderBots, PaneSameProfileGateways, TasksScopeMenu and SessionListPipeline. `SameProfileFollowUpsTests` is not present on this branch's base; that separate branch's suite was not run. Catalyst-only sidebar suites are not counted as iOS tests.
- Combined unit coverage: 142 methods / 164 executions. The earlier failed regression receipts are retained: the deferred-menu structural regression was corrected, and the fixture now waits for BOTH rosters rather than only the secondary before asserting the primary's menu rows.
- UI `build-for-testing`: PASS. `ui.xcresult` / `ui-summary.json`: 1 passed, 0 failed, 0 skipped. Real Sessions scope menu, `-HQDemoAllGateways YES`, in `Q Sessions AG` (iPhone 17 Pro, iOS 27.2).
- Exported and personally inspected `screenshots/BACE4C21-0EFC-4525-99D6-D1FBC2BCE2E6.png`. It shows `Sessions / Mac Studio only`, `All Bots / Mac Studio only`, Hermes and Otto under Mac Studio, another Hermes and Wren under Cloud, Juno and Ivy under Home Server. Duplicate Hermes entries have different gateway subtitles; the full menu fits without clipped bottom rows. This is only public in-memory demo data, no private accounts.
- `python3 .github/scripts/leak_check.py origin/main` and `git diff --check`: PASS at checkpoint. Both requested `git merge-tree --write-tree` checks returned exit 0 at the first checkpoint; final receipts are rerun before handoff.
- Catalyst is NOT verified: plain `build` rejected the required `-testLanguage` flag (exit 64, not a source diagnostic). Retried with compile-only `build-for-testing`, but a Release archive held both slots; the gate-waiting helper was stopped without launching the Mac app. The supported next command is the same slot-wrapped Catalyst `build-for-testing`, English/US flags, `CODE_SIGNING_ALLOWED=NO`.
- Final merge-tree checks against both requested branches returned exit 0 on code checkpoint `0442eb46`; subsequent changes are this audit only. Final cleanup and final WIP SHA are recorded at handoff. No normal-subject release commit is justified while the expanded picker scope remains incomplete.

## Next safe steps

1. Finish the expanded picker scope (table above), including owner-qualified destination values, not just larger arrays. Add same-name owner-A/owner-B, sign-out/stale menu, failed-focus and one-gateway parity tests.
2. Add full gateway-qualified Sessions data aggregation if required after the honest phase-1 fallback: pool session stores alone do not namespace projects, mutations or search.
3. Run combination tests on top of chats-under and same-profile-followups; this branch verifies the suites present on its own base, not unmerged suites from other branches.
4. Keep every checkpoint subject prefixed `WIP`. Only after the whole expanded acceptance scope is implemented, reviewed, and green should a normal-subject commit admit this branch to the private nightly.
5. Re-run the affected suites and UI capture after further code changes; preserve the verified screenshot and audit, clean only own build data/simulators, and never push.
