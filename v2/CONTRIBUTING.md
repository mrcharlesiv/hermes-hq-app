# Changing HQ 2

Start with the [contributor guide](../CONTRIBUTING.md) at the top of this repository. It covers the CLA, what needs an
approved idea first, and what happens after you open a pull request. This page has the parts that only apply to HQ 2.

Before you edit, read the [design guide](DESIGN.md#before-opening-a-pr) and try the nearest existing screen on desktop,
iPhone and iPad. Decide who owns the change, where people will look for it and what should still be there when they return.

## Fill in the form

GitHub shows the [form](.github/pull_request_template.md) when you open a pull request. Keep its headings, because a
check reads them. Replace the prompts with what you saw, and tick an item only after you checked it.

| Section | What a reviewer needs |
| --- | --- |
| Change | What was difficult, and what people can do now. |
| Kind | One tick. A new feature names its approved issue. |
| Navigation | One ordinary route per place and device, plus each pin. Use the format below. |
| Simplicity | The existing screen or part you reused, and why any new page, option or level is needed. |
| Design evidence | Before and after pictures or a recording with made-up data. Include the smallest screen and one hard state, such as empty or failed. If nothing looks different, say how you compared. |
| Verification | Commands, results, skipped checks and what you did not try. Name the test for a new or moved route. |
| Release note | The file you added in [release-notes/next](release-notes/next/README.md), or `None — ` and the reason. |

**Nothing to see?** Replace the whole Navigation section with a line such as `No UI change — Only the packaging script
changed.` Leave out Simplicity and the three boxes under Verification. If you touched screens, styles or iPhone patches,
keep Design evidence and explain what stayed the same. A change to wording, shortcuts, focus or error messages counts as
something to see. The [check](.github/check-pr.mjs) lists the files.

### Show the ordinary route

Start in chat with menus closed or on another mobile tab with the tab controls visible and More at its root. Use the actual control names. Separate clicks or taps with `→` or `->`. The check reports counts in line order. Omit noninteractive headings, scrolling, typed queries and numeric totals. Keep confirmations, shortcuts, direct search and any extra steps needed to reveal the tabs in Verification. See [navigation limits](DESIGN.md#navigation-limits).

For example, a change to the Appearance page uses these lines under Navigation.

```md
- Desktop | settings | Settings → Appearance
- iPhone | settings | More → Settings → Appearance
- iPad | settings | More → Settings → Appearance
```

For a change to Jobs on a gateway where it can be pinned, include both paths. Each pin needs the same final label on the same platform. If a tab shortens the name, use the destination name on both lines and record the tab label in Verification. For example, the [iPad Connectors tab](tests/ios/Marketplace.swift) opens **Built-in Connectors**.

```md
- Desktop | work | More → Jobs
- Desktop | pin | Jobs
- iPhone | work | More → Jobs
- iPhone | pin | Jobs
- iPad | work | More → Jobs
- iPad | pin | Jobs
```

| Kind | What to report |
| --- | --- |
| `index` | The list itself. Use `More` on any device, `Settings` on desktop or `More → Settings` on mobile. |
| `pin` | One visible pin such as `Jobs`. Also report its ordinary `work`, `settings` or `detail` route. |
| `work` | Two actions via More, including top-level marketplace entries. |
| `settings` | Use the standard route above. On desktop at ≤800 px, verify the additional **Settings navigation** click and report it in Verification. |
| `detail` | Include the parent and every selection, such as `More → Connect Apps → Composio` or mobile `More → Settings → Appearance → App Icon`. Explain each extra level in Simplicity. |
| `action` | One control or a local menu and command. Use `Inspector` on desktop and iPad or `Chat Actions → Inspector` on iPhone. On desktop, `Settings → Add gateway`, `Settings → Manage gateways` and `Settings → Switch` act on General in two clicks at all widths. |
| `in place` | Zero navigation. Name one existing surface, such as `Chat composer`, for an inline change. |
| `unavailable` | Give the specific device or capability limitation. At least one platform must have a supported route. |

## Verify before review

1. Use Node 24 and `npm ci`. Check a draft of the form with `npm run check:pr -- /path/to/pr.md origin/main`.
2. Follow the [design checklist](DESIGN.md#reviewing-a-change). Run `npm run check:design` for changes people can see and `npm run check` for shared behavior. Update the [desktop placement tests](tests/placement-workspace.spec.ts) and [mobile tests](tests/ios/Workspaces.swift) when changing routes. For a shared design rule, update the guide, implementation and tests together.
3. For iPhone and iPad, put your change in its own folder in [native/changes](native/changes/README.md). On a Mac with the [native build prerequisites](README.md), set `HQ_WORKSPACE_SOURCE` to a clone of this repository containing the revision in [workspace.py](scripts/workspace.py). Run `npm run test:ios-tabs` and `npm run build:ios`. Run `HQ_SIM_MORE=1 npm run test:ios-native` on iPhone and repeat with `HQ_SIM_DEVICE=com.apple.CoreSimulator.SimDeviceType.iPad-mini-A17-Pro` on iPad. For Tiles, include `npm run test:ios-tiles`.
4. Use the [desktop](tests/support/fixture.ts) and [mobile](tests/ios/gateway.py) fictional fixtures. Leave out real chats, accounts, credentials and private paths. For a failed screenshot comparison, download `hq-visual-comparisons` from the check and look at expected, actual and diff. Follow the [reference procedure](DESIGN.md#updating-a-visual-reference) only for a change you meant to make.

**Reviewers** should replay the routes, compare the pictures with the nearest existing screen and try to return with an unsent draft. Look for duplicate homes, hidden steps, untested states, missing devices and unnecessary choices. The check can count the steps a form lists. Only a walkthrough shows that they describe the real change.
