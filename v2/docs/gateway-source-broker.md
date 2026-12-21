# Gateway directory source broker

This is the first implementation step of the approved desktop All Gateways design. It changes the data owner behind **Browse all Bots**, not its layout or navigation. Choosing a Bot still uses its existing owner-window route. Merely opening, searching, refreshing or dismissing the directory never launches a window. The future combined-list mode and same-window chat transport are not enabled here.

## Why main owns the directory

A saved address is not a read grant. Main resolves its encrypted, signed-in accounts and their current authenticated sessions. The renderer cannot provide a URL, transport, headers, credentials, RPC method or HTTP route. Local Hermes is a separate source; OpenClaw keeps its own roster adapter and does not inherit Hermes capabilities.

An account with a window contributes the window's current presence without another list read. A closed account contributes one bounded roster batch (`profiles.list` with the existing `include_sessions` contract on Hermes). It does not open a hidden window, fetch every chat's history or fan out an Inbox read for each Bot. Closed-source activity is limited to metadata the roster and existing account-scoped read markers actually provide; there is no invented history or approval authority.

Each source settles separately. A slow or failed gateway does not hold up the healthy source. New snapshots replace the existing source sections rather than append rows. Non-online summaries have no Bots, including search candidates, faces and unread counts. A transport exit clears the source and revokes its offers immediately; a recovered Hermes connection requests a fresh batch.

## Scheduling and lifetime

`GatewaySourceBroker` owns one shared `ReadBudget`: four active reads and at most 32 pending reads. The coalescing key contains the account incarnation, permission scope, connection epoch and data kind. Only compatible in-flight work is shared. Settled responses belong to the directory view, not the scheduler. No settled cache survives the last owner.

The existing linked-Bot picker and opted-in background roster checks use this same directory lane. A picker read is a temporary owner; an opted-in background check is an explicit retained owner. Closing one Browse view cannot close a reader needed by another view, a picker or the existing background option. Directory sockets are separate from chat clients. Releasing a directory does not release an SSH connection serving an open gateway or a linked chat.

Closing, hiding, reloading or crashing the directory's window releases its view. Queued work without an owner is rejected before transport creation. Already-started work drains within a 7.5-second bound, then releases its own reader. Removing or replacing an account invalidates pending responses. No Browse polling timer remains: visits, focus/visibility recovery, account changes, presence events, connection recovery and the existing Refresh button drive updates. The separate, explicitly enabled background option retains its existing cadence; visiting Browse never enables it.

## IPC and offered rows

The existing trusted IPC dispatcher requires an owned sender, the main frame and the app document URL. `gatewayBrowse` additionally requires the gateway's actual chat window, rejects unknown operations and extra fields, and permits only `start`, `refresh`, `stop` and offered-row navigation. Utility windows and embedded content cannot acquire a Browse view.

Main issues opaque row IDs for at most 60 seconds. They belong to the exact WebContents and view, saved account incarnation, directory/navigation permission scope and connection epoch. An unchanged publication preserves its row ID so a presence update cannot revoke a target between pointer-down and click. A removed row, lost connection, changed grant, replaced account, expired ID or ended view is refused. Main checks the current source and offered profile/session again at navigation time. An offline source can offer only its existing **Open gateway** action, not an old Bot row.

These IDs authorize navigation only. They are not history, send, file or approval grants. The next design steps must acquire and recheck separate operation-specific authority; a visible directory row must never be treated as permission to write.

## Relationship to OwnerReads in PR #1330

This branch starts at main rather than stacking the linked-children feature in #1330. `OwnerReads` is not present on that base, and its operation resolver requires a live owner window. The broker therefore does not copy it or weaken its linked-membership checks to acquire a closed source.

`ReadBudget` is exported and the broker exposes its single budget instance. #1330 can adopt that instance for its operation-specific reads instead of creating another four/32 queue. Its owner resolver, profile grants, after-await checks and page-owned caches should remain separate. A future adapter can acquire a source lease from this broker without using the focused client as a fallback. A read-only merge check against #1330 at `3d4288d5a` finds a textual conflict in `electron/main.ts`; integrating the readers must resolve that shared main-process wiring explicitly.

## Reproduction

`tests/gateway-source-broker.test.ts` exercises partial publication, failed/stale rows, scoped offers and expiry, account replacement, compatible singleflight, the four/32 bounds, release after the last owner, queue cancellation and connection recovery.

`tests/gateway-source-broker-workspace.spec.ts` uses the real Electron IPC/account path with fictional local and Studio gateways. It blocks the closed source's roster, checks that the open source appears immediately, joins a picker read, and records the actual RPC requests (including transport handshakes). It then fails and recovers the source, checks search and window IDs, and verifies socket release and the original draft. It also checks forged operations, cross-window offers, ended views and the trusted-frame guard. The trace and request-count attachment distinguish metadata batches from connection setup requests.

`tests/gateway-source-accessibility.spec.ts` keeps the same controls reachable at 520 × 500 with largest interface text, high contrast, reduced transparency and reduced motion in both themes. It checks accessible button names, keyboard focus, row bounds, horizontal fit, Escape and the retained draft.

The existing remote-gateway tests continue to own the intentional owner-window navigation and activity-confirmation behavior. Native iPhone/iPad sources and synced formats are unchanged by this desktop-only step.
