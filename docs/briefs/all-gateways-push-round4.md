# All Gateways push — round-four implementation receipt

Implementation: `89749db8` on `wip/all-gateways-push-every-gateway`.
Model: `gpt-6.1-sol`.

This is a local implementation/test receipt, **not an independent approval or a claim that every SHOULD is finished**. No push, production gateway, production deployment, or real APNs delivery was used.

## Required items

| Item | Status | Result / boundary |
| --- | --- | --- |
| B1 | Done | Merged approval owner branch at `edfac313` in `832ca4bb`. Notification work did not edit ServerRequests, GatewayConnection approval paths, chat prompt cells or OpenClaw approval code. The checked owner files remain identical to the incoming merge. |
| B2 | Done | Both approval categories have no actions. Legacy local/remote/watch/background callbacks take the review route. Local adapter admission, remote answer enqueue and persisted queue flushing are fenced by `notificationApprovalAnswerCapabilityEnabled == false`. The remote POST implementation is dormant. Consumption persistence now checks `save()` failure before the dormant POST and retains legacy defaults on failed persistence. |
| B3 | Implemented; bounded integration evidence | Primary state streams pin the client and stored incarnation; pooled rejection closures capture the stored record and check its incarnation. Sign-out captures its client/record, checks replacement credentials after awaits, and uses the store's current account if UI focus has already torn down. Removal pins even a legacy incarnation. Retirement requests coalesce by owner/incarnation at AppModel admission; physical teardown of the sole worker is shared. Replacement authentication rotates the persisted push generation, including without a preceding sign-out. A replacement's own sign-out while its predecessor drains does not reactivate it. Tests cover registrar paths, not a full AppModel sign-out UI race. |
| B4 | Implemented; bounded integration evidence | Workers share a normalized-host PUT/DELETE lock. Displacement invalidates epochs; a successor waits for the pending PUT. The worker rechecks epoch, eligibility, authorization and notification enablement at PUT admission. Authentication rejection retires/re-elects; saved-account removal reconciles again after credentials disappear. OpenClaw accounts are excluded. Tests gate a same-host handoff and exercise removal re-election with fake authenticated calls. |
| B5 | Done for qualified routes | Legacy review actions request scene activation where supported. Owner/profile/stored-session/login-generation review routes persist until chat arrival, where the in-app notice says “Not sent. Open the chat to review.” Missing windows do not consume the notice. Legacy local gatewayAccountId routing is preserved. Remote review routing reads dispatch fields, not outer markers. Follow-up notification payloads use a minimal allowlist, not copied userInfo/tokens. Unresolvable ownership still fails closed. |
| B6 | Done | Fallback rendering and unauthorized local peeks use NotificationText's normal preview policy. The previews-off regression fills a real ReplyPeek.PeekView and asserts its rendered accessibility text contains only generic reply copy, not the fixture reply. |

## SHOULD items

| Item | Status | Result / boundary |
| --- | --- | --- |
| Primary peek tap, two accounts | Done | Keeps resolvedAccountId even when the owner is primary; tests the same tap handler used by ReplyPeek. |
| Unsealed/key-failure parity | Done for socket fallback | Unsealed/failed-key registrations ask for no alert kinds and never suppress local socket delivery. A restored ledger is not authoritative until a fresh sealed registration succeeds. Unsealed extension content strips action categories. Approval authentication was not relaxed. Background delivery without a trustworthy relay is not promised. |
| Device Access recovery | Done with deliberate rejection | Failed-switch recovery calls accountReady to restore sharing. Local notification cleanup is no longer behind the Device Access network tail. A device wake is rejected unless its authenticated owner matches the current admitted owner and call; cold/unfocused wakes are deliberately rejected rather than answered with ambient credentials. |
| Tasks cleanup | Done | The departing PagesTabs account is passed explicitly; a different current Tasks store is not forgotten. Runtime withdrawal compares authenticated opened dispatches. Legacy unscoped cleanup requires proven sole ownership. |
| Secondary approval notices after demotion | Implemented; no dedicated UI E2E | Each live pooled center installs owner-scoped arrival/removal callbacks. Detachment clears callbacks rather than settling notices. Immutable-request aliases transfer the local notice index instead of withdrawing a still-live request. No observer answers approvals. |
| S5 correlation | Partial | Recent scoped preview fingerprints handle push-first/socket-second and socket-first/push-second peeks. Only a matching reply or read cancels a waiting peek, not any same-chat push. Catalyst uses ViewingBeat.inFront and the fallback applies the room/pass filters. The documented plugin payload lacks a stable reply event ID: identical preview text in a short window can be falsely correlated, and privacy-redacted APNs copy cannot always match socket text. Exact event correlation still needs the producer contract. |
| ViewingBeat / Live Activity owner | Partial — Live Activity NOT done | ViewingBeat captures the reporting/clearing owner and call, and fences late report completion across reset. LiveActivityPush/NotificationService completion still lacks an activity-side persistent owner to compare. Finishing that safely requires coordinated changes to LiveKit activity attributes and their creation pipeline, outside the declared notification-owned files; no ambient-owner guess was added. |
| Nits | Done in the specified paths | Removed pending local-answer replay plumbing and the obsolete action dispatch blocks. Withdrawal fences are bounded and keyed by owner plus login generation. |
| Health calendar failure | Done separately | `34bbff31` passes the injected calendar through both health-range argument parses. All DeviceAccessHealthTests passed in the final acceptance run. |

## Verification

Final source commits:

- `832ca4bb`: merge `edfac313`.
- `34bbff31`: separate injected-calendar repair.
- `814b7c37`: review-only notification actions, lifecycle fences, host serialization, feedback and regressions.
- `89749db8`: require a freshly authenticated channel before suppressing socket fallback, including migrated ledgers.

Final receipts (under `build/` in this worktree):

- `round4-channel-build.xcresult`: simulator build-for-testing passed.
- `round4-channel-acceptance.xcresult`: **340 logical cases passed, 0 failed, 0 skipped**; 341 per-device invocations because one case is parameterized. Includes 11 PushRoundFourTests, both AllGatewaysPush suites, PushRoundThreeTests, notification/identity/ported/viewing/peek suites, every DeviceAccess suite, TasksTests/TaskDeliveredAlertsTests, ServerRequestCenterTests, All Gateways foundation/settings/milestone/approval-owner, same-profile panes and MultiGatewayPoolTests.
- `round4-channel-catalyst-build.xcresult`: Mac Catalyst build-for-testing passed with `CODE_SIGNING_ALLOWED=NO`.
- `round4-channel-catalyst-tests.xcresult`: sidebar suite **7 logical cases passed, 0 failed, 0 skipped**; 10 parameterized invocations.
- Corrected Catalyst host metadata was read separately before launch: both name keys `Q Push Review`, isolated bundle `com.charlesmcdowell.hermeshq.qpushreview4` and isolated sign-in identifiers.
- Every xcodebuild used the repository slot wrapper, nice level 10, the specified Developer directory, English language and US region. Compiled hosts were reused with test-without-building for the suites. No watch build was performed.
- `git diff --check`, `python3 .github/scripts/leak_check.py origin/main`, and targeted Swift privacy searches passed. The broad non-Swift scan only matched existing third-party license text.

Historical failures remain in their xcresults rather than being erased:

- `round4-focused.xcresult`: two old expectations still required remote POST/action categories.
- `round4-acceptance.xcresult`: 331 passed / 6 failed / 0 skipped. The failures were stale category/POST/legacy-cleanup/allow-retry expectations plus a ported seal fixture depending on live test-key state. The old category test indexed the now-empty actions array and crashed that host. Fixtures now pass explicit key/lock state.
- `round4-committed-catalyst-tests.xcresult`: 6 passed / 1 failed / 0 skipped; the same sidebar rebuild-count assertion (5 versus 4) recorded in round three. No new clean-main baseline replay was performed, so this is not independently classified as pre-existing. Later unchanged-product sidebar runs passed.
- Initial Catalyst settings used unsupported conditional command-line keys and produced the wrong display name; corrected plain HQ_DISPLAY_NAME and HQ_BUNDLE_DISPLAY_NAME settings were verified before the successful named-host runs.

## Merge compatibility and remaining gates

Read-only merge-tree checks on the final implementation:

- `feat/all-gateways-phase1` at `801b68ba`: clean.
- `origin/main` at `83273eb8`: clean.
- `wip/approval-receipt-provenance` advanced during this work; at checked tip `64ee64c9` it conflicts in **App/QuickActions/FavoritesLiveModel.swift**. ServerRequests auto-merges. FavoritesLiveModel is not notification-owned; it was not edited or forcibly resolved.

Still required before calling the entire brief complete: the Live Activity ownership contract, exact-event S5 producer support (or acceptance of the documented heuristic), the separate-owner FavoritesLiveModel merge resolution, and a final independent review. Unit/fake-client paths and compilation do not establish live APNs or multi-gateway UI end-to-end behavior.
