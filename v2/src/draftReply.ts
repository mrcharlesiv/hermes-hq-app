import { sha256 } from '@noble/hashes/sha2.js'
import { bytesToHex, utf8ToBytes } from '@noble/hashes/utils.js'
import { draftWrites } from './draftFlush'
import { draftPrefix } from './draftTitle'
import type { Chat, Message, Thread } from './shared/types'

// Beside the draft text, so each Hermes folder keeps its own.
export const replyKey = (key: string) => draftPrefix().replace('hq.draft', 'hq.draft-reply') + key
export const missingReplyText = 'The original message isn’t available. Load it or cancel the reply.'
const missing = { id: '', role: 'assistant', time: 0, text: '', missingReply: true } as const

function signature(owner: string, chat: Pick<Chat, 'sid' | 'storedId'>, row: Message, text: string) {
  const data = [owner, chat.sid, chat.storedId ?? chat.sid, row.id, row.role, row.roomThread, text]
  return bytesToHex(sha256(utf8ToBytes(JSON.stringify(data))))
}

// Only retire the local copy that belonged to this send. Another window
// can choose a different reply (or the very same row) while a receipt waits.
export function outgoingReply(key: string, owner: string, thread: Thread) {
  const quote = thread.quoted
  if (!quote || !thread.sid) return
  const value = localStorage.getItem(replyKey(key))
  if (value && JSON.parse(value)?.signature === signature(owner, thread, quote, quote.text)) return value
}

// Keep the reference, not another copy of the conversation. A selection can
// only be restored from its original message. Never substitute the whole row.
export function saveDraftReply(key: string, owner: string, thread: Thread) {
  const quote = thread.quoted
  if (quote?.missingReply) return
  if (quote && thread.sid) {
    const start = quote.excerpt ? thread.rows.find((m) => m.id === quote.id)?.text.indexOf(quote.text) ?? -1 : 0
    localStorage.setItem(
      replyKey(key),
      JSON.stringify({
        revision: crypto.randomUUID(),
        id: quote.id,
        start,
        length: quote.text.length,
        excerpt: !!quote.excerpt,
        signature: signature(owner, thread, quote, quote.text),
      }),
    )
  } else {
    localStorage.removeItem(replyKey(key))
  }
  draftWrites.changed()
}

// A cached page may be truncated or belong to a previous account. Keep Send
// unavailable until the current history has verified this draft's target.
export function pendingReply(key: string) {
  try {
    return localStorage.getItem(replyKey(key)) ? missing : undefined
  } catch {
    return undefined
  }
}

export function resolveDraftReply(
  key: string,
  owner: string,
  chat: Pick<Chat, 'sid' | 'storedId' | 'rows'>,
): Thread['quoted'] {
  try {
    const saved = JSON.parse(localStorage.getItem(replyKey(key)) ?? 'null')
    if (!saved || !chat.sid) return missing
    const matches = chat.rows.filter((row) => row.id === saved.id)
    const row = matches[0]
    if (
      matches.length !== 1 || row.pending || row.delivery ||
      !Number.isSafeInteger(saved.start) || saved.start < 0 ||
      !Number.isSafeInteger(saved.length) || saved.length < 0
    ) return missing
    const text = saved.excerpt ? row.text.slice(saved.start, saved.start + saved.length) : row.text
    if (text.length !== saved.length || signature(owner, chat, row, text) !== saved.signature) return missing
    return saved.excerpt ? { ...row, text, excerpt: true, files: undefined } : row
  } catch {
    return missing
  }
}
