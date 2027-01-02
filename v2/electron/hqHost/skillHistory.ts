import { createHash, randomBytes } from 'node:crypto'
import type { DatabaseSync } from 'node:sqlite'
import type { HQSkillHistory, HQSkillPreview, HQSkillText, HQSkillVersion } from '../../src/shared/hqHost'
import { HostError } from './types'

export const previousSkills = 12
export const changedSkill = () => new HostError('CONFLICT', 'This skill or its history changed. Refresh and try again.')
export const fingerprint = (...parts: unknown[]) => createHash('sha256').update(JSON.stringify(parts)).digest('hex')
type Subject = { name: string; directory: string; content: { revision: string; instructions: string }; description: string }
type Actor = HQSkillVersion['actor']
type Audience = 'all' | string[]
const words = ({ description, content }: Subject) => ({ description, instructions: content.instructions })
const includes = (audience: Audience, key: string) => audience === 'all' || audience.includes(key)

// Show the first change even when it is hundreds of lines into the skill. Bound the extra wire copy.
function difference(now: string, earlier: string): HQSkillPreview['change'] {
  if (now === earlier) return
  const a = now.split('\n'), b = earlier.split('\n')
  let start = 0, end = 0
  while (start < a.length && a[start] === b[start]) start++
  while (end < Math.min(a.length, b.length) - start && a[a.length - 1 - end] === b[b.length - 1 - end]) end++
  const snippet = (lines: string[]) => {
    const text = lines.slice(start, lines.length - end).join('\n')
    return text.length <= 1200 ? text : text.slice(0, 1200).replace(/[\ud800-\udbff]$/, '') + '…'
  }
  return { line: start + 1, add: snippet(b), remove: snippet(a) }
}

/** Local only. The head has no body. Earlier bodies contain just the two editable fields.
 * An audience is a set of opaque Bot identities for checking a restore, never a source of grants. */
export class SkillHistory {
  constructor(private db: DatabaseSync) {
    db.exec(`CREATE TABLE IF NOT EXISTS hq_skill_versions (
      seq INTEGER PRIMARY KEY, skill TEXT NOT NULL, directory TEXT NOT NULL, id TEXT UNIQUE NOT NULL,
      at INTEGER NOT NULL, actor TEXT NOT NULL, restored INTEGER NOT NULL, size INTEGER NOT NULL,
      stamp TEXT NOT NULL, audience TEXT, body TEXT
    );
    CREATE INDEX IF NOT EXISTS hq_skill_order ON hq_skill_versions(skill, seq);
    CREATE UNIQUE INDEX IF NOT EXISTS hq_skill_head ON hq_skill_versions(skill) WHERE body IS NULL;`)
  }

  head(skill: Subject): HQSkillVersion {
    const { name, directory, content, description } = skill
    const row = this.db.prepare('SELECT id, stamp, at, actor, restored FROM hq_skill_versions WHERE skill=? AND directory=? AND body IS NULL').get(name, directory)
    const size = description.length + content.instructions.length
    if (row && row.stamp === content.revision)
      return { id: String(row.id), at: Number(row.at), actor: row.actor as Actor, restored: !!row.restored, size }
    // An external edit has no trusted attribution. Include the last managed id to distinguish repeated edits.
    const id = content.revision && fingerprint(name, directory, row?.id, content.revision)
    return { id, at: 0, actor: 'unknown', restored: false, size }
  }

  list(skill: Subject, audience: Audience, phoneKey?: string): HQSkillHistory {
    const current = this.head(skill)
    const rows = this.db.prepare(`SELECT id, at, actor, restored, size, audience FROM hq_skill_versions
      WHERE skill=? AND directory=? AND body IS NOT NULL ORDER BY seq DESC LIMIT ?`).all(skill.name, skill.directory, previousSkills)
    const versions = rows.flatMap(row => {
      const before: Audience = JSON.parse(String(row.audience))
      if (phoneKey && !includes(before, phoneKey)) return []
      const canRestore = before === 'all' || (audience !== 'all' && audience.every(key => includes(before, key)))
      return [{ id: String(row.id), at: Number(row.at), actor: row.actor as Actor, restored: !!row.restored, size: Number(row.size), canRestore }]
    })
    const revision = fingerprint(skill.name, current.id, audience, phoneKey, rows[0]?.id)
    return { name: skill.name, revision, current, versions, keep: previousSkills, canChange: true, canClear: versions.length === rows.length }
  }

  preview(skill: Subject, history: HQSkillHistory, revision: unknown, id: unknown): HQSkillPreview {
    if (history.revision !== revision || typeof id !== 'string' || !history.versions.some(v => v.id === id)) throw changedSkill()
    const row = this.db.prepare('SELECT body FROM hq_skill_versions WHERE skill=? AND directory=? AND id=? AND body IS NOT NULL')
      .get(skill.name, skill.directory, id)
    if (typeof row?.body !== 'string') throw changedSkill()
    const { description, instructions } = JSON.parse(row.body) as HQSkillText
    const current = words(skill)
    return { name: skill.name, revision, id, current, earlier: { description, instructions }, change: difference(current.instructions, instructions) }
  }

  /** Stage the history and the new head before publishing the file. No await while the savepoint is open. */
  publish(name: string, directory: string, stamp: string, actor: Actor, restored: boolean, publish: () => void,
    prior?: { skill: Subject; audience: Audience }) {
    const db = this.db
    db.exec('SAVEPOINT skill_text')
    try {
      const insert = db.prepare(`INSERT INTO hq_skill_versions(skill, directory, id, at, actor, restored, size, stamp, audience, body)
        VALUES(?,?,?,?,?,?,?,?,?,?)`)
      const old = prior && this.head(prior.skill)
      if (prior && old) {
        db.prepare('DELETE FROM hq_skill_versions WHERE skill=? AND (directory<>? OR body IS NULL)').run(name, directory)
        insert.run(name, directory, old.id, old.at, old.actor, +old.restored, old.size, '', JSON.stringify(prior.audience), JSON.stringify(words(prior.skill)))
      } else this.remove(name)
      insert.run(name, directory, randomBytes(32).toString('hex'), Date.now(), actor, +restored, 0, stamp, null, null)
      db.prepare(`DELETE FROM hq_skill_versions WHERE skill=? AND seq IN
        (SELECT seq FROM hq_skill_versions WHERE skill=? AND body IS NOT NULL ORDER BY seq DESC LIMIT -1 OFFSET ?)`)
        .run(name, name, previousSkills)
      publish()
      db.exec('RELEASE skill_text')
    } catch (error) {
      db.exec('ROLLBACK TO skill_text; RELEASE skill_text')
      throw error
    }
  }

  clear(name: string) {
    this.db.prepare('DELETE FROM hq_skill_versions WHERE skill=? AND body IS NOT NULL').run(name)
  }
  remove(name: string) {
    this.db.prepare('DELETE FROM hq_skill_versions WHERE skill=?').run(name)
  }
}
