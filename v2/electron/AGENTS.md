# Desktop: Mac, Windows and Linux

These rules cover `electron/`, `src/`, `packaging/` and the desktop tests. Read [the HQ 2 rules](../AGENTS.md) first.

- **One app, every computer.** Mac, Windows and Linux share this code. Put a system difference behind a small adapter
  and keep what people see the same. Say in the pull request which systems you ran it on.
- **The window is not trusted.** `src/` draws the screen. Files, keys, processes and the network belong to `electron/`.
  Keep context isolation, the sandbox and the sender checks. Check every value the window sends.
- **Keys stay out of sight.** Never put a key, token or gateway address in a log, an error or a saved report.
- **`electron/main.ts` and `src/store.ts` are the busiest files here.** Put new work in its own module and add only the
  call to it. This keeps pull requests from colliding.
- **Words:** use the existing wording and add new text to `src/shared/chinese.json` as
  [localization](../docs/localization.md) describes. Say "this computer" unless only a Mac can do it.
- **Design:** start at [Find the closest workflow](../DESIGN.md#before-opening-a-pr), then
  [desktop navigation](../DESIGN.md#desktop-navigation) and [states](../DESIGN.md#states-and-recovery).

## Check it

1. `npm run typecheck`, then the tests nearest your change: `npx playwright test tests/NAME.spec.ts`.
2. `npm run check:design` for anything visible. If the whole run times out, run its files one at a time.
3. `npm run check` for shared behavior.

A failure may be the computer, not the code. Some tests fail when another app covers the test window, because HQ pauses
while hidden. Voice tests fail when the computer is very busy. Rerun each one alone with the window in view.
