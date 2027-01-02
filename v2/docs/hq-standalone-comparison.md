# Comparing standalone HQ 2 with OpenBot

The goal is to finish a normal working day with one Bot on a private computer, including when the owner is away. The baseline for this review is [OpenBot at 31f8829](https://github.com/openbot-hub/openbot/tree/31f8829a76f1c121cfcdf196d046b488d221a1b1). These are source observations and repeatable HQ fixture checks. A product-wide ranking would require running both applications under the same conditions.

## How to repeat the checks

From `v2` on a disposable Mac with Node 24 and the native build tools, use fictional accounts and the test model. Do not point any of these checks at a personal gateway.

```sh
npm ci
HQ_OWN_BOTS=1 npm run build
npm test
npm run test:design-rules
npm run test:beta
node_modules/.bin/tsx --test --test-concurrency=4 tests/hq-*.test.ts tests/keep-awake.test.ts
node_modules/.bin/playwright test --workers=1 --forbid-only tests/hq-*.spec.ts
HQ_OWN_BOTS=1 bash scripts/check-mobile-regressions.sh HQMacTests HQWorkflowReplyTests SettingsOrganizationTests MoreSearchTests OpenClawSearchTests
```

The native check needs `HQ_WORKSPACE_SOURCE` set to a clone containing the revision in [workspace.py](../scripts/workspace.py). It uses separate iPhone and iPad simulators.

## Verification on 2027-01-02

The full desktop unit run passed 4,643 TypeScript tests and skipped 32. All 48 HQ desktop scenarios passed together on a fresh build. The design rules passed 117 checks and the beta packaging fixtures passed 16. The iPhone 16 and iPad mini (A17 Pro) simulators each passed 377 tests across 50 suites. These checks used fictional accounts. Real provider behavior, physical network permissions, live inboxes, forwarding from GitHub, physical devices and other desktop architectures remain unverified.

The chat test uses a scripted provider and an HTTP server on loopback. Asking about network access and declining a read each leave the server untouched. Granting access for the chat returns a reading. Asking again returns a different reading from a new GET. Script contents stay out of the model input. This verifies the tool and approval path. The wording a live model chooses can vary.

During integration the checks caught an incorrect IPv6 test address, two missing translations, a stale native patch, long test instructions in the release notes, an ambiguous Save button selector and a Swift concurrency error in the workflow editor. Targeted reruns and the corresponding suites passed after correction. The reserved address filter stayed in place.

## Results from 2027-01-01

The desktop build and TypeScript check passed on an Apple silicon Mac. The 4,641 TypeScript tests finished with 4,609 passes and 32 skips. The focused HQ and idle sleep selection passed 783 with 8 skips. These counts overlap. All 44 HQ window scenarios, 117 design rules and 16 beta checks passed. The beta checks exercise packaging logic with fixtures. The actual Windows and Intel apps, live connectors, physical device sleep and the entire app-wide window and design suites were outside this run.

The selected 47 native suites passed on both an iPhone 16 simulator and an iPad mini (A17 Pro) simulator running iOS 26.5. Each ran 370 tests, including the new note history and reply approval checks. The first assembly attempt in a disposable checkout lacked the Node dependency `tsx`. Installing the locked dependencies before assembly fixed the environment.

The first full unit run found one pre-existing duplicate translation for “Revision”. The isolated test reproduced it. Keeping the identical shared translation and removing the redundant extension entry passed the isolated test and full rerun.

## Checks that matter when switching

| Task | Fixture and acceptance criterion |
| --- | --- |
| Check a local service | [Network access](../tests/hq-network.test.ts), [host approvals](../tests/hq-host-memory.test.ts) and [desktop chat](../tests/hq-host.spec.ts). Read a named service from a direct chat. A refused request makes no connection. A redirect cannot reach another page. An approved URL can be refreshed in the same chat. |
| Bring over a Bot | [Import](../tests/hq-hermes-import.test.ts). Preserve the source profile and import only the selected material. Schedules remain paused and duplicate imports cannot create two active schedules. |
| Recover a decision | [Ranked search](../tests/hq-recall-quality.test.ts) and [host integration](../tests/hq-host-memory.test.ts). Find the correct turn first, including a date split over a question and answer. Keep the source, speaker and date. Strict searches cannot return partial hits. |
| Keep conversations separate | [Phone access](../tests/hq-phone-rights.test.ts) and [origin checks](../tests/hq-host-origin.test.ts). Never reveal a refused turn or another Bot's messages. A web result in history still requires the corresponding protection when used later. |
| Recover a note | [Version history](../tests/hq-note-history.test.ts). Compare, restore, undo and clear. Recheck paired-device permissions after every change and reject stale drafts. Keep only 30 prior versions on this host and exclude prior text from prompts and portable backups. |
| Recover a skill | [Skill versions](../tests/hq-skill-history.test.ts). Restore earlier instructions without widening a Bot’s audience or replacing scripts. Confirm that undo and clear leave grants alone. |
| Start from an event | [Workflow fixtures](../tests/hq-host-workflows.test.ts). Verify repository and sender filters, deduplication, approval and isolation of the selected model. |
| Review a message | [Run state](../tests/hq-host-workflows.test.ts), [delivery](../tests/hq-channels.test.ts) and [desktop review](../tests/hq-host.spec.ts). Approve only the shown revision in its original thread. Reject stale or revoked approvals. Retain the exact approved text after a failed send. Skip parts already acknowledged. |
| Keep working while away | [Power management](../tests/hq-host-awake.test.ts) and [desktop policy](../tests/keep-awake.test.ts). Hold off idle sleep during active work. Release the hold on a question, a stop, expiry or shutdown. Intentional sleep, operating system limits and the [headless service](hq-service.md) need separate checks. |
| Work with a team | [Assignments](../tests/hq-host-teams.test.ts), [fallbacks](../tests/hq-fallbacks.test.ts) and [spending](../tests/hq-spending.test.ts). Respect the user's chosen recipients, access, limits and cancellations. A failure after an external action must never cause a second attempt on another model. |

## Switching before the next request

[OpenBot's provider switch](https://github.com/openbot-hub/openbot/blob/31f8829a76f1c121cfcdf196d046b488d221a1b1/src/backend/agent/low-usage-switch.ts#L28-L76) can act on remaining quota. In HQ, **Edit Bot → Fallback models → Skip rate-limited models** lets a Bot skip a reviewed model that just reported zero remaining requests or tokens and a reset within an hour. [Header tests](../tests/hq-quota.test.ts) cover missing and ambiguous readings. [Host and paired-device tests](../tests/hq-fallbacks.test.ts) exercise consent, ordered selection, spending, reset and grant changes. With the switch off, the default still gets the first request. See the [host contract](hq-host.md#methods).

## What the recall check measures

[OpenBot's text matcher](https://github.com/openbot-hub/openbot/blob/31f8829a76f1c121cfcdf196d046b488d221a1b1/src/backend/agent/history-tools.ts#L102-L125) checks individual terms. Its [history reader](https://github.com/openbot-hub/openbot/blob/31f8829a76f1c121cfcdf196d046b488d221a1b1/src/backend/agent/history-tools.ts#L982-L1006) also checks attachment metadata and progress traces. The small HQ fixture compares first results against a literal all-terms, newest-first baseline on plain text. The fixture deliberately includes accent differences, phrases, near matches, two-turn answers and controls. It does not measure an agent's ability to reformulate a query or its final answer.

On 2027-01-01 the HQ ranker returned the specified first result on 10 of 10 examples. The literal baseline returned it on 3. As an independent cross-check, I ran the pinned OpenBot module's `searchTerms` and `searchMatch` functions in isolation with the same inputs and newest-first ordering. The functions produced the same three first hits as the literal baseline. To reproduce that check, use the [fixture](../tests/hq-recall-quality.test.ts) in its original order. For each query parse the terms once, visit its messages newest first, and take the first index with a nonnegative match. Compare that one-based index with `expected`.

| Fixture group | Cases | HQ first hits | Isolated OpenBot matcher first hits |
| --- | ---: | ---: | ---: |
| Exact symbols, mixed case and equally good hits | 3 | 3 | 3 |
| Full phrase or word over a newer distraction | 2 | 2 | 0 |
| Latin accents | 2 | 2 | 0 |
| Two consecutive speakers | 2 | 2 | 0 |
| Labelled partial evidence | 1 | 1 | 0 |

These ten examples were chosen to test the new behavior. The partial case credits locating a lead. It cannot confirm the missing fact. The isolated check omits model retries, tools, attachments and both apps' user interfaces. It gives no estimate of typical performance, cost, or overall answer quality.

HQ searches local transcripts on demand. A full message match takes precedence over a two-turn match. A partial result is labelled so the Bot can verify it. Search supports dates, speakers and file names. A returned offset lets the Bot read beyond the first page. The tool omits private reasoning, tool arguments, raw attachment paths and values recognized by the shared secret masker. Masking is best effort. See [the host contract](hq-host.md#memory).

## Gaps to track

- [OpenBot workflows](https://github.com/openbot-hub/openbot/blob/31f8829a76f1c121cfcdf196d046b488d221a1b1/src/backend/workflows/workflows.ts) include GitHub and email handling. [HQ workflow triggers](hq-workflows.md#github-and-incoming-email) support signed branch pushes and newly opened issues through an existing forwarder. Incoming mail is limited to sender-filtered Gmail subjects in Apple Mail on a Mac and needs local consent.
- [OpenBot's memory store](https://github.com/openbot-hub/openbot/blob/31f8829a76f1c121cfcdf196d046b488d221a1b1/src/backend/agent-memory-store.ts#L235-L254) supports restoring archived memories. [HQ restores a missing note or a complete version](hq-note-history.md) and lets you undo either change. A single-note restore appends the selected note and preserves newer notes.
- Use dedicated test accounts to compare median setup time, successful task completion, time to first reply, total cost, and duplicate deliveries after network loss. Run on the same hardware and model, with the same inputs and permissions. Repeat on a physical iPhone and iPad and on each desktop platform. Simulated network or sleep events cannot establish real-device delivery.
