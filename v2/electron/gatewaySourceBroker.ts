import { PreviewNotes, type PreviewReason } from './previewNotes'
import { randomUUID } from 'node:crypto'
import { isDeepStrictEqual } from 'node:util'
import { safePresence, withoutWords, type GatewayPresence, type GatewaySection, type BrowseSection } from '../src/shared/gateways'

/** A process-wide lane, shared across sources and operation-specific readers.
 * Keys must include account incarnation, permission set and data kind. No settled cache. */
export class ReadBudget {
  private flights = new Map<string, Promise<unknown>>()
  private pending: (() => void)[] = []
  private active = 0

  read<T>(key: string, read: () => Promise<T>, current: () => boolean = () => true): Promise<T> {
    const prior = this.flights.get(key)
    if (prior) return prior as Promise<T>
    if (this.active >= 4 && this.pending.length >= 32) return Promise.reject(Error('Gateway reads are busy. Try again.'))
    const flight = this.run(read, current).finally(() => {
      if (this.flights.get(key) === flight) this.flights.delete(key)
    })
    this.flights.set(key, flight)
    return flight
  }

  private async run<T>(read: () => Promise<T>, current: () => boolean) {
    if (this.active >= 4) await new Promise<void>(resolve => this.pending.push(resolve))
    else this.active++
    try {
      if (!current()) throw Error('This gateway changed. Refresh and try again.')
      const value = await read()
      if (!current()) throw Error('This gateway changed. Refresh and try again.')
      return value
    } finally {
      const next = this.pending.shift()
      if (next) next()
      else this.active--
    }
  }
}

export type GatewaySource = {
  id: string
  name: string
  engine?: 'openclaw'
  harness?: 'hq'
  sleeping?: boolean
  generation: string
  permissions: string
  mainSession?(profile: string): string | undefined
  presence?: () => GatewayPresence
  project?(value: GatewayPresence): GatewayPresence
  // Supplied only by the owning account's window, never generic presence.
  speech?: () => import('../src/shared/sourceSpeech').SourceSpeech | undefined
  read(): Promise<GatewayPresence>
  // Message text, held in memory by the owner. Only an allowed view receives it.
  preview?(profile: string): string | undefined
  previewReason?(profile: string): PreviewReason | undefined
  // Main-only profile descriptor, never projected into generic presence.
  portrait?(profile: string): import('./gatewayPortraits').Portrait | undefined
  close(): void
}
type Entry = { source: GatewaySource; value: GatewayPresence; flight?: Promise<GatewayPresence> }
type Offer = { id: string; profile?: string; sid?: string; main?: string; hidden?: boolean; stamp: string; expires: number }
type View = {
  token: string
  previews?: () => boolean
  notes?: PreviewNotes
  send: (sections: BrowseSection[]) => void
  offers: Map<string, Offer>
  sections: BrowseSection[]
  published?: boolean
}
const closed: GatewayPresence = { state: 'closed', bots: [] }
const unavailable = 'This gateway changed. Refresh and try again.'
/** Hidden Bots leave the broker only through a live All Gateways view. */
function shown(value: GatewayPresence): GatewayPresence {
  const { hidden: _, ...rest } = value
  return rest
}
const stamp = (s: GatewaySource) => JSON.stringify([s.id, s.generation, s.permissions])

/** Structural equality for BrowseSection[] that compares base64 avatar strings directly without JSON.stringify. */
function sameFace(a: BrowseSection['bots'][number]['face'], b: BrowseSection['bots'][number]['face']): boolean {
  if (a === b) return true
  if (!a || !b) return false
  if (a.image !== b.image || a.shape !== b.shape || a.color !== b.color) return false
  return a.head === b.head || isDeepStrictEqual(a.head, b.head)
}

function sameStringList(a?: string[], b?: string[]): boolean {
  if (a === b) return true
  if (!a || !b || a.length !== b.length) return false
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false
  return true
}

function sameBrowseSections(prev: BrowseSection[], next: BrowseSection[]): boolean {
  if (prev.length !== next.length) return false
  for (let i = 0; i < prev.length; i++) {
    const a = prev[i]
    const b = next[i]
    if (
      a.id !== b.id ||
      a.name !== b.name ||
      a.state !== b.state ||
      a.sleeping !== b.sleeping ||
      a.background !== b.background ||
      a.engine !== b.engine ||
      a.harness !== b.harness ||
      a.row !== b.row ||
      a.signedOut !== b.signedOut ||
      a.readOnly !== b.readOnly || a.jobs !== b.jobs || a.agentFiles !== b.agentFiles ||
      !sameStringList(a.sections, b.sections) || !isDeepStrictEqual(a.hidden, b.hidden) ||
      a.bots.length !== b.bots.length
    )
      return false
    for (let j = 0; j < a.bots.length; j++) {
      const ba = a.bots[j]
      const bb = b.bots[j]
      if (
        ba.profile !== bb.profile ||
        ba.name !== bb.name ||
        ba.unread !== bb.unread ||
        ba.working !== bb.working ||
        ba.attention !== bb.attention ||
        ba.row !== bb.row ||
        ba.room !== bb.room ||
        ba.chatUnread !== bb.chatUnread ||
        ba.chatWorking !== bb.chatWorking ||
        ba.lastActive !== bb.lastActive ||
        ba.created !== bb.created ||
        ba.order !== bb.order ||
        ba.section !== bb.section || ba.pinOrder !== bb.pinOrder || ba.primary !== bb.primary ||
        ba.group !== bb.group || ba.marked !== bb.marked || ba.muted !== bb.muted ||
        ba.main !== bb.main || ba.chats !== bb.chats || !sameStringList(ba.under, bb.under) ||
        !sameStringList(ba.unreadChats, bb.unreadChats) ||
        ba.photoPending !== bb.photoPending ||
        ba.preview !== bb.preview ||
        ba.role !== bb.role ||
        ba.people !== bb.people ||
        ba.pinned !== bb.pinned ||
        !sameStringList(ba.members, bb.members) ||
        !sameFace(ba.face, bb.face)
      )
        return false
    }
  }
  return true
}

/** Main owns accounts, adapters and lifetimes. A view can request only a directory
 * refresh or a previously offered navigation. This is not a generic RPC router. */
export class GatewaySourceBroker {
  private entries = new Map<string, Entry>()
  private views = new Map<number, View>()
  private holds = new Map<string, number>()
  private epochs = new Map<string, number>()
  private portraitStamps = new Map<string, string>()
  onPortraitChange?: (id?: string, notify?: boolean) => void
  /** Any source lifetime may have changed; open leases should check theirs. */
  onChange?: () => void
  private scope(source: GatewaySource) {
    return JSON.stringify([stamp(source), this.epochs.get(source.id) ?? 0])
  }
  offline(id: string) {
    this.epochs.set(id, (this.epochs.get(id) ?? 0) + 1)
    const entry = this.entries.get(id)
    const value: GatewayPresence = {state:'offline', bots:[]}
    if (entry) entry.value = value
    this.updated?.(id, value)
    this.publish()
  }
  async reconnected(id: string) {
    await this.entries.get(id)?.flight
    if (this.interested(id)) await this.read(id, false)
  }
  constructor(private sources: () => GatewaySource[], readonly budget = new ReadBudget(), private now = Date.now,
    private updated?: (id:string, value:GatewayPresence) => void) {}

  /** Acquire an operation-specific client for a main-validated conversation.
   * Never look up a replacement after an await: a revoked lease fails closed. */
  conversation<T>(
    id: string,
    create: (
      id: string,
      check: () => void,
      speech: () => import('../src/shared/sourceSpeech').SourceSpeech | undefined,
    ) => T,
  ) {
    const source = this.source(id)
    if (!source || source.sleeping) throw Error(unavailable)
    const generation = this.scope(source)
    let live = true
    const check = () => {
      const current = this.source(id)
      if (!live || !current || this.scope(current) !== generation) throw Error(unavailable)
    }
    const release = this.retain(id)
    const speech = (): import('../src/shared/sourceSpeech').SourceSpeech | undefined => {
      check()
      const answer = this.source(id)?.speech?.()
      check()
      if (
        !answer ||
        !['off', 'mac', 'gateway'].includes(answer.choice) ||
        typeof answer.revision !== 'string'
      )
        return
      // Reconstruct rather than forwarding even an internal provider object.
      return { choice: answer.choice, revision: answer.revision }
    }
    let client: T
    try {
      client = create(source.id, check, speech)
    } catch (error) {
      release()
      throw error
    }
    return {
      client,
      speech,
      generation: randomUUID(),
      check,
      async run<R>(operation: (client: T) => Promise<R>): Promise<R> {
        check()
        const result = await operation(client)
        check()
        return result
      },
      close() { if (live) { live = false; release() } },
    }
  }
  portraitSource(id: string, profile: string): import('./gatewayPortraits').PortraitScope | undefined {
    const source = this.source(id)
    if (!source || source.engine || source.sleeping) return
    const section = this.sections().find((s) => s.id === id)
    if (section?.state !== 'online' || !section.bots.some((b) => b.profile === profile)) return
    const portrait = source.portrait?.(profile)
    return portrait && { stamp: this.scope(source), portrait }
  }
  private source(id: string) {
    return this.sources().find((source) => source.id === id)
  }
  private current(source: GatewaySource) {
    const next = this.source(source.id)
    return !!next && stamp(next) === stamp(source)
  }
  private entry(source: GatewaySource) {
    let entry = this.entries.get(source.id)
    if (!entry || stamp(entry.source) !== stamp(source)) {
      // A replacement may have an old read still draining. Its finally releases
      // only that incarnation, never the replacement's transport.
      if (entry && !entry.flight) entry.source.close()
      entry = { source, value: { state: 'connecting', bots: [] } }
      this.entries.set(source.id, entry)
    }
    return entry
  }
  private interested(id: string) { return this.views.size > 0 || (this.holds.get(id) ?? 0) > 0 }
  private release(id: string, entry: Entry) {
    if (entry.flight || (this.entries.get(id) === entry && this.interested(id))) return
    if (this.entries.get(id) === entry) {
      this.entries.delete(id)
      // Record the retired directory's projection silently too; otherwise the
      // next unrelated publication would turn retirement into a renewal edge.
      const source = this.source(id),
        section = this.sections().find((s) => s.id === id)
      if (source && section) this.portraitStamps.set(id, this.portraitStamp(source, section))
      else this.portraitStamps.delete(id)
      // Pool retirement is not a new source offer. Fence bytes without asking
      // a mounted renderer to recreate the very lease being released.
      this.onPortraitChange?.(id, false)
    }
    entry.source.close()
  }
  retain(id: string) {
    this.holds.set(id, (this.holds.get(id) ?? 0) + 1)
    let held = true
    return () => {
      if (!held) return
      held = false
      const count = (this.holds.get(id) ?? 1) - 1
      if (count) this.holds.set(id, count)
      else this.holds.delete(id)
      const entry = this.entries.get(id)
      if (entry) this.release(id, entry)
    }
  }
  ids() { return this.sources().map(source => source.id) }
  /** The last checked answer of a gateway without a window, as it was read. */
  peek(id: string): GatewayPresence | undefined {
    const source = this.source(id), entry = this.entries.get(id)
    return source && !source.presence && entry && stamp(entry.source) === stamp(source) ? entry.value : undefined
  }
  /** A held gateway whose last answer went with its old account or connection. */
  dropped(id: string) {
    const source = this.source(id), entry = this.entries.get(id)
    return !!source && (!entry || (!entry.flight && stamp(entry.source) !== stamp(source)))
  }
  read(id: string, transient = true): Promise<GatewayPresence> {
    const source = this.source(id)
    if (!source) return Promise.resolve(closed)
    if (source.presence) return Promise.resolve(shown(safePresence(source.presence(), true, true)))
    const entry = this.entry(source)
    // Legacy picker reads are temporary owners too: closing a Browse view must
    // not cancel a compatible picker read that joined its queued/in-flight work.
    const release = transient ? this.retain(id) : () => {}
    if (entry.flight) return entry.flight.then(shown).finally(release)
    const incarnation = this.scope(source)
    const current = () => this.current(source) && this.scope(source) === incarnation && this.entries.get(id) === entry && this.interested(id)
    entry.flight = this.budget.read(incarnation + ':directory', async () => {
      let timer: ReturnType<typeof setTimeout> | undefined
      try {
        return await Promise.race([source.read(), new Promise<GatewayPresence>((_, reject) => {
          timer = setTimeout(() => { source.close(); reject(Error('Gateway list timed out.')) }, 7500)
        })])
      } finally { clearTimeout(timer) }
    }, current)
      .then(value => current() ? safePresence(value, true, true) : closed)
      .catch(() => ({state:'offline' as const, bots:[]}))
      .then(value => {
        if (current()) {
          entry.value = value
          this.updated?.(id, value)
          this.publish()
        }
        return current() ? value : closed
      }).finally(() => {
        entry.flight = undefined
        this.release(id, entry)
      })
    return entry.flight.then(shown).finally(release)
  }
  start(window: number, token: string, send: View['send'], previews?: View['previews'], note?: (line: string) => void) {
    if (typeof token !== 'string' || !token || token.length > 128) throw Error(unavailable)
    const previous = this.views.get(window)
    if (previous?.token === token) return this.snapshot(window, token)
    this.views.set(window, { token, send, previews, notes: note ? new PreviewNotes(note, this.now) : undefined, offers: new Map(), sections: [] })
    // Publish open sources immediately; closed sources settle independently.
    const list = this.sources()
    this.publish(list)
    for (const source of list) {
      if (!source.presence && !this.entries.has(source.id)) void this.read(source.id, false)
    }
    return this.snapshot(window, token)
  }
  refresh(window: number, token: string) {
    this.view(window, token)
    const list = this.sources()
    for (const source of list) if (!source.presence) void this.read(source.id, false)
    this.publish(list)
    return this.snapshot(window, token)
  }
  stop(window: number, token?: string) {
    const view = this.views.get(window)
    if (!view || (token !== undefined && view.token !== token)) return
    this.views.delete(window)
    for (const [id, entry] of this.entries) this.release(id, entry)
  }
  changed(id?: string) {
    // Account removal, connection/permission changes and presence replace a
    // section, never append rows or preserve an offline search/counter cache.
    const list = this.sources()
    const byId = new Map(list.map(source => [source.id, source]))
    for (const [key, entry] of this.entries) {
      const source = byId.get(key)
      if (!source || stamp(source) !== stamp(entry.source) || source.presence) {
        this.entries.delete(key)
        this.release(key, entry)
      }
    }
    this.publish(list, byId)
    if (this.views.size) for (const source of list) {
      if (!source.presence && !this.entries.has(source.id) && (id === undefined || id === source.id)) void this.read(source.id, false)
    }
  }
  private view(window: number, token: string) {
    const view = this.views.get(window)
    if (!view || view.token !== token) throw Error(unavailable)
    return view
  }
  private sectionFor(source: GatewaySource): GatewaySection {
    return { id: source.id, name: source.name, ...(source.sleeping ? {sleeping:true} : {}), ...(source.engine ? { engine: source.engine } : {}), ...(source.harness ? { harness: source.harness } : {}), ...shown(this.presence(source)) }
  }
  /** With last messages, for main only. Main and the picker below strip them for whoever may not show them. */
  sections(list = this.sources()): GatewaySection[] {
    return list.map(source => this.sectionFor(source))
  }
  private presence(source: GatewaySource) {
    const entry = this.entries.get(source.id)
    const value = source.presence?.() ??
      (entry && stamp(entry.source) === stamp(source) ? entry.value : { state: 'connecting' as const, bots: [] })
    return safePresence(source.project?.(value) ?? value, true, true)
  }
  snapshot(window: number, token: string): BrowseSection[] {
    return this.view(window, token).sections
  }
  private project(
    window: number,
    token: string,
    baseSections: GatewaySection[],
    byId: Map<string, GatewaySource>,
  ): BrowseSection[] {
    const view = this.view(window, token)
    const targetKey = (value: Pick<Offer, 'id' | 'profile' | 'sid' | 'hidden' | 'stamp'>) =>
      JSON.stringify([value.id, value.profile, value.sid, !!value.hidden, value.stamp])
    const prior = new Map(
      [...view.offers]
        .filter(([, value]) => value.expires > this.now())
        .map((entry) => [targetKey(entry[1]), entry]),
    )
    const offers = new Map<string, Offer>()
    const sections = baseSections
      .map((section) => {
        const source = byId.get(section.id)!
        const scope = this.scope(source)
        const offer = (profile?: string, sid?: string, hidden?: boolean) => {
          // An unchanged presence update must not revoke a row between pointer
          // down and click. Removed rows and changed incarnations are not retained.
          const old = prior.get(targetKey({ id: source.id, profile, sid, hidden, stamp: scope }))
          const main = profile && !hidden ? source.mainSession?.(profile) : undefined
          const current = old?.[1].main === main ? old : undefined
          const row = current?.[0] ?? randomUUID()
          offers.set(
            row,
            current?.[1] ?? { id: source.id, profile, sid, main, hidden, stamp: scope, expires: this.now() + 60_000 },
          )
          return row
        }
        const preview = (profile: string) => {
          const text = view.previews?.() ? source.preview?.(profile)?.slice(0, 180) : undefined
          return text ? { preview: text } : {}
        }
        if (view.previews?.() && section.state !== 'connecting')
          view.notes?.report(section.id, section.bots.filter(bot => !preview(bot.profile).preview).map(bot =>
            section.state !== 'online' ? 'failed' : source.previewReason?.(bot.profile) ?? 'absent'))
        const hidden = view.previews?.() ? this.presence(source).hidden : undefined
        const { hidden: _, ...plain } = section
        return {
          ...plain,
          row: offer(),
          bots: section.bots.map((bot) => ({
            ...bot,
            ...preview(bot.profile),
            row: offer(bot.profile, bot.attention),
          })),
          ...(hidden
            ? {
                hidden: withoutWords({ ...plain, hidden: hidden }).hidden!.map((bot) => ({
                  ...bot,
                  row: offer(bot.profile, undefined, true),
                })),
              }
            : {}),
        }
      })
    view.offers = offers
    return sections
  }
  // A hidden Bot's row is good for unhiding it and nothing else.
  resolve(window: number, token: string, row: string, operation: 'open', unhide = false) {
    const offer = this.view(window, token).offers.get(row)
    const source = offer && this.source(offer.id)
    if (
      operation !== 'open' ||
      !offer ||
      !!offer.hidden !== unhide ||
      !source ||
      offer.expires <= this.now() ||
      offer.stamp !== this.scope(source)
    )
      throw Error(unavailable)
    if (source.sleeping) throw Error('Manage this gateway in Hermes Cloud.')
    if (offer.profile) {
      const section = this.sectionFor(source)
      const bots = unhide ? this.presence(source).hidden : section?.bots
      if (
        section?.state !== 'online' ||
        !bots?.some((bot) => bot.profile === offer.profile && bot.attention === offer.sid)
      )
        throw Error(unavailable)
    }
    return {
      id: offer.id,
      ...(offer.profile ? { profile: offer.profile } : {}),
      ...(offer.sid ? { sid: offer.sid } : {}),
    }
  }
  /** Only send the expected main session to its owning window. */
  readMembers(window: number, token: string, id: string, rows: string[], account: string) {
    const view = this.view(window, token), source = this.source(id)
    const section = this.sections().find(s => s.id === id)
    if (!source || source.sleeping || section?.state !== 'online') return []
    const visible = new Map(section.bots.map(bot => [bot.profile, bot]))
    const stamp = this.scope(source)
    return [...new Set(rows)].flatMap(row => {
      const offer = view.offers.get(row)
      if (!offer?.profile || !offer.main || offer.id !== id || offer.hidden ||
          offer.stamp !== stamp || offer.expires <= this.now()) return []
      const bot = visible.get(offer.profile)
      return bot && bot.attention === offer.sid && source.mainSession?.(offer.profile) === offer.main
        ? [{profile:offer.profile, session:offer.main, account}] : []
    })
  }
  private portraitStamp(source: GatewaySource, section: GatewaySection) {
    const pictures =
      !source.engine && !source.sleeping && section.state === 'online'
        ? section.bots
            .flatMap((bot) => {
              const portrait = source.portrait?.(bot.profile)
              return portrait ? [[bot.profile, portrait.version]] : []
            })
            .sort((a, b) => a[0].localeCompare(b[0]))
        : []
    // A closed owner's newly eligible directory needs one read after waking.
    // This is an availability edge, not a timer or an image reference.
    const pending = !source.presence && !source.engine && !source.sleeping && section.state === 'connecting'
    return pictures.length
      ? JSON.stringify([this.scope(source), pictures])
      : pending
        ? JSON.stringify(['pending', stamp(source)])
        : '[]'
  }
  portraitsChanged(list = this.sources(), index = new Map(list.map(source => [source.id, source])), sections = this.sections(list)) {
    // Only private picture/availability changes notify renderers. In particular,
    // repeated offline epochs and ordinary unread/order publications do not.
    const next = new Map<string, string>(),
      changed: string[] = []
    for (const section of sections) {
      const source = index.get(section.id)!
      const value = this.portraitStamp(source, section)
      next.set(section.id, value)
      if ((this.portraitStamps.get(section.id) ?? '[]') !== value) changed.push(section.id)
    }
    for (const [id, value] of this.portraitStamps) if (!next.has(id) && value !== '[]') changed.push(id)
    // Install first: synchronous invalidation must not rediscover the same edge.
    this.portraitStamps = next
    for (const id of changed) this.onPortraitChange?.(id)
  }
  /** Row text changed in an already-open conversation. No directory refresh or lease change. */
  repaint() {
    this.publish(undefined, undefined, true)
  }
  private publish(list?: GatewaySource[], byId?: Map<string, GatewaySource>, repaint = false) {
    if (!repaint) this.onChange?.()
    const sources = list ?? this.sources()
    const index = byId ?? new Map(sources.map(source => [source.id, source]))
    const sections = this.sections(sources)
    if (!repaint) this.portraitsChanged(sources, index, sections)
    if (!this.views.size) return
    const baseSections = sections.map(withoutWords)
    for (const [window, view] of this.views) {
      const prev = view.sections
      const next = this.project(window, view.token, baseSections, index)
      const changed = !view.published || !sameBrowseSections(prev, next)
      view.sections = next
      view.published = true
      if (changed) view.send(view.sections)
    }
  }
}
