import type { ChatOwner } from './chatOwner'
import type { ChatRef, Message, Outgoing, Thread } from './shared/types'

// Use the admitted owner handle. Keep the public iterator in route-key order so
// resume and eviction never try to navigate to a serialized cache key.
export function partition<V>(owner: () => ChatOwner | undefined, make: () => V) {
  const books = new Map<ChatOwner | undefined, V>()
  return (scope = owner()) => {
    if (!books.has(scope)) books.set(scope, make())
    return books.get(scope)!
  }
}

// Receipts name an admission, not a globally unique submission. Replacement
// changes the admission/input pair, not the identity of the attached payload.
export class Admissions {
  private entries = new Map<string, { payload: Outgoing; input: string }>()
  constructor(private owner: () => ChatOwner | undefined) {}
  private index(t: ChatRef, run: string, owner = this.owner()) {
    return JSON.stringify([owner, t.profile, t.sid, run])
  }
  set(run: string, payload: Outgoing, input = payload.id, owner = this.owner()) {
    if (!payload.sid || !run || !owner) return
    this.entries.set(this.index(payload, run, owner), { payload, input })
    if (this.entries.size > 100) this.entries.delete(this.entries.keys().next().value!)
  }
  get(t: ChatRef, run: string, input?: string | null) {
    const found = this.entries.get(this.index(t, run))
    if (found && (!input || input === found.input)) return found.payload
  }
  delete(t: ChatRef, run: string) { this.entries.delete(this.index(t, run)) }
}

export const settlementKey = (owner: ChatOwner | undefined, key: string, t: Thread, m: Message) =>
  JSON.stringify([owner, t.profile, key, t.sid, t.epoch, t.generation, m.run, m.id])

// A source is an in-memory capability issued by the receiving transport.
// A new socket or account revokes it even when the next Bot, session,
// generation, admission and input strings all repeat. Never serialize it.
export type ChatOrigin = Readonly<{ owner: ChatOwner; profile: string; account: string; serial: number }>
export class ChatOrigins {
  private books = new WeakMap<ChatOwner,Map<string,ChatOrigin>>()
  private serial = 0
  capture(owner: ChatOwner, profile: string, account: string): ChatOrigin {
    let book = this.books.get(owner)
    if (!book) this.books.set(owner, book = new Map())
    const prior = book.get(profile)
    if (prior?.account === account) return prior
    const origin = Object.freeze({ owner, profile, account, serial: ++this.serial })
    book.set(profile, origin)
    return origin
  }
  retire(owner: ChatOwner) { this.books.delete(owner) }
  revoke(owner: ChatOwner, profile: string) { this.books.get(owner)?.delete(profile) }
  accepts(source: ChatOrigin | undefined, owner: ChatOwner | undefined, profile: string, account: string) {
    return !!source && !!owner && source.owner === owner && source.account === account &&
      this.books.get(owner)?.get(profile) === source
  }
}
export function matchesThread(before: Thread, after?: Thread) {
  return !!after && before.profile === after.profile && before.sid === after.sid &&
    before.epoch === after.epoch && before.generation === after.generation
}
// An ID alone never authorizes removing a retry. A fresh chat can acquire
// its first session, but cannot take a payload from another saved session.
export function retryMatches(payload: Outgoing | undefined, thread: ChatRef) {
  return !payload || (payload.profile === thread.profile && (!payload.sid || payload.sid === thread.sid))
}
