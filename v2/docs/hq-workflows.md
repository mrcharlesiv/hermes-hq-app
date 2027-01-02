# Workflows for standalone Bots

Open **More → Jobs → Workflows** on desktop, iPhone or iPad. A Jobs pin or a Jobs search result saves one selection. New workflow opens the form. Save enables a new trigger without starting a manual run. Choose a workflow to run it, pause future triggers, review progress, approve or decline a step, stop a run, retry a failure, edit or delete. An existing run keeps its own definition and results. Editing and deleting wait for active runs to finish or stop.

The owner receives the result in a new unread chat. For message triggers the owner is also the Bot that received the original message. A step uses the selected Bot's model and receives the most recent completed result, falling back to the event text. **Only if input contains** does a case-insensitive literal check. An empty condition always matches. A skipped step leaves the last output in place. If every step is skipped, nothing is delivered. A workflow can have 1–12 steps, with up to 4,000 characters of instructions each and 16,000 characters per input or result. A five-field cron expression follows the computer's clock. HQ needs to be open and the computer awake. Missed occurrences coalesce, and a schedule skips an occurrence while a previous run is active.

## A reviewed Slack reply with Notion

1. In **Connect Apps** on desktop or **Connectors** on a paired device, choose the Bot. Sign in directly to Notion and connect [Slack messaging](hq-messaging.md). Choose an Ask first Bot with a local or API model. Limit Slack to the intended people and channel.
2. In **Jobs → Workflows**, choose **Slack reply with Notion**. Review the two prompts and the destination. You can choose a different Bot for each step. Give the first Bot direct Notion access. Save only when ready to accept incoming messages.
3. An allowed request appears in the workflow’s run history. Check the sender and input before approving research. This step exposes only the first-party Notion read tools, even if the Bot usually has write access. The lookup and results go to the selected model. Changing the connection invalidates the saved permission.
4. The second Bot drafts a reply from those facts. Check the original conversation and the **Reply draft**. Choose **Approve and send** to send it as written, **Edit draft** to revise it, or **Decline** to keep the original in HQ. Automatic tool approval cannot grant either workflow decision.

For a scheduled example, choose **Weekday briefing**. Review the default 9 AM schedule, the Bot and its task access. The result arrives as a new chat. Templates are editable drafts and do nothing until saved.

## Edit a reply before approval

On desktop, iPhone and iPad, **More → Jobs → Workflows → the workflow** takes four selections. A Jobs pin or a Jobs search result takes three through the workflow. To choose another run, open **Run history** and select it. Only message workflows with **Reply after approval** have an outgoing draft.

1. Choose **Edit draft**. Only the reply text can change. Check the service, channel, thread or message, and sender. Expand **Original draft** and **Untrusted input** to compare the Bot’s answer with the incoming request.
2. Choose **Review draft**. Read the full **Edited reply**, including line breaks. You can go back to **Edit draft**. HQ keeps unsent edits on this device. Editing, reviewing and copying never start a Bot or send a message. Closing asks before discarding changes.
3. Choose **Approve and send** to send the reviewed version to the original conversation. The step result remains in **Run history**. The delivery receipt records the exact confirmed reply. If another device has already decided or the workflow changed, use **Copy draft** to keep your text and reopen the run before making another decision.

If HQ cannot confirm delivery, check the original conversation. **Copy draft** copies the approved text without retrying. **Retry failed step** returns delivery to review. The text stays fixed because part of it may already have arrived. Approving again resumes delivery without running the Bots again. A lost acknowledgement can still mean the service accepted a message.

## Messaging behavior

The service binds the authenticated [messaging adapters](hq-messaging.md) to the workflow engine before listening. The transport checks the account, sender and audience and records each receipt before dispatch. It ignores the Bot's own messages. An enabled matching workflow consumes the event even if it is already recorded, at capacity or no longer authorized. Unmatched events use normal Bot chat. Multiple independently enabled workflows can match the same event. Configure only one reply workflow per audience if you want one answer.

A workflow accepts up to 20 events a minute and 10 active runs. Its event key includes platform, account grant, channel and event ID. The workflow retains receipts for at least seven days. The messaging account also retains its last 512 receipts. Delivery rechecks the receipt, Bot, sender, original grant and thread. Removing and reconnecting an account invalidates delivery for the old grant. An interrupted delivery never retries automatically. A reviewed retry skips all message parts previously acknowledged and recorded by HQ. If an external service accepted a part but its response was lost, inspect the conversation before trying again.

Incoming messages and webhooks run without prior chats, skills, notes or personal details. They require a local or API model. Only a reviewed message step can request read-only Notion access. Webhooks have no tools. Manual and scheduled steps can use the Bot’s ordinary tools and installed model providers. Existing access and spending limits still apply.

## Local webhook

Select Webhook and enter a random 32–128 character token of letters and digits. Only the SHA-256 verifier is stored. A blank replacement keeps the existing verifier. Enter a new token to rotate it. Jobs shows a local URL when saved. Use the endpoint on the computer running HQ.

```http
POST /workflows/<workflow-id> HTTP/1.1
Host: 127.0.0.1:18937
Authorization: Bearer <token>
Content-Type: application/json

{"eventId":"order-123","text":"The proofs arrived."}
```

Only enabled Webhook and GitHub triggers open the shared IPv4 loopback listener. It rejects browser origins and credentials in the URL. The body limit is 64 KiB. A valid event or duplicate returns 202, a bad token or endpoint 401, bad data 400, unsupported content type 415, oversize 413 and temporary unavailability 503. The sender chooses a unique event ID and keeps it for retries. The endpoint never accepts a Bot choice, prompt override, approval, callback URL or destination from the body.

## GitHub and incoming email

On desktop, paired iPhone and paired iPad, open **More → Jobs → Workflows → New workflow → Trigger** and choose **GitHub** or **Gmail in Apple Mail**. That takes six selections, or five from a visible Jobs pin or Jobs search result. Older hosts omit unsupported sources. Saving, choosing an event, connecting an account and approving a run are separate actions.

Both sources deliver to a new HQ chat with the owner. The selected local or API model receives the step prompt and the event or previous result as untrusted data. It gets no chat history, Bot instructions, notes, tools or fallback model. Neither source can send replies, post to GitHub or start with **Run now**. Review the input in **Run history**. Existing device permissions, model spending limits, event limits and the ten active runs per workflow still apply.

### GitHub

1. Enter the full repository name, such as `orchard/garden`, and its numeric repository ID. The repository's GitHub API record has both `full_name` and `id`. Choose **Branch push** or **Issue opened**. Add instructions such as “Summarize the issue title and suggest a triage label.” Turn on **Ask before this step** if you want to review the input first.
2. Enter a unique random 32–128 character webhook token and save. HQ encrypts the signing secret with the computer's secure storage. A blank replacement keeps the same secret for the same repository ID. Changing IDs or switching between GitHub and a generic Webhook requires a new token.
3. Use an existing trusted forwarder on the computer running HQ. Forward only this workflow's POST path to the local URL shown after saving. Preserve the raw JSON bytes, content type and the `X-GitHub-Event`, `X-GitHub-Delivery` and `X-Hub-Signature-256` headers. Keep payloads and secrets out of logs. HQ provides no public endpoint or forwarding service. GitHub cannot deliver directly to loopback.
4. In the repository's webhook settings, use the forwarder's HTTPS address, `application/json`, the same secret and the matching Pushes or Issues subscription. Keep SSL verification on. Check the ping response, then try a small branch push or open an issue. A ping starts no run.

HQ [checks the signature](https://docs.github.com/en/webhooks/using-webhooks/validating-webhook-deliveries) before parsing and matches both repository identifiers. The [delivery ID](https://docs.github.com/en/webhooks/webhook-events-and-payloads#delivery-headers) and a digest of the signed body independently suppress repeats for at least seven days. The 64 KiB limit includes all commits in the payload. Larger deliveries are rejected. Branch pushes provide the branch and resulting commit ID. Tags and deletions are ignored. Newly opened issues provide the number and title, up to 512 characters. HQ discards issue bodies, commit messages and author details.

### Gmail in Apple Mail

1. On the installed Mac app, open **More → Connect Apps**. Choose the owner Bot and enable **Gmail in Apple Mail**. Choose the Gmail inbox in the Mac dialog and allow Mail automation. This existing connector also lets the Bot read recent message text when used separately in chat. The workflow only checks headers and reads matching subjects.
2. In the workflow editor on any supported device, select that owner and enter one sender address. Use a simple address such as `grower@example.org`. Add instructions, then save with HQ in front on the Mac. Review the Bot, account and sender in the separate Mac prompt. Choose **Allow inbox checks** to enable this scope. Every save asks again. A paired device cannot approve this prompt.
3. Keep HQ open and the Mac awake. HQ checks up to 50 recent Inbox messages about once a minute, one workflow at a time. It considers messages received after saving or resuming and within the last 24 hours. Older mail, messages moved out of the Inbox, delayed sync and large bursts can be missed. A pause stops future checks. Restarting retains the cutoff and deduplication history.
4. Matching sender, subject (up to 500 characters) and receipt time appear in run history, including on paired devices. The address is a case-insensitive filter. It can be forged. Treat subjects as untrusted. The trigger never reads message bodies, follows links, downloads attachments, marks mail read or sends mail. Every step requires **Approve once** before the owner Bot's model receives input. Decline to skip model use.

The trigger binds to the account selected in Mail, the Bot's Google access revision and the authoring device. Changing the connection invalidates the workflow, including after reconnecting the same address. Review and save again. A failed read is retried while enabled. Disconnect Gmail in Connect Apps to revoke access. This source requires the installed Mac host with Apple Mail. Windows, Linux, headless hosts, other email providers and Composio Gmail accounts lack this adapter. An iPhone or iPad manages the workflow through the paired Mac.

## State and access

The shared [wire types](../src/shared/hqWorkflows.ts) describe `hq.workflows.list`, `hq.workflows.get` and `hq.workflows.change`. The first two are read methods. The third requires management access or an authenticated, permitted paired device. The desktop uses the corresponding `hqHost` operations in its own HQ account only. A phone hides the control on older Macs. It never caches drafts or decisions in shared preferences.

The optional `reply` in a run’s detail advertises reviewed delivery. Without it, a paired device keeps the existing approval flow and hides editing. `approveReply` carries the exact `replyText` and the existing workflow and run identifiers and versions. The host validates the final reply gate and requires nonblank text of at most 16,000 UTF-16 units. It takes all routing data from the stored event. The first delivery approval fixes the text before dispatch, including across restarts. Older approvals without text fix the original Bot result. An older client can approve that original, but an edited retry requires a client that can show and confirm its exact text.

Mutations name the owner and current revision. Decisions, stop and retry also name the run and its version. Every referenced Bot is checked before and after an edit, including an otherwise hidden Full access Bot that an edit would drop. Each dispatch rechecks the recorded device grants and Bot identity, model, folder and access. If those settings change, review and save the definition again. Removing a participating Bot removes the associated workflows and run records. Pausing stops future triggers. A manual run and in-progress work are separate.

The host owns three auxiliary tables in its private SQLite database. They contain workflows, run snapshots with per-step receipts, and deduplication keys. They stay on this installation and are omitted from portable backups. A save never copies the webhook token into run history. Completed history is trimmed on admission to about 30 runs per workflow. A run with 100 receipts cannot retry again.

Each transition commits before dispatch. A queued step resumes on restart. A running step with a durable successful Bot reply consumes that reply without launching again. Otherwise the run fails for review. Waiting gates survive restart. Retry reuses prior completed outputs and retries only the failed step, with fresh approval where applicable. Inspect partial work before retrying a step that might have changed something. No database transaction can undo an external tool effect or guarantee exactly-once delivery by another service. Delivery to the owner's new HQ chat commits in the same transaction as completion.
