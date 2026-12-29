import type { CanonicalListResult, StoredTranscriptRow } from '../vendor/hermes/gateway-contract.generated'
import { displayText, contentText } from '../src/shared/displayContent'
import { toMessages } from '../src/shared/messages'
import { mixedQueue } from '../src/shared/mixedQueue'
import { storedId } from '../src/shared/identity'
import type { UserContext } from '../src/shared/userText'

const flat = (text:string) => text.replace(/\s+/g,' ').trim()

// List snippets have no input provenance and may end inside the envelope. Read
// only candidate frames, and require the exact snippet in the authoritative row
// before replacing it. Ordinary lists do not gain any transcript reads.
export async function mixedQueuePreviews(list: CanonicalListResult,
  read: (sid:string) => Promise<StoredTranscriptRow[]>, context?: (sid:string) => UserContext,
): Promise<CanonicalListResult> {
  const sessions = list.sessions.slice()
  const candidates = sessions.map((row,index) => ({row,index}))
    .filter(({row}) => (/^\[(?:User message|Internal notification, not user input)\](?:\s|$)/.test(row.preview ?? '') ||
      (row.preview ?? '').includes('[Attached')) && !!storedId(row))
  await Promise.all(Array.from({length:Math.min(3,candidates.length)}, async () => {
    while (candidates.length) {
      const {row,index} = candidates.shift()!
      const sid = storedId(row)!
      try {
        const history = await read(sid)
        const prefix = flat(row.preview!)
        const original = (entry: StoredTranscriptRow) => Object.hasOwn(entry,'display_content')
          ? contentText(entry.display_content) : contentText(entry.text) || contentText(entry.content)
        const match = history.findLast(entry => entry.role === 'user' && flat(original(entry)).startsWith(prefix))
        if (!match) continue
        const shown = displayText(match)
        const mixed = mixedQueue(match, shown, context?.(sid))
        if (mixed || shown !== original(match)) {
          const person = toMessages([match],undefined,undefined,context?.(sid)).find(message => message.role === 'user')
          if (person) sessions[index] = {...row,preview:person.text}
        }
      } catch { /* An unverified snippet stays literal, never a partial cut. */ }
    }
  }))
  return {...list,sessions}
}
