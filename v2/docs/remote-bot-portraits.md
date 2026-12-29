# Remote Bot portraits on Mac

This follows section A of `all-gateways-feedback.md`. Mac Electron only. The owning-window `Face` is unchanged. The shared `linkedFace()` and `safePresence()` privacy projections remain drawing-only.

## Boundary

`gatewayBrowse` has two additional narrow actions: `portrait` and `portraitStop`. The ordinary top-frame/window IPC guard still applies. Unknown fields, including RPC names, asset selectors and URLs, are refused. A Browse request must match this window's live view and offered row **and** its exact source/profile. A supplied stale row never falls back to saved membership. Without a row, only an existing saved link can retain its source directory; the owner must freshly offer that profile before an asset is read. There is no request for arbitrary files or remote URLs.

The source broker supplies a private profile descriptor from the owner's actual roster. Its scope includes the account/permission grant, transport generation and offline epoch. A source with a window uses that window's authenticated Hermes client. A source without a window uses its retained `DirectoryReader` connection. Both call the same `profiles.get_asset` avatar operation used by `store.fetchPortrait`, with profile and asset fixed in main. Profile visibility and identity are checked again after the directory read, queue wait and asset read. Old requests never switch to a replacement client. OpenClaw has no provider here.

The response contains only `Uint8Array` image bytes. Source RPC/decoder failures are replaced with a fixed unavailable error, never forwarded diagnostics. It has no source URL, path, asset reference, profile metadata, account token or headers. `nativeImage` decodes and re-encodes to PNG, removing metadata/trailing payloads; the output is at most 96 pixels on its longest side. The renderer creates a component-local Blob URL and revokes it on replacement/unmount. Bytes and Blob URLs never enter saved links, generic presence, localStorage or the chat store.

## Budgets and fallback

- Input: PNG/JPEG only, canonical base64, at most 2,000,000 bytes. Validate signatures and encoded dimensions before decoding; at most 4,096 pixels per side and 4,000,000 total pixels. Validate decoded dimensions too. SVG, mislabeled data and unsupported raster formats retain the drawing.
- Output: static re-encoded PNG, at most 100,000 bytes; no enlargement below 96 pixels.
- Process cache: LRU, at most 96 entries and 4,000,000 bytes. Its key contains source, profile, account/connection scope, picture revision and revocation epoch. Every hit rechecks current authorization. Returning a copy prevents cross-window mutation.
- Photo lane: at most two active and 24 queued, with compatible work coalesced and a five-second asset-read timeout. Directory reads reuse the existing source broker and shared directory budget; they do not fetch histories, inboxes or open windows. At most 96 visible saved-link portrait leases per window; each is released on leaving the viewport, unmount or window navigation/closure.
- Loading starts at viewport intersection. There is no new polling, retry timer, permission prompt, toast or loading layout. The existing drawing occupies the same dimensions until valid pixels arrive. Offline, unsupported, oversized, malformed and busy results keep it.
- The broker compares private owner-side picture revisions, source lifetimes and online state when roster/presence changes arrive. Ordinary unread/working updates do not refetch images. Disconnect, account replacement/removal, hidden/removed profile, picture replacement/removal and source-directory retirement revoke old pixels and fence pending reads. A new picture is discovered through an existing roster refresh or explicit refresh, not a new polling loop.

## Conversation lifetime and quiet invalidation

The shared conversation `sourceGeneration()` keeps its pre-portrait semantics. The owner's default socket incarnation belongs only to the private portrait version, and transport availability is tracked before the renderer's debounced presence update. This lets a linked adapter deliver its connection-loss event before the original conversation lifetime is retired; it cannot return pixels from an earlier socket.

Last-reader retirement clears bytes/fences pending reads **silently**, without broadcasting a renderer renewal trigger. Picture notifications compare sorted private picture versions and availability, not unread/order changes or repeated unavailable transport epochs. A newly eligible closed directory after wake has one availability edge so its visible saved link can re-read; it does not poll. The lifetime regression saves a link through the picker, scrolls it into view, then drops the owner's sockets. It requires the drawing followed by a fresh avatar read. It counts portrait IPC, `gatewayPortraitChanged` deliveries and `profiles.get_asset` calls before and after reconnect and while closed, sleeping, reconnecting, offline and removed. Each idle window must have zero traffic. It also measures quit latency. The owner-review regression retains its original focus checks and also measures quit while disconnected.

## Reuse in the sibling New Chat picker

`LinkedFace` now accepts `source={source.id}` and delegates to `SourceFace`, retaining its normal drawing as fallback. The All Gateways list, remote header and explicit saved-link list use it. On `v2/allgw-6-mode-lists`, change the 28-pixel face in `src/components/AllGatewayChatChoice.tsx` to pass `source={source.id}` to that same component in each offered Bot choice. Keep the existing source/view directory mounted while the picker is open so `SourceFace` can find its exact current row in `allGatewaySections`. Use the source's ordinary local `Face` for this window's Bots. Do not copy image data into chooser destinations or saved links, and do not infer an owner by Bot display name. No changes were made to that sibling branch.

## Verification

`gateway-portraits.test.ts` exercises source/profile/offer refusal, window and generation binding, account change, stale awaits/queues, input type and pixel limits, SVG rejection, revocation, LRU count/byte bounds, copy isolation and bounded concurrency. The first run failed on the missing source-broker portrait method before its implementation.

`gateway-portraits-workspace.spec.ts` uses canvas-generated fictional swatches with duplicate Jasper/profile IDs on two gateways. It checks actual image pixels in the list and remote header, changing the remote picture, saved links with a closed/open source, stale Browse grants even with saved membership, offline fallback, unchanged presence/saved-link projections, and light/dark/compact screenshots. Existing source-broker and linked/embedded owner-read regressions remain required. Actual run receipts and limitations are recorded in the local handoff; the existence of these tests is not a claim that every gate passed.
