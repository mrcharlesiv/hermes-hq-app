# Approval request and notification contract (#1279)

## Notifications open a review, not a decision

Register no approval buttons. Route default taps and previously posted Approve/Deny actions to review only. Never resolve a prefetched request from a notification, wait for an alias to arrive, or enqueue a decision for a future connection. Discard legacy answer queues at startup; neither relaunch nor a headless wake may POST them. The scoped `answerApprovalFromAlert` compatibility helper is not authorization for a notification handler to decide.

## Live decisions

A reviewed card captures the owning gateway client, runtime, profile, immutable request, generation, security digest, offered choices, deadline, socket epoch and attachment. `Entry.id` is a projection or transport alias, not a request ID. A raw srq without an unambiguous owner stays read-only. Reconcile aliases before claiming the immutable request. A raw response uses the current socket only; a write alone is not acceptance.

An authority requires a scoped subscription and a live or resumed prompt with its own generation. `approval.pending` is not that evidence. Refresh stale cards with a scoped resume; never replace newer events with an older snapshot. `resumed_handshake: false` is not exact-ID negotiation. No pinned legacy handshake advertises exact targeting; without positive support only a bound raw request can be answered. Never probe with a decision.

An unprofiled `session.events.since` probe does not establish a default-profile owner. A raw authority request requires its own `execution_generation` at display and dispatch. On a given route and socket epoch, a newer complete resume supersedes older calls even if its prompt set is empty. A live mutation fences older snapshots, not vice versa.

The dock shows one card at a time with a stack counter, without paging. OpenClaw is review-only in HQ, including hydrated and live requests even when the gateway advertises decisions. Decide in OpenClaw, not HQ. Hosted approvals require the displayed member, room, task, generation, offered choice and nested receipt. Explicitly empty choices do not mean default choices.

Only an exact positive receipt records the local choice. A settlement broadcast may arrive first and cannot identify the answering device. A missing or ambiguous receipt leaves the claim spent; only a proven local non-send releases it. A remote error code, including `-33003`, is not such proof. Hash transport aliases in diagnostics.
