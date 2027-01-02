import { keyFor } from './identity'
import type { TabOrder } from './chatTabs'

// An earlier build saved a compacted chat under its newest segment. Lists now
// name the chat by its local root and carry that segment as `lineage_tip`.
// These moves bring the saved state along. Each one is safe to repeat, and a
// segment that no list reports is never touched.
export type LineageRow = {
  id?: string | null
  session_id?: string | null
  resolved_id?: string | null
  lineage_tip?: unknown
  pinned?: boolean | null
  unread?: boolean | null
}
export type LineageAlias = { tip: string; root: string; pinned?: boolean; unread?: boolean }

const valid = (id: unknown): id is string => typeof id === 'string' && !!id && id.length <= 200

// Only the gateway's own lineage joins two ids. A segment that the same list
// also shows as a chat, or that two roots claim, stays as it is.
export function listedAliases(rows: LineageRow[]): LineageAlias[] {
  const shown = new Set<string>()
  const claims = new Map<string, LineageAlias[]>()
  for (const row of rows) {
    if (!row || typeof row !== 'object') continue
    for (const id of [row.id, row.session_id, row.resolved_id]) if (typeof id === 'string') shown.add(id)
    const root = row.resolved_id || row.session_id || row.id
    const tip = row.lineage_tip
    if (!valid(root) || !valid(tip) || tip === root || !root.startsWith('local-')) continue
    const alias: LineageAlias = {
      tip,
      root,
      ...(typeof row.pinned === 'boolean' ? { pinned: row.pinned } : {}),
      ...(typeof row.unread === 'boolean' ? { unread: row.unread } : {}),
    }
    claims.set(tip, [...(claims.get(tip) ?? []).filter((old) => old.root !== root), alias])
  }
  return [...claims.values()].flatMap((found) => (found.length === 1 && !shown.has(found[0].tip) ? found : [])).slice(0, 200)
}

// The Bot's chat strip. The tab keeps the old tab's place. An open tab wins
// over a closed copy of the same chat.
export function moveTabOrder(state: TabOrder, tip: string, root: string) {
  const held = state.order.includes(tip) || state.kept.has(tip) || state.closed.has(tip) ||
    state.removed.has(tip) || state.used.has(tip) || state.selected === tip
  if (!held || tip === root) return false
  const at = state.order.indexOf(tip)
  if (at >= 0) state.order = state.order.flatMap((id, i) => (i === at ? [root] : id === root || id === tip ? [] : [id]))
  const closed = state.closed.get(tip)
  const used = Math.max(state.used.get(tip) ?? 0, state.used.get(root) ?? 0)
  if (state.kept.has(tip)) {
    state.kept.add(root)
    state.closed.delete(root)
    state.removed.delete(root)
  } else if (closed && !state.kept.has(root) && !state.closed.has(root)) {
    state.closed.set(root, closed)
    state.removed.add(root)
  }
  state.kept.delete(tip)
  state.closed.delete(tip)
  state.removed.delete(tip)
  state.used.delete(tip)
  if (state.kept.has(root) || state.closed.has(root)) state.used.set(root, used)
  if (state.selected === tip) state.selected = root
  return true
}

type Flags = { pinned?: boolean; unread?: boolean; archived?: boolean }
// The local session index. What the list says about the chat now wins over a
// mark saved under the old id. An archive mark is not carried: the chat is in
// a list of chats that are not archived.
export function moveMark<T extends Flags>(map: Record<string, T>, alias: LineageAlias) {
  const { tip, root } = alias
  if (tip === root || !Object.hasOwn(map, tip)) return false
  const old = map[tip]
  const now = Object.hasOwn(map, root) ? map[root] : undefined
  delete map[tip]
  if (!old || typeof old !== 'object') return true
  const next = {
    ...old,
    ...now,
    archived: now?.archived,
    pinned: alias.pinned ?? now?.pinned ?? old.pinned,
    unread: alias.unread ?? now?.unread ?? old.unread,
  }
  if (next.archived || next.pinned || next.unread) map[root] = next
  else delete map[root]
  return true
}

// Both texts stay in the one draft, the chat's own first and the older one
// after a blank line. Joining twice changes nothing.
export function joinDrafts(root: string, tip: string) {
  if (!tip.trim()) return root
  if (!root.trim()) return tip
  return root === tip || root.endsWith('\n\n' + tip) ? root : root + '\n\n' + tip
}

type DraftStorage = Pick<Storage, 'getItem' | 'setItem' | 'removeItem'>
const draftKey = (profile: string, sid: string) => 'hq.draft:' + keyFor(profile, sid)
function draftText(storage: DraftStorage, key: string) {
  try {
    const value = JSON.parse(storage.getItem(key) ?? '""')
    return typeof value === 'string' ? value : undefined
  } catch {
    return undefined
  }
}
export function draftHeld(storage: DraftStorage, profile: string, sid: string) {
  try {
    return storage.getItem(draftKey(profile, sid)) !== null
  } catch {
    return true
  }
}
// The text is saved under the root before the old entry is removed. Returns
// the root's draft, or nothing when storage could not confirm it: then both
// entries are as they were and the move can be tried again.
export function moveDraft(storage: DraftStorage, profile: string, tip: string, root: string) {
  const from = draftKey(profile, tip)
  const to = draftKey(profile, root)
  try {
    const raw = storage.getItem(from)
    const now = draftText(storage, to)
    if (raw === null) return now === undefined ? undefined : { draft: now, moved: false }
    const old = draftText(storage, from)
    if (old === undefined || now === undefined) return
    const draft = joinDrafts(now, old)
    if (draft !== now) {
      storage.setItem(to, JSON.stringify(draft))
      if (storage.getItem(to) !== JSON.stringify(draft)) return
    }
    if (storage.getItem(from) === raw) storage.removeItem(from)
    return { draft, moved: true }
  } catch {
    return
  }
}

// Session lists are read in several places. Each tells the one owner of the
// saved state, which checks that the account did not change during the read.
type Reader = (profile: string) => ((rows: LineageRow[]) => void) | undefined
let reader: Reader | undefined
export function watchLineage(next?: Reader) {
  reader = next
}
export function readingLineage(profile: string) {
  let done: ReturnType<Reader>
  try {
    done = reader?.(profile)
  } catch {
    /* A list must still load. */
  }
  return <T extends { sessions: LineageRow[] }>(page: T) => {
    try {
      if (Array.isArray(page?.sessions)) done?.(page.sessions)
    } catch {
      /* A list must still show. The next read tries again. */
    }
    return page
  }
}
