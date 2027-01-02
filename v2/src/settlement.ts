import { checkFailed, get, loadChat, projected, read, send, sendPayload, set, onSettlementChange, settlementBooks, submissionBook, useHQ } from './store'
import { settlementKey, type ChatOrigin } from './deliveryBook'
import { keyFor } from './shared/identity'
import { gatewayScope } from './sessionReads'
import { emptyThread } from './shared/messages'
import type { Message, RecoveryItem, Thread } from './shared/types'

import { settlingSend, receiptBackoff as checks } from './shared/settlingSend'

// The journal owns permission to send. This window owns only a timer, never
// a second copy of the message or its attachments. Switching views does not
// cancel work; editing/removal drops the row the timer must still find.
export function watchSettlement() {
  const attempts = new Map<string, { count: number; due: number; token?: string }>()
  const active = new Set<string>()
  let timer: ReturnType<typeof setTimeout> | undefined
  let queued = false, closed = false, connection = 0
  const wake = () => {
    if (closed || queued) return
    queued = true
    queueMicrotask(scan)
  }
  async function advance(key: string, t: Thread, m: Message, source: ChatOrigin) {
    const scope = projected(source) && gatewayScope(get().host, get().gatewayTabs?.id)
    const ticket = settlementKey(source.owner, key, t, m)
    const book = submissionBook(source,key)
    active.add(ticket)
    try {
      if (m.failure?.retry) {
        if (sendPayload(m.id)?.retryToken !== m.failure.token) return
        await send(undefined, false, m.id, key)
        return
      }
      const final = (attempts.get(ticket)?.count ?? 0) + 1 >= checks.length
      const started = connection
      const result = await checkFailed(m.id, key, true, final, source)
      if (result === true || closed || (scope !== false && started !== connection)) return
      const current = book.current()
      if ((scope !== false && scope !== gatewayScope(get().host, get().gatewayTabs?.id)) ||
          current?.profile !== t.profile || current.sid !== t.sid ||
          !current.rows.some(r => settlingSend(r) && settlementKey(source.owner, key, current, r) === ticket)) return
      const count = (attempts.get(ticket)?.count ?? 0) + 1
      if (projected(source) && get().status !== 'online') {
        attempts.set(ticket,{count:count-1,due:Date.now()})
        return
      }
      if (result === 'offline' && final) {
        attempts.set(ticket,{count:count-1,due:Date.now()+checks[0]})
        return
      }
      if (count < checks.length && result !== 'exhausted') attempts.set(ticket, { count, due: Date.now() + checks[count] })
      else book.change(old => ({ ...old, rows: old.rows.map(r =>
        r.id === m.id ? { ...r, failure: { stage: 'unanswered', retry: false, ...(!r.failure && { readOnly: true as const }), ...r.failure, exhausted: true } } : r) }))
    } finally {
      active.delete(ticket)
      wake()
    }
  }
  function scan() {
    queued = false
    clearTimeout(timer)
    if (closed) return
    let next = Infinity
    const live = new Set<string>()
    for (const {owner,threads,origin} of settlementBooks()) for (const [key, t] of Object.entries(threads)) {
      const m = t.rows.find(settlingSend)
      // Only the owning journal can replay a frozen submission. Do not send
      // or prepare a new payload from the projected window on another's behalf.
      if (!m || (owner !== get().chatOwner && m.delivery !== 'unknown')) continue
      const ticket = settlementKey(owner, key, t, m)
      live.add(ticket)
      if (active.has(ticket) || t.submitting || t.loading || t.error || t.readonly || t.cachedAt || t.branch || !t.sid) continue
      const source = origin(t.profile)
      if (!source || source.owner !== owner || (!projected(source) && m.failure?.retry)) continue
      if (!attempts.has(ticket) || m.failure?.token !== attempts.get(ticket)?.token)
        attempts.set(ticket, { count: 0, due: m.failure?.due ?? Date.now() + checks[0], token: m.failure?.token })
      const due = attempts.get(ticket)!.due
      if (due > Date.now()) next = Math.min(next, due)
      else {
        // If a concurrent guard declines the action, never spin the microtask queue.
        attempts.get(ticket)!.due = Date.now() + 10000
        void advance(key, t, m, source)
      }
    }
    for (const id of attempts.keys()) if (!live.has(id) && !active.has(id)) attempts.delete(id)
    if (Number.isFinite(next)) timer = setTimeout(wake, Math.max(0, next - Date.now()))
  }
  const off = useHQ.subscribe((state, old) => {
    if (state.status !== old.status && state.status === 'online') {
      connection++
      attempts.forEach(a => { a.due = Date.now() })
      wake()
    } else if (state.books !== old.books || state.threads !== old.threads) wake()
  })
  const unlisten = onSettlementChange(wake)
  wake()
  return () => { closed = true; unlisten(); off(); clearTimeout(timer) }
}

/** One read-only pass for older journal entries. No payload recovery or send path. */
export async function settleOlderJournal(items: RecoveryItem[], valid = () => true) {
  const scope = gatewayScope(get().host, get().gatewayTabs?.id)
  const current = () => valid() && scope === gatewayScope(get().host, get().gatewayTabs?.id)
  let changed = false
  for (const row of items) {
    if (!current()) break
    if (!row.sid || row.failure || row.cardSource) continue
    try {
      const result = await window.hq.call('recoveryCheck', { profile: row.profile, id: row.id })
      if (!current()) break
      changed ||= result === 'accepted'
    } catch { /* A failed read is unknown, never permission to send. */ }
  }
  return current() && changed
}

/** Reopen the original session, without selecting it or taking over a draft. */
export function restoreSettlement(items: RecoveryItem[]) {
  const keys = new Set<string>()
  for (const { profile, sid, failure } of items) {
    if (!sid || !(failure?.retry || failure?.stage === 'unanswered')) continue
    const bot = get().bots.find(b => b.id === profile && !b.members && !b.hidden)
    if (!bot) continue
    const requested = sid === bot.session ? undefined : sid
    const key = keyFor(profile, requested)
    const existing = get().threads[key]
    if (existing?.sid && existing.sid !== sid) continue
    if (!existing) set(s => ({ threads: { ...s.threads, [key]: {
      ...emptyThread(profile, requested), draft: read('draft:' + key, ''),
    } } }))
    if (!existing?.loading && !existing?.rows.some(settlingSend)) keys.add(key)
  }
  for (const key of keys) void loadChat(key, true)
}
