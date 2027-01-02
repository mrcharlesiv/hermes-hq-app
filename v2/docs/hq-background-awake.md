# Idle sleep during standalone HQ work

When HQ runs a Bot on this computer, the Electron desktop asks the operating system to let active work continue through idle time. The display can turn off and the computer can lock. The request is temporary and best effort on macOS, Windows and Linux.

There is nothing to turn on. **Settings → General → Startup** shows whether the installed app can keep running after the last window closes. **Start HQ at login** controls automatic launch. It does not change sleep settings. **Quit** stops the host.

## What counts

| Activity | Effect on idle sleep |
| --- | --- |
| A local HQ Bot starts a reply | Counts from execution through saving its result, including model preparation, tools and work requested by a paired device. The model itself can be remote. |
| A Bot works in a hidden task chat, a channel chat, a scheduled or manual job, or a workflow step | Uses the same host runner. No open chat, visible window or connected client is required. |
| A reply asks for approval or an answer | Stops counting until all its requests settle. Another active reply can still keep the computer awake. A workflow paused for review has no executing step. |
| A run finishes, fails, is cancelled or loses its connection and ends | Its claim ends. Stop and read-only cancellation release it even if a driver takes longer to exit. Closing the service or removing the HQ account releases all its claims before cleanup. |
| A future schedule, queued message, task status, pending review, check-in, listener, background refresh or open connection | No claim. An isolated delivery after the Bot finishes, including sending an approved workflow result, has no separate hold. |

The host owns this decision. Closing or disconnecting a chat window or phone does not cancel an independent run. A connection loss that the driver cannot detect is bounded by the silence limit below. Remote Hermes and OpenClaw gateway work does not create a standalone Bot claim. The [dedicated Node service](hq-service.md) has no Electron power adapter and relies on its computer’s power policy.

## Limits and recovery

- **35 minutes without progress** ends protection for that reply. This allows a nearby model up to 30 minutes to load. Completing model preparation, starting an attempt, new reply or thinking text, summary output, tool activity and resuming after the last request refresh the deadline. Looking at status, scheduler ticks and driver notices do not. Fresh progress can restore protection. A single reply gets at most **six hours from its start**, including waits.
- **Ten minutes on battery** applies to a continuous stretch of eligible Bot work across overlapping replies and immediate queue handoffs. Progress and repeated power notifications do not reset it. Returning to AC removes the battery limit. An unavailable power reading uses the battery limit. HQ checks the local power source when work starts, on power events, on resume and once per minute during work, so an unreported change can take a minute to detect.
- Reaching a limit releases only the sleep request. It never cancels, retries, approves or starts work. The request cannot wake a sleeping computer for a future job. [Schedules](hq-host.md#starting-at-login-and-closing-windows) still coalesce missed times when HQ and the computer are available again.
- Explicit sleep, lid closure, logout, shutdown and OS power policy remain in control. Suspend releases the Bot hold. On resume HQ rechecks the deadlines, including time asleep, and uses its existing connection recovery. A confirmed quit or system shutdown drops all desktop holds without delaying shutdown for power management.

## Implementation and verification

[HostActivity](../electron/hqHost/awake.ts) tracks anonymous, in-memory execution scopes. It reports a single yes or no to [WorkAwake](../electron/keepAwake.ts). HQ shares one Electron `prevent-app-suspension` blocker with other app activity. Calls, audio and visible activity keep their existing rules, including the separate display hold for a visible reply. A failed power API call gets one delayed retry against the current owners. The operating system can still decline the request.

Power management reads no message contents, sends no network or model requests and changes no saved preferences, approvals or spending rules. Existing work can still incur its usual provider charges.

Run the deterministic checks from `v2` with Node 24 and installed dependencies.

```sh
node --import tsx --test tests/keep-awake.test.ts tests/hq-host-awake.test.ts
```

The tests use fake clocks and a recording blocker with the real host service, temporary data and a fictional driver. They check the requested holds and releases. Actual sleep behavior depends on the desktop and its power settings.
