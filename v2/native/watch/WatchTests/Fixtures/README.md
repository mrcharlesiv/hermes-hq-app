# Watch/plugin contract recordings

`WatchContract.json` contains **86 generated real-handler responses**, not examples copied from documentation.
`v2/scripts/watch-contract-record.py` calls plugin **3ae27ade5d0543004fdf000e53fa1786e58cdc37 (0.9.119)** through its own
FastAPI TestClient fixtures, using core `062877be89ea5c029e2e4eda592b28aa876ded00`. Status, relevant request/response
headers, request body and the **unmodified response body** are recorded. The archive pins both revisions and producer
source hashes. Names, words and identities are synthetic.

## Check and refresh

Use a Python environment containing the plugin test dependencies and a checkout of the pinned core. Paths are placeholders:

```sh
export HERMES_PYTHON=/path/to/venv/bin/python
export HERMES_CORE=/path/to/hermes-core
bash v2/scripts/watch-contract.sh /path/to/hermes-hq-plugins --check
# To refresh: rerun without --check, inspect the diff, then run HermesWatchTests on 40 mm and 49 mm.
bash v2/scripts/watch-contract.sh /path/to/hermes-hq-plugins

# Explicit older-producer compatibility; keep its archive separate from the current consumer fixture.
bash v2/scripts/watch-contract.sh /path/to/older-plugin --legacy-plugin --output /tmp/older-watch-contract.json
bash v2/scripts/watch-contract.sh /path/to/older-plugin --legacy-plugin --output /tmp/older-watch-contract.json --check
```

`--check` regenerates everything in memory and exits 1 on any difference, including producer/source revision drift.
It does not overwrite the archive. Run the recorder as well as Swift tests: consumer tests cannot detect an unrecorded
producer change. Do not edit the archive by hand. The explicit legacy path was also checked at `b1df266` (0.9.117),
with 74 exact samples; it preserves that producer's actual capabilities and SSE failure metadata rather than inventing
a newer response. Version-specific queue/edit/effect checks apply to producers advertising 0.9.119 or later.

The shell wrapper supplies an empty environment and disposable home. An audit hook forbids socket bind/connect and
DNS. No gateway, dashboard, HTTP listener or real account is started. The authority is the plugin's own test stand-in:
real SessionAuthority authorization/respond logic, SessionEvents, PendingControls, clarify/approval waiters and batch
requests. Admission itself is an in-memory receipt store, not a durable database or an executing agent. Queue-mode
evidence reads the actual Submission passed to that stand-in (`intent` and `request_id`); it proves the dispatch path
and identity, not persistence through a real process or disk failure.

## Determinism and boundaries

- UUIDs and the wall clock are fixed before requests; no response-field normalization is performed.
- Signature-off cases change a core dependency signature and run the real plugin probe. “Older Hermes” means a failed
  prompt-signature probe, not execution against a second historical core. Future model/reasoning/favorites flags stay off.
- Most cases use the producer's consent-neutral fixture. Consent-withheld cases use its real target-bot registry/context
  and actual consent gate from `test_watch_bot_param.py`.
- SSE uses the actual route, generator, replay mapping and Bridge queue. A controlled wake bounds it to one heartbeat;
  overflow uses a three-frame Bridge budget and a deterministic burst. This checks payloads/cursors, not elapsed timing,
  radio delivery or proxy buffering. A full stream now returns a real 429 JSON response before headers are committed.
  Only explicit legacy mode can record an older post-header exception as failure metadata, never a fabricated body.
- Expiry runs the real clarify wait to timeout. Peer settlement calls core respond outside the plugin replay memo.
  The timeout admission completes after its 504 because the handler shields its individual submit.
- Queue, steer and auto inputs with an open tool all pass queue intent and the stable `hq-watch:` submission ID to core;
  retries reuse the admission, no direct steer occurs, and compatibility responses name the queue fallback. Steer capability
  is false. These are server semantics; the watch itself already requests queue mode.
- A cut description, an edit approval, or an approval carrying an unseen connector effect offers deny only. An attempted
  allow returns 422 without waking the waiter; deny wakes it. Effect details are absent from the listing. The watch remains
  more conservative for edits: without a diff its existing client UI is review-only, not a newly enabled answer path.
- `state_empty` and `state_idle` intentionally have the same shape: the state route does not contain history.
- Core auth/history responses in the Swift adapter are setup only, not plugin recordings. Persisted transcript projection,
  actual network authentication, LTE, physical Keychain lock conditions, wrist layout/haptics and paired-device interactions
  are outside this check. Bots/avatar routes and their capability keys are gone; the recorder does not request them.
  The watch continues to use its phone-supplied roster and portrait files.

## Coverage

| Route | Recorded cases |
|---|---|
| `GET /watch/v1/capabilities` | current flags with steer false and no bots/avatar flags, send off, prompts off, no authority, consent withheld, 401 |
| `POST /watch/v1/sessions/{id}/messages` | accepted/null generation, duplicate, conflict, wrong owner, missing chat, too long, 501, 504 that still admits; queue/steer/auto with open tool and duplicate IDs, actual core intent/identity |
| `GET /watch/v1/sessions/{id}/state` | idle, empty, running with progress/tool/admission, question waiting; 403, 404, 500, 503 |
| `GET /watch/v1/sessions/{id}/events` JSON | delta coalescing, interim, tool start/done, complete, heartbeat/resume, gap/snapshot-required, overflow/replay, 429 |
| same route, SSE | same turn, heartbeat, gap, Last-Event-ID resume, overflow/replay, ownership/consent 403, real 429 JSON |
| `GET /watch/asks` | no asks, single/multi/free-text question, three-question batch, command, cut command/description, edit, connector effect, schedule jobs |
| `POST /watch/asks/{id}` | each question/batch step, approve, deny, cut/edit/effect deny, replay, different answer 409, expired/peer-settled 410, cut/edit/effect/jobs 422 |

`WatchPluginContractTests.swift` replays these bytes through production decoders, reply reducer, live conversation source,
native-answer admission and WatchStore/outbox. It checks words/options/decision sets, raw restrictions, stable queue
receipts, real outgoing answer bodies (including a bound connector denial), neutral settlement, no automatic decision
retry, preserved unsent words, and cursor/overflow continuity. Live prose stays absent until projected persisted history
supplies it.
