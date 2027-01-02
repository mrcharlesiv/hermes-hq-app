import type { Message } from '../src/shared/types'
import { lastShownMessage } from '../src/shared/chatPreview'
import { toMessages } from '../src/shared/messages'
import type { StoredTranscriptResult, StoredTranscriptRow } from '../vendor/hermes/gateway-contract.generated'

// A tail that begins with tools or an answer does not identify its audience.
// Walk only to the first known turn boundary (or beginning of history). A
// normal change costs 48 rows; cap the two continuations at 158 rows total.
// Keep the legacy first fill small and the existing muted budget unchanged.
export async function openingTurn(
  sid: string, read: (limit: number, cursor?: string) => Promise<StoredTranscriptResult>,
  project: (input: StoredTranscriptRow[]) => Message[] = toMessages,
  mode: 'change' | 'initial' | 'muted' = 'change',
) {
  const history: StoredTranscriptRow[] = []
  const cursors = new Set<string>()
  let cursor: string | undefined, identified = true
  for (const limit of [mode === 'change' ? 48 : 18, 55, mode === 'initial' ? 85 : 55]) {
    const source = await read(limit, cursor)
    if (source.reset || source.available === false || (source.session_id && source.session_id !== sid))
      throw Error('The conversation changed. Refresh the Bot list.')
    if (source.session_id !== sid) identified = false
    if (!identified && mode === 'change') throw Error('The conversation changed.')
    history.unshift(...source.rows)
    const rows = project(history)
    cursor = source.next_cursor || undefined
    if (!cursor) return { rows, more: false, identified }
    if (cursors.has(cursor)) return
    cursors.add(cursor)
    const start = rows.findIndex(m => m.role === 'user' || m.author || m.update)
    if (start >= 0) {
      const safe = rows.slice(start)
      // On an ordinary sidebar fill the line is an assistant reply. Keep
      // the old lookback when the only known turn is still a user request.
      if (mode === 'change' || cursors.size === 3 || lastShownMessage(safe))
        return { rows: safe, more: true, identified }
    }
  }
  // Unknown is not a verified empty projection. Preserve the last good text.
}

// Isolate each gateway. Only the ordinary first fill gets its historical
// three workers. Changed previews and directory reads share a two-read lane.
// A timeout/overflow is a missed enhancement, not an empty or failed preview.
type Pool = { active: number; waiting: (() => void)[] }
const changes = new Map<string | object, Pool>(), fills = new Map<string | object, Pool>()
export async function previewSlot<T>(read: (signal: AbortSignal) => Promise<T>, source: string | object = '', initial = false) {
  const pools = initial ? fills : changes
  let pool = pools.get(source)
  if (!pool) pools.set(source, pool = { active: 0, waiting: [] })
  if (pool.active < (initial ? 3 : 2)) pool.active++
  else {
    if (pool.waiting.length >= 128) return
    await new Promise<void>(resolve => pool.waiting.push(resolve))
  }
  const controller = new AbortController()
  let timer: ReturnType<typeof setTimeout> | undefined
  try {
    const expired = new Promise<undefined>(resolve => {
      timer = setTimeout(() => { controller.abort(); resolve(undefined) }, 10000)
    })
    return await Promise.race([read(controller.signal), expired])
  } finally {
    clearTimeout(timer)
    const next = pool.waiting.shift()
    if (next) next()
    else if (!--pool.active) pools.delete(source)
  }
}

// Only call on a publicRows projection. No file handles, pending sends, links,
// run operations or delivery receipts cross into the display-only copy.
export function displayRows(rows: Message[]): Message[] {
  return rows.filter(r => r.text).slice(-8).map(({ id, role, time, text }) => ({ id, role, time, text }))
}
export type OpeningPage = { at: number; rows: Message[] }
