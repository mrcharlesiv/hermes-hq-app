# iPhone and iPad

HQ 2 for iPhone and iPad is the original app at a pinned commit plus the files in this folder.
[`scripts/workspace.py`](../scripts/workspace.py) copies that source and applies them in order, then `changes/` by date. Read
[the HQ 2 rules](../AGENTS.md) first.

- **Give a new change its own folder in [`changes/`](changes/README.md).** Don't add to the list in `workspace.py`. That way
  two people never edit the same lines.
- **Change the patch or the Swift file here,** never the assembled copy in `release/`. It is rebuilt each time.
- **New code goes in its own Swift file.** Keep the patch to the few lines that call it. Small patches survive.
- **Order matters.** A later patch may change the same lines as yours. After editing an older patch, assemble the whole
  app. A patch that applies alone can still break the next one.
- **Test fixes too.** If you touch a file that `phone-test-health.patch` also changes, regenerate that patch.
- **Both devices, both services.** Check iPhone and iPad, Hermes and OpenClaw, light and dark, the smallest width and
  large text.
- **The gateway may be older than the app.** Hide what it can't do, or say what to update. Keep synced settings
  readable by the app version before this one.
- **Design:** see [iPhone navigation](../DESIGN.md#native-iphone-navigation),
  [iPhone and iPad work](../DESIGN.md#iphone-and-ipad-work) and
  [native workspace](../DESIGN.md#native-workspace-and-local-state).

## Check it

Set `HQ_WORKSPACE_SOURCE` to a clone of the public app that contains the revision in `workspace.py`.

1. `npm run build:ios` proves that every patch still applies and the app builds.
2. `bash scripts/check-mobile-regressions.sh SuiteName` runs the suites you name. `--full` runs them all.
3. `HQ_SIM_MORE=1 npm run test:ios-native` walks the real screens. Run it again with
   `HQ_SIM_DEVICE=com.apple.CoreSimulator.SimDeviceType.iPad-mini-A17-Pro`.
4. `npm run test:ios-tiles` for Tiles.

Say what you did not try, such as a real phone.
