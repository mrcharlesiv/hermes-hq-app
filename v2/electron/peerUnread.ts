import { botRowPreview, unreadTime } from '../src/shared/chatPreview'
import { publicRows } from '../src/shared/continuity'
import type { Bot } from '../src/shared/types'
import type { GatewayMarker } from '../src/shared/gateways'
import { readTranscriptPage } from './transcriptPage'
import { displayRows, openingTurn, previewSlot, type OpeningPage } from './openingPages'

type Hint = { sid: string; stamp: string; active: number }
type Ticket = { stamp: string; at?: number; until: number; prior?: Hint }
type Page = OpeningPage & { sid: string; preview: string }
type Observer = {
  current(): boolean
  paused?(): boolean
  working(profile: string): boolean
  read(profile: string, sid: string, limit: number, cursor?: string): ReturnType<typeof readTranscriptPage>
  changed?(): void
}

/** A roster timestamp is a hint, not a reply. Unread verification and the
 * opening share one stored page. Neither subscribes or writes a read mark. */
export class PeerUnread {
  constructor(private source?: string) {}
  private times = new Map<string, Ticket>()
  private known = new Map<string, Hint>()
  private pages = new Map<string, Page>()
  // An empty projection vetoes the corresponding roster words, not all
  // future roster lines. Keep vetoes private, outside offered pages.
  private vetoes = new WeakMap<Page, string>()
  private joined = false
  missed = false
  pause() {
    // Roll back only outstanding work; completed answers survive screen lock.
    for (const [id, ticket] of this.times) {
      if (!ticket.prior || this.known.get(id)?.stamp !== ticket.stamp) continue
      this.times.delete(id)
      this.known.set(id, ticket.prior)
      this.missed = true
    }
  }
  clear(reconnect = false) {
    this.missed = false
    this.pages.clear()
    if (!reconnect) {
      this.joined = false
      this.known.clear()
      this.times.clear()
    } else {
      // Invalidate queued and in-flight tickets. Keep only the verified
      // timestamp (never words) so an unchanged reconnect costs no RPC.
      for (const [id, ticket] of this.times) if (ticket.until !== Infinity) this.times.delete(id)
    }
  }
  page(profile: string, sid: string) {
    const page = this.pages.get(profile)
    if (page?.sid === sid) return page
  }
  async verify(bots: Bot[], marker: (id: string) => GatewayMarker | undefined,
    client: (id: string) => Parameters<typeof readTranscriptPage>[0], ms: number, observer?: Observer) {
    const eligible = bots.filter(b => b.session && !b.hidden && !b.members &&
      marker(b.id)?.mutedUntil !== Number.MAX_SAFE_INTEGER).slice(0, 500)
    const next = new Map(eligible.map(b => [b.id, { sid: b.session!, active: b.lastActive,
      stamp: b.sessionStamp ?? JSON.stringify([b.session, b.lastActive]) }]))
    const before = this.known
    this.known = next
    for (const [id, old] of before) {
      if (next.get(id)?.sid !== old.sid) { this.times.delete(id); this.pages.delete(id) }
    }
    // Initial join takes no transcript reads. Do not compare a replacement
    // session with its predecessor, even when the new one has a later time.
    if (!this.joined) { this.joined = true; return }
    const paused = observer?.paused?.()
    if (!paused) this.missed = false
    const jobs: Promise<void>[] = []
    for (const bot of eligible.sort((a, b) => Number(!!marker(b.id)?.unread) - Number(!!marker(a.id)?.unread))) {
      const id = bot.id, mark = marker(id), prior = before.get(id)
      const hint = next.get(id)!, { sid, stamp } = hint
      const changed = observer && prior?.sid === sid && stamp !== prior.stamp && hint.active >= prior.active
      const verify = mark && mark.through > 0 && !mark.unread && mark.mutedUntil <= Date.now() &&
        bot.lastActive > mark.through + 1000
      if (!changed && !verify) continue
      if (changed && observer.working(id)) {
        // Keep the pre-run stamp for the next settled roster.
        next.set(id, prior)
        continue
      }
      const old = this.times.get(id)
      if (old?.stamp === stamp && old.until > Date.now()) {
        if (verify) bot.unreadAt = old.at
        continue
      }
      if (paused) {
        if (changed) next.set(id, prior)
        this.missed = true
        continue
      }
      if (!changed && (jobs.length >= 2 || ms <= 0)) continue
      const ticket: Ticket = { stamp, until: Date.now() + 60000, prior: changed ? prior : hint }
      this.times.set(id, ticket)
      const job = previewSlot(async signal => {
        const current = () => !signal.aborted && this.times.get(id) === ticket && this.known.get(id)?.stamp === stamp &&
          (!observer || (observer.current() && !observer.paused?.()))
        if (!current()) return
        const at = Date.now()
        const turn = await openingTurn(sid, (limit, cursor) => {
          if (!current()) throw Error('The conversation changed.')
          return verify ? readTranscriptPage(client(id), sid, limit, cursor) : observer!.read(id, sid, limit, cursor)
        })
        if (!current()) return
        if (!turn) {
          const old = this.page(id, sid), line = botRowPreview(bot.rosterPreview)
          if (old && !old.preview && !old.rows.length && line && this.vetoes.get(old) !== line) {
            this.pages.delete(id)
            observer?.changed?.()
          }
          return
        }
        const shown = turn.rows
        ticket.at = unreadTime(shown, turn.more)
        ticket.until = Infinity
        if (verify) bot.unreadAt = ticket.at
        if (!observer || observer.working(id)) return
        this.pages.delete(id)
        const page = { at, sid, rows: displayRows(publicRows(shown)), preview: botRowPreview(undefined, shown) }
        if (!page.preview) this.vetoes.set(page, botRowPreview(bot.rosterPreview))
        this.pages.set(id, page)
        if (this.pages.size > 24) this.pages.delete(this.pages.keys().next().value!)
        observer.changed?.()
      }, this.source ?? this).catch(() => {}).finally(() => { ticket.prior = undefined })
      // A new display read never holds back the roster. Preserve the existing
      // bounded wait only when the unread projection needs the same answer.
      if (verify && jobs.length < 2) jobs.push(job)
    }
    if (!jobs.length) return
    let timer: ReturnType<typeof setTimeout> | undefined
    try {
      await Promise.race([Promise.all(jobs), new Promise(resolve => {
        timer = setTimeout(resolve, Math.min(ms, 800))
      })])
    } finally { clearTimeout(timer) }
  }
}
