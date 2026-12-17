# All Gateways push: review notes

Depends on #1271/#1272. Base: `feat/all-gateways-phase1` at `401408b6`.

## Design

- The push facade retains the focused gateway's Settings interface and the answer queue. Each saved, signed-in owner has its own registration worker, persisted ledger, retry epoch, status and seal key. Registration workers never persist the facade's answer queue.
- Saved-account REST sessions register eligible signed-in owners with profile `*`, without keeping extra foreground sockets alive or depending on All Gateways mode. Token changes and preference sync reach every worker. Owners sharing a normalized origin elect one APNs owner; siblings remain socket-only until the plugin supports owner-scoped device/token storage.
- Focus changes and Add Gateway leave registrations and delivered alerts alone. Sign-out, removal and disabled notifications retain the existing unregister/owed-removal flow.
- Primary and pooled chat alerts retain owner hash, account ID, profile and stored session. Chat taps resolve a signed-in owner, then use the existing guarded focus/navigation flow. Ambiguous untagged legacy taps fail closed. Task reminders also carry their owner and use guarded task routing.
- Remote approval answers resolve an explicitly authenticated, saved signed-in owner rather than the focused client. Local approval alerts are review-only; even actions on previously delivered alerts only open the owning chat and explain that nothing was sent.
- Local and decrypted remote chat alerts use the same owner/profile/stored-session thread encoding. Withdrawal matches scoped threads or payload-qualified legacy alerts, not a raw session alone.
- A registered owner's APNs channel owns reply delivery, including on secondary sockets. Socket-only fallback deduplication uses owner/profile/stored-session/runtime/event sequence, shared across primary/secondary focus.

## Verification

- iOS Simulator: 161 tests passed, zero failed, zero skipped. Includes the requested notification, registration, identity, viewing, All Gateways and same-profile pane suites, plus server-request and task-reminder regressions.
- Isolated unsigned Mac Catalyst host: six `AllGatewaysSidebarTests` passed, zero failed, zero skipped.
- Mac Catalyst `build-for-testing`, with signing disabled: passed.
- The first unsigned iOS test attempt lacked Keychain access. Simulator tests were rerun with normal simulator signing; the successful runs supersede that attempt. An initial Catalyst build exceeded the command time budget; an incremental retry completed successfully.

These are unit/fake-client and compilation checks, not real APNs delivery or a two-gateway UI end-to-end result. No production account or gateway was used. Review should pay particular attention to concurrent sign-out/focus during a local approval replay and to migration of existing registration ledgers.

## Deferred two-gateway fixture E2E

The optional fixture extension is not included. Proposed follow-up:

1. Parameterize `scripts/fixtures/push-gateway.py` credentials and run two independent processes on ports 9810/9811, with separate state and credentials, both exposing bot `default` and the same stored-session ID.
2. Launch the disposable simulator with the existing fixture token seam. Add gateway A and gateway B, then poll both fixtures for a profile-`*` device PUT.
3. Clear each fixture's request history, focus A → B → A, and assert neither fixture saw DELETE. Rotate the fixture token and assert both saw its new value.
4. Inject a gateway-A alert while gateway B is focused. Assert the displayed account and stored session belong to A; repeat across cold launch and a racing focus. Remove A and assert only A receives DELETE.
5. Run the harness with `zsh`; construct `HQN_REF` as a directory whose `scripts/` symlink targets the versioned `windows/ci/fixtures` directory. Preserve both fixture receipts and xcresults outside the disposable worktree.

No PR is opened by this change; independent review precedes publication.

## Follow-up review: notification-side boundaries

- Local approval payloads now distinguish `runtime` from `stored`, carry the immutable `request_id` (or `approval_id`), canonical approval digest, server `expires_at`, owner hash, saved account ID and persisted login generation. Missing identity or server expiry never receives a freshly invented lifetime. Such alerts open the chat for review, not a legacy transport-ID answer.
- All local approval alerts are now review-only: they have no action category, and Approve/Deny callbacks from already-delivered alerts open the owning chat and say “Not sent. Open the chat to review.” The adapter adopts the immutable `requestId/choice/expectedDigest/expiresAt/owner/runtime/generation → AnswerOutcome` API from `wip/approval-owner-phase1` at `b336e769`. It requires an independently bound live mapping, exact immutable ID, digest, execution generation and deadline, passes the gateway account ID (not the push owner hash), and preserves `.unconfirmed` rather than claiming success. No notification data is used to bind a center. The core API file is kept from the incoming approval branch.
- Live seal lookup retains `(owner, key)`; decryption and opened-proof verification reject a claimed owner different from that key's owner. Proofs cover the entire dispatch object, including settlement/read/profile/action metadata. Local action callbacks require a non-push trigger and never submit an answer; local alerts carry no action category. Remote actions require the same complete identity, current login generation and expiry before admission to the token-authenticated remote path. Existing plugin approval payloads lack these fields and are deliberately review-only (no action category); the fields must be supplied by an updated plugin before its remote actions are restored. Unverifiable persisted legacy pending answers are discarded on upgrade, not replayed.
- Sign-out pins the departing saved account and authenticated call, retires admission before the first await, and shares one owner-scoped retirement path with removal and primary/pooled session rejection. Device-sharing DELETE is captured synchronously and serialized behind that owner's PUT. Focus does not authenticate a login: reactivation requires a different verified session incarnation, minted only by AccountStore's verified-sign-in save paths. Registration calls recheck the captured incarnation before PUT admission. Task reminder removal is account-scoped, and notification inventory is cleared before seal-key deletion.
- Registration ledgers migrate into `hermes.push.ownerLedgers.v2` before workers are made. Confirmed ownership, candidates, uncertain legacy ownership and detached owed removals are retained. The map is written before old single-owner state is consumed. Confirmed-owner notification-off upgrades still run DELETE; failed deletion remains indexed across restart. Unknown ownership waits for an independently known owner rather than guessing.
- Remote answers require authenticated explicit owner provenance and complete sessionKey/token/identity fields. An allow is consumed persistently before its first POST; a lost/status-zero response is unconfirmed and is never replayed, including after relaunch. Only deny may remain queued for retry, under login and expiry checks. Remote routing reads only authenticated dispatch fields, never unsigned outer local markers.
- Pending answers, settlement and feedback IDs are scoped by owner plus request. Local request withdrawal retains an owner-scoped transport-to-notice index. Chat reads capture their originating chat's persisted owner and profile. Sign-out removes only that owner's inventory; ambiguous legacy inventory is not matched by raw session alone.

### Unresolved server contracts: APNs fallback and same-host accounts

The read-only `origin/watch` plugin inspection found two constraints that a client-only patch cannot make disappear:

1. `push.py` `Push.payload` emits kind/session/request/profile/account but no stable reply event ID, runtime/sequence or written timestamp. `collapse_id` is only kind+session (or request), not reply identity. The client now schedules a best-effort 20-second foreground peek for APNs-owned socket replies. It rechecks owner/login, preferences, viewing, mute rules and a bounded deadline, cancels on matching owner/profile/chat delivery or read, and cancels all waits on backgrounding. Correlation is chat-scoped, not exact event-level matching; rare late duplicates remain possible. APNs remains the background delivery path.
2. `push.py` `Store` uses `device_id` as its primary key and deletes other rows with the same APNs token on upsert. Until the plugin scopes both the slot and token deduplication by owner, the client elects one deterministic owner (sorted push-owner ID) per normalized gateway address. Siblings remain socket-only, report inactive APNs health, and do not suppress socket banners. This is a safe limitation, not simultaneous same-host APNs support. No plugin files were modified.

### Follow-up verification receipts

- `build/push-review-frozen.xcresult`: iOS Simulator, **107 logical test cases passed**, zero failed/skipped; 15 suites. Includes 12 `AllGatewaysPushReviewTests`, 12 `AllGatewaysPushTests`, all requested notification suites, All Gateways foundation/settings/milestone suites, same-profile gateway panes and the ported queue/ledger regression suite. The xcresult tree also contains exactly 107 passed `Test Case` nodes.
- `build/push-review-catalyst-verified-build.xcresult`: Mac Catalyst `build-for-testing` passed with `CODE_SIGNING_ALLOWED=NO`.
- `build/push-review-catalyst-verified-tests.xcresult`: `AllGatewaysSidebarTests` passed, **7 logical test cases**, zero failed/skipped. One parameterized case has four arguments, so the per-device invocation count is 10; the tree has seven passed `Test Case` nodes and four passed `Arguments` nodes. The built host's `CFBundleDisplayName` was read back as `Q Push Review` before the successful launch.
- Earlier attempts are retained as history: a new-test optional-Bool assertion did not compile; a ported test still expected old four-owner debt truncation; the first Catalyst run had one sidebar rebuild-count failure. Those were superseded by the receipts above. The Catalyst rerun changed the isolated display-name build setting, not sidebar product code. Its initial host used the wrong display-name key; the corrected run checked both display-name keys and the actual built plist before launching.
- `git diff --check`, `python3 .github/scripts/leak_check.py origin/main` and an added-line privacy grep passed. No push, plugin modification or production deployment was performed.

Unit/fake-client notification-center seams are not real APNs delivery or a two-gateway UI E2E proof. The foreground fallback is best-effort with chat-level correlation, and same-host accounts intentionally use a single APNs owner with socket-only siblings.

### Round-three verification (implementation `2c6196ec`)

- Merged approval owner authority at `b336e769` (merge checkpoint `3493dada`; the initial `428e92e6` merge checkpoint is `8ac3aaf7`). `ServerRequests.swift` matches the incoming `b336e769` file exactly; notification-specific safety stays in its adapter and dispatch layer.
- `build/round3-acceptance.xcresult`: iOS Simulator **322 passed, 1 failed, 0 skipped; 323 logical cases in 29 suites**. All 12 `PushRoundThreeTests`, both All Gateways push suites, the requested notification suites, All Gateways foundation/settings/milestone/approval-owner suites, request-center tests, task/reminder tests and the other Device Access tests passed. Parameterized per-device totals differ from logical counts; the numbers here are xcresult's top-level logical counts.
- The failing case is `DeviceAccessHealthTests.rangeClampsEndTo31DaysAfterStartAndNeverBeforeIt()` at line 41. Its test and the Health implementation are unchanged from `0ec79ea9`. The test computes expectations with a Chicago calendar, while `healthRange` parses explicit request dates through `Request.date` without forwarding that calendar. No separate clean-baseline suite replay was performed, so this receipt is not an all-green result and does not by itself establish the historical baseline outcome.
- New regressions exercise the real notification delegate with an already-delivered local approval action, cold-launch owner routing and explicit not-sent feedback, immutable adapter rejection of generation/deadline/request replacement, focus-versus-login admission, the Device Access DELETE call/destination, remote task owner matching, foreground fallback firing/read cancellation/already-viewed suppression, same-origin owner election, legacy activation order, authenticated dispatch routing, and at-most-once ambiguous allow handling.
- `build/round3-catalyst-acceptance-build.xcresult`: unsigned Mac Catalyst `build-for-testing` **passed**, `CODE_SIGNING_ALLOWED=NO`. The built host was read back as `Q Push Review`, bundle `com.charlesmcdowell.hermeshq.qpushreview3`, with isolated vault/sign-out identifiers, before launching tests.
- `build/round3-catalyst-acceptance-tests.xcresult`: sidebar suite **6 passed, 1 failed, 0 skipped; 7 logical cases**. The failure was a sidebar rebuild-count assertion (`5` versus `4`). The unchanged-code repeat, `build/round3-catalyst-sidebar-repeat.xcresult`, **passed all 7 logical cases**, zero failed/skipped. Preserve both receipts; the repeat does not erase the first failure.
- Earlier compile attempts caught a non-Sendable nil-fallback closure and a test coder override, both fixed before the acceptance run. An earlier Catalyst launch guard used the wrong product path and stopped before launch; the corrected guard reads `HQ.app/Contents/Info.plist`.
- `xcodegen generate`, `git diff --check`, `python3 .github/scripts/leak_check.py origin/main` and the added-line privacy scan passed. Merge-tree checks against `wip/approval-receipt-provenance` and `feat/all-gateways-phase1` were clean. No push, plugin modification or production deployment was performed.

### Round-four receipt

See [the round-four item/status matrix and verification receipt](all-gateways-push-round4.md). Notification approvals are review-only on every transport. The final simulator acceptance run passed 340 logical cases and the correctly named Catalyst sidebar run passed seven. The complete brief remains open for Live Activity ownership, exact-event S5 producer correlation, a separate-owner FavoritesLiveModel merge conflict and independent review.
