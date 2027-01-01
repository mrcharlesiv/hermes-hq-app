# One folder per iPhone or iPad change

Add a folder here instead of editing `scripts/workspace.py`. Two people can then work at the same time without
touching the same file.

Name it with today's date and a short name, such as `2027-01-31-quiet-hours`. Folders go on in that order, after
everything `workspace.py` lists.

| Put this in the folder | What happens |
| --- | --- |
| `mobile.patch` | Edits to existing files of the iPhone and iPad app |
| `mobile/App/Sessions/QuietHours.swift` | A new file, copied to `App/Sessions/QuietHours.swift` |
| `mobile/Tests/Chat/QuietHoursTests.swift` | A new test suite. `check-mobile-regressions.sh` runs it on its own |
| `mac.patch`, `mac/` | The same, for the native Mac companion only |
| `all.patch`, `all/` | The same, for both |

Use only the ones you need. Keep new code in new files, and the patch to the few lines that call it.

If your change needs one that isn't merged yet, say so in the pull request and give yours the later date.

To edit a change that is already here, edit its folder.
