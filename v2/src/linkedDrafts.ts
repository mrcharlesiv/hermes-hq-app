import { uniqueLinks } from './shared/draftLinks'
import type { LinkedPlace } from './shared/linkedBots'

// Words typed to a linked Bot. They stay on this computer, apart from both gateways' own chats and sync queues, until
// they are sent, cleared, or their gateway is removed. A draft whose delivery nobody confirmed keeps that mark.
export type LinkedDraft = { text: string; unconfirmed?: boolean; links?: string[]; unsent?: LinkedUnsent[] }
/** A message that did not go out, or that nobody confirmed yet. Files are kept by name only. Another gateway may already
 * have one with a place in `to`, so it keeps its id and can only go there again. */
export type LinkedUnsent = { id: string; text: string; time: number; files?: string[]; memo?: boolean; to?: LinkedPlace; command?: boolean }
type Saved = LinkedDraft & { source: string }
const store = 'hq.linkedDrafts.v1'
const maxDrafts = 100

// Changes that are not on disk yet, so typing never stops working. Without an `entry` the draft was cleared. `was` is
// the row they replace: undefined when there was none, null when storage could not be read. Another row in its place
// is another window's newer draft, and is never overwritten from here.
const unsaved = new Map<string, { entry?: Saved; was: string | undefined | null }>()
/** Each row as this window last saw it on disk, for when storage cannot be read. */
const seen = new Map<string, string | undefined>()
const watchers = new Set<() => void>()

/** Undefined when storage cannot be read or holds something else. That is never taken for an empty list. */
function all(): [string, Saved][] | undefined {
  try {
    const rows: unknown = JSON.parse(localStorage.getItem(store) ?? '[]')
    if (!Array.isArray(rows)) return
    return rows.filter(
      (row): row is [string, Saved] =>
        Array.isArray(row) && typeof row[0] === 'string' && typeof row[1]?.text === 'string',
    )
  } catch {
    return
  }
}
/** One row as it is on disk. */
function onDisk(rows: [string, Saved][], key: string) {
  const row = rows.find(([saved]) => saved === key)
  return row && JSON.stringify(row[1])
}
const undelivered = (draft: Saved) => !!draft.unconfirmed || !!draft.unsent?.length
function write(rows: [string, Saved][]) {
  // Only plain drafts make room for newer ones. A message that did not arrive stays until someone resolves it.
  let extra = rows.filter(([, draft]) => !undelivered(draft)).length - maxDrafts
  const kept = rows.filter(([, draft]) => undelivered(draft) || extra-- <= 0)
  if (kept.length) localStorage.setItem(store, JSON.stringify(kept))
  else localStorage.removeItem(store)
}
/** Try again to save what is not on disk. Cleared drafts go first, because they make room. */
function flush() {
  const waiting = [...unsaved].sort(([, a], [, b]) => Number(!!a.entry) - Number(!!b.entry))
  for (const [key, { entry, was }] of waiting) {
    const rows = all()
    if (!rows) return
    const now = onDisk(rows, key)
    const next = entry && JSON.stringify(entry)
    if (now !== next) {
      if (now !== undefined && now !== was) {
        // Another window wrote here since. Its words stay, and these stay in this window until they are sent or cleared.
        if (entry) continue
      } else {
        const rest = rows.filter(([saved]) => saved !== key)
        try {
          write(entry ? [...rest, [key, entry]] : rest)
        } catch {
          continue
        }
        seen.set(key, next)
      }
    }
    unsaved.delete(key)
  }
}
/** True while some change to a linked draft is only in this window. */
export const linkedDraftsUnsaved = () => unsaved.size > 0
export function watchLinkedDrafts(changed: () => void) {
  watchers.add(changed)
  return () => void watchers.delete(changed)
}
/** The links of two drafts, each once. Throws when together they are more than one message can carry. */
export function mergeLinks(first: string[] = [], second: string[] = []) {
  const links = uniqueLinks(first)
  const seen = new Set(links.map((url) => new URL(url).href))
  return uniqueLinks([...links, ...uniqueLinks(second).filter((url) => !seen.has(new URL(url).href))])
}
export function readLinkedDraft(key: string): LinkedDraft {
  const rows = all()
  if (rows) seen.set(key, onDisk(rows, key))
  const saved = seen.get(key)
  const waiting = unsaved.get(key)
  const cleared = waiting && !waiting.entry && (!rows || saved === waiting.was)
  const found: Saved | undefined = waiting?.entry ?? (saved && !cleared ? JSON.parse(saved) : undefined)
  const links = Array.isArray(found?.links)
    ? found.links.filter((url) => typeof url === 'string').slice(0, 50)
    : []
  const unsent = Array.isArray(found?.unsent)
    ? found.unsent.filter((row) => typeof row?.id === 'string' && typeof row.text === 'string')
    : []
  return found
    ? {
        text: found.text,
        ...(found.unconfirmed ? { unconfirmed: true } : {}),
        ...(links.length ? { links } : {}),
        ...(unsent.length ? { unsent } : {}),
      }
    : { text: '' }
}
/** `source` is the gateway the Bot lives on, so removing that gateway takes its drafts along. */
export function saveLinkedDraft(key: string, draft: LinkedDraft, source: string) {
  const entry: Saved | undefined =
    draft.text || draft.unconfirmed || draft.links?.length || draft.unsent?.length
      ? {
          text: draft.text,
          ...(draft.unconfirmed ? { unconfirmed: true } : {}),
          ...(draft.links?.length ? { links: draft.links } : {}),
          ...(draft.unsent?.length ? { unsent: draft.unsent } : {}),
          source,
        }
      : undefined
  const rows = all()
  const waiting = unsaved.get(key)
  // While a change waits, later ones still replace the same row.
  const was = waiting ? waiting.was : rows ? onDisk(rows, key) : seen.has(key) ? seen.get(key) : null
  unsaved.delete(key)
  unsaved.set(key, { entry, was })
  flush()
  for (const changed of watchers) changed()
}
export const hasLinkedDrafts = () => unsaved.size > 0 || localStorage.getItem(store) !== null
/** Keep only drafts for gateways that are still saved. This computer's own gateway has the empty ID. The window asks for
 * this every few seconds, so it also tries again to save what storage refused. */
export function keepLinkedDrafts(gateways: readonly string[]) {
  const known = new Set(['', ...gateways])
  for (const [key, { entry }] of unsaved) if (entry && !known.has(entry.source)) unsaved.delete(key)
  const rows = all()
  const kept = rows?.filter(([, draft]) => known.has(draft.source))
  try {
    if (kept && kept.length !== rows?.length) write(kept)
  } finally {
    flush()
    for (const changed of watchers) changed()
  }
}
