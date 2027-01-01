# What changed, one file per pull request

When people will notice your change, add a file here named after it, such as `quiet-hours.json`. The next build's
release note is made from these.

```json
{
  "for": ["ios", "mac", "windows"],
  "kind": "new",
  "title": "Quiet hours",
  "detail": "Choose hours when Bots don't send alerts. Messages still arrive.",
  "test": "Set quiet hours to now, ask a Bot something and leave HQ. Check that no alert comes."
}
```

- `for`: `ios` for iPhone and iPad, `mac` and `windows` for the desktop app. Leave out the ones that don't change.
- `kind`: `new`, `improved` or `fixed`.
- `title`: up to 60 characters. `detail`: one or two plain sentences, up to 190 characters. Say what people can do now.
- `test`: optional, up to 160 characters. Say what a tester should try.

Don't add your pull request number or name. They are filled in when it lands.

Check it with `python3 scripts/release-notes.py next`. Skip the file for tests, docs and internal work, and say so in
the pull request. Android has no release notes yet, so it needs no file.
