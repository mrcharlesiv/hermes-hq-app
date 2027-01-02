# Apple Watch app

A first version of an Apple Watch app for the iPhone app (#1149). It lists the bots of the gateways saved on the
iPhone, opens a bot's chat, sends typed or dictated messages, follows the reply, and answers the bot's questions and
approvals. It is meant for TestFlight first.

The watch app is left out of every build unless the build sets `HQ_WATCH=1`. Without it the phone source is put
together exactly as before.

## How it is built

- `native/watch/` holds the files once, at the paths they get in the phone source:
  - `WatchApp/`: the watch app (SwiftUI).
  - `WatchComplication/`: a WidgetKit complication that opens the app and wears the iPhone's app icon.
  - `HermesKit/Watch/`: the shapes and rules the iPhone app and the watch app both compile.
  - `App/Watch/`: the iPhone side (`WatchSync`, `WatchRelaySend`, `WatchOpenRouting`).
  - `WatchTests/` and `Tests/Watch/`: the watch's tests and the iPhone side's tests.
  - `ShareKit/MessageOrigin.swift`: hides the device line an older app added to a message. The watch adds none.
  - `project-watch.yml`: the three XcodeGen targets (`HermesWatch`, `HermesWatchComplication`, `HermesWatchTests`)
    and the `HermesWatch` scheme.
- `native/watch-app.patch` holds the iPhone app's hooks, cut against the phone source after every other patch, and
  adds `project-watch.yml` to `project.yml`.
- `scripts/workspace.py`, `add_watch(src)`: copies the folder, applies the patch, and makes the watch's pictures from
  this build's own app icons (the watch app's icon, and each icon of the picker at 120 px in light, dark and tinted
  for the complication). `assemble` calls it for a phone build when `HQ_WATCH=1`, before the strings and XcodeGen. A release
  that follows the assembly order by hand calls it at the same place. It stops with a message if the phone source already
  has a file at one of the watch's paths; nothing is replaced silently.

The watch app is embedded in the iPhone app (`HermesHQNative.app/Watch/HermesWatch.app`); the Mac build has none.
A build with it needs the watchOS platform installed in Xcode.

### Identity and signing

| Target | Bundle id | Needs |
| --- | --- | --- |
| `HermesWatch` | `<iPhone bundle id>.watchkitapp` | An App ID and a profile. No capability. |
| `HermesWatchComplication` | `<iPhone bundle id>.watchkitapp.face` | An App ID and a profile. No capability. |

- `scripts/ship.py` adds both profiles to the export when the archive has the watch app in it. A release script that
  puts the pinned `project.yml` back after assembly must keep the `project-watch.yml` line, or the watch app is left out.
- No App Group, no push, no HealthKit, no associated domain. The iPhone app's own entitlements and profile do not
  change.
- Keychain groups: `$(AppIdentifierPrefix)<watch bundle id>` (the sign-ins the iPhone handed over) and
  `$(AppIdentifierPrefix)ai.hermes.hqnative.watch.shared` (the app icon's name, shared with the complication).
- The version and build number are the project's, so they match the iPhone app's.
- The name under the icon is the iPhone app's (`HQ_BUNDLE_DISPLAY_NAME`, else `HQ_DISPLAY_NAME`). Wording inside the
  watch app calls the iPhone app "HQ".
- The watch app asks for the microphone (dictation). It has its own privacy manifest
  (`WatchApp/PrivacyInfo.xcprivacy`).
- The watch app's wording is English only; `scripts/localization.py` does not read `WatchApp/`.

## How it talks to the iPhone

WatchConnectivity only, and only while a paired watch has the app (`WCSession.isPaired`, `isWatchAppInstalled`).
On an iPhone without one, `WatchSync` activates the session at launch but builds no rows, reads no sign-in, adds no
observers and sends nothing. It retains only pending attention and raw current wait observations in memory, without
fingerprinting credentials. A watch paired later receives those with their original observation times and the current
Bots list. On iPad the session is never started.

- **Handoff** (`WatchSync` → application context, `WatchHandoff`): every saved Hermes gateway with its address and a
  short-lived sign-in (see below), which gateway is current, each gateway's bots in the Bots list's order with the id of the bot's chat, unread dot,
  pin and a short preview, the starred models, the dictation setting and the name of the app icon. OpenClaw gateways
  are left out. Sent again a second after a sign-in is written to the Keychain or the Bots list changes. The system
  keeps the application context on both devices as plain data until the next one replaces it.
- **Faces**: each bot's picture as a small PNG file (`transferFile`); the watch asks again for the ones it lacks.
- **Relay** (`WatchRelayMessage`, `WatchRelaySend`): a message the watch cannot post to the gateway itself is sent
  by the iPhone on the share extension's road (`ShareSender`), into the bot's own chat. The relay names the gateway,
  the chat and the sign-in it was written for; all three are checked again right before `prompt.submit`.
- **Bot menu**: the model and the thinking level of a chat are read and changed through the iPhone
  (`ShareSender.chatSettings`).
- **Hints**: when an approval or a question arrives or is settled on the iPhone, the watch is told to read its
  cards again.
- **Open on iPhone**: Handoff (`NSUserActivity` `ai.hermes.hq.watch.open-chat`); the iPhone opens the chat on the
  right gateway, at its newest end.

### The sign-in on the watch

`App/Watch/WatchSignIn.swift` decides what leaves the iPhone. Only what runs out by itself does:

| Sign-in | The watch gets | Stays on the iPhone |
| --- | --- | --- |
| Password | The access cookie (`hermes_session_at`), and the marker cookie `hermes_webapp_signin` when there is one | The refresh cookie and every other cookie |
| Browser (Nous, or the gateway's own login) | The access token and its expiry | The refresh token |
| Any, behind Cloudflare Access | Nothing. The watch says "Not supported yet" | The sign-in and the Access keys |
| Any, over the iPhone's SSH tunnel | Nothing. The watch says "Works only on your iPhone" | The sign-in and the SSH key |

- The access cookie lasts 12 hours unless the gateway's owner changed it (`dashboard.basic_auth.session_ttl_seconds`).
  Hermes's web app address asks for the marker beside it; the marker opens and renews nothing by itself.
- The iPhone renews. When the watch asks for a handoff (the app comes to the front, the sign-in has run out, the
  iPhone comes back into reach) the iPhone first renews the sign-ins that have run out, with one ordinary request
  each, and answers with the new ones. It does not renew a password sign-in earlier than that.
- A sign-in that has run out with the iPhone out of reach: the watch says "Sign-in expired. Bring your iPhone nearby
  to renew it. Unsent messages are kept." Unsent messages and a dictated draft stay on the watch.
- A renewed sign-in is the same sign-in: an open chat, a reply being followed and a message on its way go on. A new
  sign-in, a sign-out or another gateway stops the message before it is sent, and the watch keeps it. A sign-in saved
  by an HQ too old to have given it an id is recognised by its credentials only; the message the iPhone is sending at
  that moment still goes.
- The first preview handed over every cookie and the Access keys. This version uses another application context key and
  another Keychain item: it never reads the earlier ones, deletes the watch's stored one at launch, and its first
  handoff replaces the copy the system keeps on both devices.

The watch keeps the handoff in its own Keychain item (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), the faces
in its Application Support folder and a cache of the chats it opened in its Caches folder.

## How it talks to the gateway

Plain HTTPS requests from the watch to the gateway's own host and port, with the sign-in from the handoff. No
WebSocket (a watch app cannot keep one), no redirect followed.

| Need | Request | Without it |
| --- | --- | --- |
| A chat's messages | Hermes's own `GET /api/sessions/{id}/messages` | Needed. |
| Is the sign-in still good | Hermes's own `GET /api/auth/me`, on Try Again only | Needed. |
| Words from a recording | Hermes's own `POST /api/audio/transcribe`, when Dictation is set to Hermes | The system's dictation in the text input. |
| Is a turn running | Add-on `GET …/serve/working`, else `…/sessions/working` | A reply counts as done once it stops changing. |
| What the gateway can do | Add-on `GET …/watch/v1/capabilities?bot=` | See below. |
| Send | Add-on `POST …/watch/v1/sessions/{id}/messages` | The iPhone relays the message. |
| Follow a reply | Add-on `GET …/watch/v1/sessions/{id}/state` and `/events` (SSE, else long poll) | The chat is read again every 1.5 s. |
| Questions and approvals | Add-on `GET …/watch/asks`, `POST …/watch/asks/{id}` | No cards on the watch. |

`…` is `/api/plugins/hermes-hq-push`. The watch routes are described in the add-on's `docs/watch-api.md`.

### A gateway whose add-on has no watch API

- `capabilities` answers 404 or 501: remembered for ten minutes for that gateway and bot. The watch posts nothing to
  the gateway; a message goes through the iPhone, and the reply is read from the chat's messages. With the iPhone
  out of reach the message stays in the chat marked not sent ("Not sent. Keep your iPhone nearby and try again.").
  The iPhone relays only to its own current gateway; for another one the watch says which gateway to switch to.
- `capabilities` answers something else that is not a clear yes (an older add-on that does not know `bot=`): treated
  as unknown, not remembered, and the iPhone relays.
- `/watch/asks` answers 404: no question or approval cards; they are answered on the iPhone as before. The route is
  not polled; it is asked once more when the chat is opened again or the app comes to the front.
- None of these shows an error. The bots list, chats, sending through the iPhone and dictation work as above.

## Sending and keeping unsent words

The watch API is supplied by [hermes-hq-plugins#89](https://github.com/mrcharlesiv/hermes-hq-plugins/pull/89), version
0.9.116. Merge and release that add-on before enabling this first TestFlight build.

- A gateway refusal keeps the message as unsent. It is not silently sent again through the iPhone.
- An affirmative queue receipt needs a JSON boolean `ok: true`, a nonblank admission ID and a supported receipt
  state. A successful HTTP status with a page or an unclear body is not proof of delivery.
- An uncertain send stays on its original route and submission ID. Opening the chat, returning to the app or a fresh
  history read can settle it only from that exact ID in its original gateway, profile and session, never equal words.
- A full outbox refuses a new message visibly rather than evicting existing unsent words. A rejected dictated draft
  stays in review.
- An empty handoff explicitly marked `accountsUnread` keeps the watch's sign-in, unsent words, faces and chat cache.
  A readable sign-out clears them. Older empty handoffs without that flag still mean sign-out: there is no safe way
  to distinguish a legacy unreadable vault from a real sign-out.

## Testing

`tests/watch-assembly.test.ts` runs five offline Python checks of the workspace switch, assembly order, collision
refusal and build-owned icons (`npm exec -- tsx --test tests/watch-assembly.test.ts`). No Xcode or gateway is started.
The contract archive in `native/watch/WatchTests/Fixtures` is replayed by the watch tests; its README identifies the
recorded producer and the limits of that evidence. It is not a live check of the released add-on.

Put the phone source together with the watch and build it (the same flags as `scripts/check-mobile-regressions.sh`):

```sh
cd v2
HQ_WATCH=1 PYTHONPATH=scripts python3 -c 'from pathlib import Path; from workspace import BUILD, assemble
src = BUILD / "watch"; src.mkdir(parents=True); assemble(src, True)'
cd release/workspace/watch
flags=(-onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=YES AD_HOC_CODE_SIGNING_ALLOWED=YES
       DEVELOPMENT_TEAM= CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual ARCHS=arm64
       HQ_APP_BUNDLE_ID=com.hqbot.mobile.preview HQ_KEYCHAIN_SERVICE=com.hqbot.mobile.preview
       HQ_URL_SCHEME=hqbot-mobile-preview HQ_URL_NAME=com.hqbot.mobile.preview 'HQ_BUNDLE_DISPLAY_NAME=HQ Bot')

# The watch's own tests, on a watch simulator.
xcodebuild test -project HermesHQNative.xcodeproj -scheme HermesWatch \
  -destination 'platform=watchOS Simulator,id=<watch simulator>' -parallel-testing-enabled NO "${flags[@]}"

# The iPhone app with the watch app inside, and the iPhone side's tests (Tests/Watch).
xcodebuild build-for-testing -project HermesHQNative.xcodeproj -scheme HermesHQNative \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath ../watch-derived "${flags[@]}"
xcodebuild test-without-building -xctestrun ../watch-derived/Build/Products/*.xctestrun \
  -destination 'platform=iOS Simulator,id=<iPhone simulator>' -parallel-testing-enabled NO \
  -only-testing:HermesHQNativeTests
```

`HQ_WATCH=1 npm run build:ios` builds the simulator preview with the watch app inside.

To look at the watch app without a gateway, launch a Debug build in a watch simulator with
`-WatchDemoScreen <screen>`: `bots`, `chat`, `question`, `approval`, `gateways`, `rich`, `settings` and the others in
`WatchApp/WatchDemoScreen.swift`. The demo data is made up, and only a Debug build opens these screens.

A watch simulator cannot show what a real watch does with its network, WatchConnectivity delivery in the
background, or the microphone. Those need a paired iPhone and watch.

## Known limits

- The bots list and the sign-ins come from the iPhone; a watch that has never met the iPhone app shows
  "Open HQ on your iPhone".
- A sign-out or a removed gateway reaches the watch with the next handoff. A watch that is off or out of reach keeps
  the old sign-in until it next hears from the iPhone.
- The watch never renews a sign-in. On its own it stops when the access cookie or token runs out, until the iPhone is
  in reach again.
- Gateways behind Cloudflare Access are not supported yet.
- Gateways reached through the iPhone's SSH tunnel cannot be used from the watch. OpenClaw gateways are not listed.
- A gateway on a tailnet is reachable only while the iPhone carries the watch's traffic.
- Each bot shows its own chat, the one the iPhone's Bots list opens. The watch sends text only.
- "Open on iPhone" opens the chat at its newest end, not at the message the watch showed.
