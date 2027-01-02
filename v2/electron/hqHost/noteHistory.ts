import { createHash, randomBytes } from 'node:crypto'
import type { DatabaseSync } from 'node:sqlite'
import type { HQNoteActor, HQNoteHistory, HQNotePreview, HQNotes, HQNoteVersion } from '../../src/shared/hqHost'
import { readNotes } from '../../src/shared/hqNotes'
import { memoryLimit } from './prompt'
import type { StoredBot } from './store'
import { HostError } from './types'

export const previousNotes = 30
const changed = () => new HostError('CONFLICT', 'These notes or their history changed. Refresh and try again.')
const stamp = (order: number, at: number, text: string) =>
  createHash('sha256').update(JSON.stringify([order, at, text])).digest('hex')

// Compare notes, including duplicates, in linear time. Full text still shows moves and formatting.
function extra(first: string[], second: string[]) {
  const counts = new Map<string, number>()
  for (const line of second) counts.set(line, (counts.get(line) ?? 0) + 1)
  return first.filter(line => {
    const left = counts.get(line) ?? 0
    if (!left) return true
    counts.set(line, left - 1)
    return false
  })
}

/**
 * Local auxiliary table, deliberately absent from backupStore's portable tables.
 * Only the head has a NULL body. Its text lives in bots.memory as before. The
 * creation order belongs to this Bot even when a later Bot reuses its handle.
 */
export class NoteHistory {
  constructor(private db: DatabaseSync) {
    db.exec(`CREATE TABLE IF NOT EXISTS hq_note_versions (
      seq INTEGER PRIMARY KEY, bot INTEGER NOT NULL, id TEXT UNIQUE NOT NULL, at INTEGER NOT NULL,
      actor TEXT NOT NULL, restored INTEGER NOT NULL, size INTEGER NOT NULL, stamp TEXT NOT NULL, body TEXT
    );
    CREATE INDEX IF NOT EXISTS hq_notes_bot ON hq_note_versions(bot, seq);
    CREATE UNIQUE INDEX IF NOT EXISTS hq_notes_head ON hq_note_versions(bot) WHERE body IS NULL;
    -- An older HQ can remove a Bot without knowing about this table.
    DELETE FROM hq_note_versions WHERE bot NOT IN (SELECT ord FROM bots);`)
  }

  private head(bot: StoredBot): HQNoteVersion {
    const digest = stamp(bot.order, bot.memoryAt, bot.memory)
    const row = this.db.prepare('SELECT id, actor, restored, stamp FROM hq_note_versions WHERE bot=? AND body IS NULL').get(bot.order)
    const common = { at: bot.memoryAt, size: bot.memory.length }
    if (row?.stamp === digest) return { ...common, id: String(row.id), actor: row.actor as HQNoteActor, restored: !!row.restored }
    // Existing databases, restored backups and edits by older HQ have no matching head.
    const id = row ? createHash('sha256').update(String(row.id) + digest).digest('hex') : digest
    return { ...common, id, actor: 'unknown', restored: false }
  }

  current(bot: StoredBot): HQNotes {
    return { revision: this.head(bot).id, text: bot.memory, limit: memoryLimit }
  }

  list(bot: StoredBot): HQNoteHistory {
    const head = this.head(bot)
    const rows = this.db.prepare(`SELECT id, at, actor, restored, size FROM hq_note_versions
      WHERE bot=? AND body IS NOT NULL ORDER BY seq DESC LIMIT ?`).all(bot.order, previousNotes)
    return {
      agentId: bot.id, current: { ...head, revision: head.id, text: bot.memory, limit: memoryLimit },
      versions: rows.map(row => ({
        id: String(row.id), at: Number(row.at), actor: row.actor as HQNoteActor, restored: !!row.restored, size: Number(row.size),
      })),
      keep: previousNotes,
    }
  }

  /** Called in the same transaction as the write, including imports and model tools. */
  record(bot: StoredBot, text: string, at: number, actor: HQNoteActor, restored: boolean) {
    const head = this.head(bot)
    // Legacy notes over the limit can still shrink, but never keep an unbounded or truncated copy.
    this.db.prepare('DELETE FROM hq_note_versions WHERE bot=? AND body IS NULL').run(bot.order)
    const insert = this.db.prepare(`INSERT INTO hq_note_versions(bot, id, at, actor, restored, size, stamp, body)
      VALUES(?, ?, ?, ?, ?, ?, ?, ?)`)
    if (head.size <= memoryLimit)
      insert.run(bot.order, head.id, head.at, head.actor, +head.restored, head.size, '', bot.memory)
    // Fresh even when restoring identical text after intervening edits, or the clock goes backwards.
    insert.run(bot.order, randomBytes(32).toString('hex'), at, actor, +restored, text.length, stamp(bot.order, at, text), null)
    this.db.prepare(`DELETE FROM hq_note_versions WHERE bot=? AND seq IN
      (SELECT seq FROM hq_note_versions WHERE bot=? AND body IS NOT NULL ORDER BY seq DESC LIMIT -1 OFFSET ?)`)
      .run(bot.order, bot.order, previousNotes)
  }

  preview(bot: StoredBot, revision: unknown, id: unknown): HQNotePreview {
    if (revision !== this.head(bot).id || typeof id !== 'string' || !/^[0-9a-f]{64}$/.test(id)) throw changed()
    const row = this.db.prepare('SELECT body FROM hq_note_versions WHERE bot=? AND id=? AND body IS NOT NULL').get(bot.order, id)
    if (typeof row?.body !== 'string' || row.body.length > memoryLimit) throw changed()
    const now = readNotes(bot.memory).map(note => note.text)
    const then = readNotes(row.body).map(note => note.text)
    return {
      agentId: bot.id, text: row.body, revision: id, limit: memoryLimit,
      added: extra(then, now), removed: extra(now, then),
    }
  }

  clear(bot: StoredBot, revision: unknown) {
    if (revision !== this.head(bot).id) throw changed()
    this.db.prepare('DELETE FROM hq_note_versions WHERE bot=? AND body IS NOT NULL').run(bot.order)
  }

  remove(id: string) {
    this.db.prepare('DELETE FROM hq_note_versions WHERE bot=(SELECT ord FROM bots WHERE id=?)').run(id)
  }
}
