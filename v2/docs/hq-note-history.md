# Version history for Bot notes

HQ keeps the 30 most recent earlier versions of each standalone Bot’s notes on the computer that runs it. Each entry shows when the notes changed, who saved them when known, and their size. A restore has its own label. An empty list of notes is a valid version, so you can undo a first note or recover from deleting all notes.

## Review and restore

On desktop, open **More → Memory → Version history**. This takes three clicks from chat. A visible **Memory** pin or a **Memory** search result takes one click, then one more for **Version history**.

On a paired iPhone or iPad, tap the **chat title → Bot Info → Brain → Notes → Version history**. This takes five taps when the tabs are visible. If large text puts Brain in the section menu, opening that menu adds a tap. The existing Notes editor is the home for standalone Bot memory on these devices. A Mac without history support keeps the original editor.

On each platform, choose a version to compare it with the current notes. HQ counts duplicate notes individually. The full texts show order and formatting. Under **Would add**, **Restore just this note…** lets you review and append one missing note while keeping every current note. It requires host support on paired devices. **Restore version…** and its confirmation replace the notes for future replies. **Undo** saves the displaced text again with a new revision. You can also select that version later while it remains in history. No review or restore sends a chat message.

You can compare versions while writing. Finish editing before restoring or clearing history. A change elsewhere makes the earlier review stale. Refresh the list and compare again. HQ leaves unsaved words on the device where you entered them.

## Retention and access

- Deleting a note removes it from the notes HQ supplies for new replies. Earlier copies may remain in history. **Clear history** and its confirmation delete every earlier version of this Bot’s notes, including any Undo target. The current notes stay. This cannot be undone.
- History belongs to one Bot. Copies and new Bots that reuse an old name start without it. Deleting the Bot removes its versions even if you keep its work folder. Disconnecting HQ keeps local data. Erasing saved Bot data removes it.
- Shared **About you** text and conversations have separate storage. Clearing history leaves messages, previous exports and independent copies alone. A fact mentioned in a conversation may still be visible there.
- HQ supplies only current notes to the model and includes only current notes in Bot backup exports. There is no history tool for the model. Version text stays out of ordinary note reads, search results, events, and phone disk caches. The private SQLite file has the same local access protections as saved chats. Computer backups and software with unrestricted access to that file are outside these controls.
- Read-only access permits inspection. Restore and clear require write access to this Bot. On paired devices, a Bot with Full access requires the corresponding phone permission to change it. The computer checks this again for each request.
- Current notes can contain up to 12,000 UTF-16 code units. Older, longer notes remain editable so they can be shortened. HQ skips oversized snapshots and blocks restores that could not be undone.

## Implementation

The auxiliary SQLite table `hq_note_versions` uses the Bot’s creation order. The current row carries revision metadata and a null body. Current text remains in `bots.memory`. The first change to a pre-existing list preserves the prior text with an unknown author. On a real change, the previous body, new metadata, bounded pruning and live edit commit in one transaction. Sequence order takes precedence over the wall clock. Desktop edits, paired saves, imports, `MEMORY.md`, `remember` and `forget` share this write path. Actor labels omit phone names, device identifiers and chat contents.

Desktop uses the standalone account’s `hqHost` actions. The corresponding paired methods are advertised in the handshake and reserved for authenticated phones and tablets.

| Desktop action | Paired method | Result |
| --- | --- | --- |
| `noteHistory` | `hq.notes.history` | Current notes, retention count and earlier metadata, newest first |
| `noteVersion` | `hq.notes.version` | One earlier text and the lines a restore would add or remove |
| `recoverNote` | `hq.notes.recover` | Restore one missing note by index in a new comparison of the same revisions |
| `restoreNotes` | `hq.notes.restore` | Fresh head and history after restoring a stored version |
| `clearNoteHistory` | `hq.notes.clearHistory` | Same head and empty history |

Desktop names the Bot with `profile`. Phones use `agentId`. Preview and restore require the current `revision` and a previous `id` owned by that Bot. Both writes require the current revision and explicit confirmation. A restore takes its text from the database. Undo uses the same operation with the head it displaced. Clients treat revisions as opaque, including the hash on the virtual memory file. A stale review, pruned version or missing target cannot overwrite current notes.
