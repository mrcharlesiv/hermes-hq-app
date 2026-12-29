import { storedId } from './identity'
import { carryRows } from './chatTabs'
import { snoozedUntil } from './clawSessionList'
import type { SessionRow } from '../sessionActions'

const FRESH_MS = 15_000
const RETRY_MS = 4_000
const MAX_RETRIES = 2

// `began` is when the rows were requested; anything newer is not in them.
export type Listed = { rows: SessionRow[]; more: boolean; cursor?: string | null; began?: number }
type Read = {
  value?: Listed
  stamp?: string
  at: number
  reading?: string
  again?: boolean
  failures: number
  retry?: ReturnType<typeof setTimeout>
}
type Entry = { scope: string; stored: Read; live: Read }
type Kind = 'stored' | 'live'
type Fetch = (gateway: string, profile: string, kind: Kind, options: { force: boolean }) =>
  Promise<{ sessions: SessionRow[]; next_cursor?: string | null }>

// Both the sidebar and the strip use this directory. Keep saved and live reads
// independent, including when a change arrives while one list is pending.
export function botDirectory(fetchPage: Fetch, publish: (profile: string) => void,
  marksFor: (profile: string) => Record<string, { archived?: boolean }>) {
  const entries = new Map<string, Entry>()
  function value(profile: string, scope: string) {
    const held = entries.get(profile)
    return held?.scope === scope ? held : undefined
  }
  function entryFor(profile: string, scope: string) {
    const held = entries.get(profile)
    if (held?.scope === scope) return held
    clearTimeout(held?.stored.retry)
    clearTimeout(held?.live.retry)
    const entry: Entry = { scope, stored: { at: 0, failures: 0 }, live: { at: 0, failures: 0 } }
    entries.set(profile, entry)
    return entry
  }
  async function read(profile: string, gateway: string, entry: Entry, kind: Kind, stamp: string) {
    const list = entry[kind]
    if (list.reading !== undefined) {
      if (list.reading !== stamp) list.again = true
      return
    }
    if (list.stamp === stamp && (list.failures || Date.now() - list.at < FRESH_MS)) return
    if (list.stamp !== undefined && list.stamp !== stamp) list.failures = 0
    clearTimeout(list.retry)
    list.reading = stamp
    list.again = false
    list.stamp = stamp
    const began = Date.now()
    try {
      const page = await fetchPage(gateway, profile, kind, { force: !!list.value })
      if (entries.get(profile) !== entry) return
      // Snoozed OpenClaw chats wait in Sessions.
      const asleep = new Set(page.sessions.filter(row => snoozedUntil(row)).map(storedId))
      const next = { rows: page.sessions.filter(row => !snoozedUntil(row)), more: !!page.next_cursor, cursor: page.next_cursor, began }
      if (kind === 'stored' && list.value && next.more) {
        const marks = marksFor(profile)
        const before = list.value.rows.filter(row => !marks[storedId(row)!]?.archived && !asleep.has(storedId(row)))
        next.rows = carryRows(before, next)
      }
      list.value = next
      list.at = Date.now()
      list.failures = 0
      publish(profile)
    } catch {
      // A failed read is not an empty page. Keep the last successful result.
      if (entries.get(profile) !== entry) return
      if (++list.failures <= MAX_RETRIES) {
        list.retry = setTimeout(() => {
          list.stamp = undefined
          publish(profile)
        }, RETRY_MS)
      }
    } finally {
      list.reading = undefined
      if (list.again && entries.get(profile) === entry) publish(profile)
    }
  }
  return { entryFor, value, read }
}
