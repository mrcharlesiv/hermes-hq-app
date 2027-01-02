import type { Message, Thread } from './types'

/** A newer sidebar page never becomes part of an attached transcript. Match
 * the last visible row first: old pages can have the same timestamp and words.
 * Without overlap, only strictly newer stored rows are safe to append. */
export function missingText(thread: Thread, sid: string, page: Message[]) {
  if (!sid || thread.requested || thread.branch || thread.running || thread.submitting ||
      (thread.sid && (thread.storedId || thread.sid) !== sid) || !page.length) return
  const end = thread.rows.findLast(r => (r.role === 'assistant' || r.role === 'user') && !r.commentary && r.text)
  if (!end) return page
  if (end.pending || end.delivery) return
  const i = page.findLastIndex(r => r.id === end.id && r.role === end.role && r.text === end.text)
  const extra = i >= 0 ? page.slice(i + 1) : page.filter(r => end.time && r.time > end.time)
  return extra.length ? extra : undefined
}
