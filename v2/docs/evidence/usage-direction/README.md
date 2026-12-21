# Provider usage direction evidence

All captures use fictional, isolated fixtures. Electron images are 520 × 500 CSS pixels. Native images are iPhone simulator captures; no real gateway or account is used.

## Electron

`tests/usage-limits.spec.ts`, the two `Usage Bars` tests, drives the actual Appearance picker and search result, checks persistence and Reset Appearance, and switches the existing open provider panel through the normal owner-preferences event.

- `electron-left-light.png`, `electron-left-dark.png`: Show Left, with the selected Weekly allowance at 8% left.
- `electron-used-light.png`, `electron-used-dark.png`: Show Used, the same allowance at 92% used. Its red warning and risk ordering are unchanged.
- `electron-appearance-light.png`, `electron-appearance-dark.png`: compact Appearance picker and provider-only scope explanation.

The companion regression opens Quick thinking and verifies that Context remains 40% used across a direction change. Existing usage tests cover unknown readings, expired allowances, account identity and retained drafts.

Reproduce with `npm run build`, then `npx playwright test tests/usage-limits.spec.ts --grep 'Usage Bars'`.

## iPhone

The Debug-only disconnected lists fixture supplies Claude and Codex allowances in memory, and opens the production provider panel through its toolbar button. Launch flags: `-HQDemoLists -HQDemoStill YES -HQDemoUsage YES -HQDemoUsageOpen YES -hqn.usageBars left` (or `used`). Light and dark use the simulator's appearance override. Native Swift tests exercise the actual toolbar accessibility value and an already-open Quick thinking overlay, not only the pure percentage mapper.

The preference changes provider allowances only. Context/token fullness remains used, and warning colors and risk ordering continue to use allowance left. These images compare the two presentation choices; they are not screenshots of a signed-in gateway or a physical-device VoiceOver session.
