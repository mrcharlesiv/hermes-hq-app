# Android

A separate Kotlin and Jetpack Compose app. It shares behavior with HQ 2 on the other devices, not code. Read
[the HQ 2 rules](../AGENTS.md) and the [Android guide](README.md) first.

- **Match iPhone behavior, use Android controls.** Find your area in the [workflow map](WORKFLOWS.md). It names the
  matching iPhone feature and the file to start in.
- **Keep the tap counts:** one for a pin, two through More, three through More → Settings.
- **Keep synced data compatible.** Pins, drafts and settings must still open in the desktop and iPhone apps.
- **Phone and tablet.** Check both, with light and dark, large text, TalkBack and a hardware keyboard.
- **Nothing private on shared surfaces.** Widgets, notifications and the recent-apps screen can be seen by others.
- **Never commit signing keys** or a Firebase configuration. The build must work without them.

## Check it

1. `./gradlew :app:testDebugUnitTest :app:lintDebug`
2. `./gradlew :app:assembleDebug :app:assembleDebugAndroidTest`
3. `python3 scripts/workflows.py` with the area number shows which device tests to run.

Run device tests only on a throwaway emulator with no real accounts, using the sample workspace.
