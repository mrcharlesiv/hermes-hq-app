import type {
  GatewaySelection,
  GatewayTabRequest,
  GatewayTabRoute,
  GatewayTabSnapshot,
  GatewayTabState,
  GatewayTabStatus,
} from '../src/shared/gatewayTabs'
import { gatewayTabLabel } from '../src/shared/gatewayTabs'
import type { RemoteGatewayState } from '../src/shared/types'
import {
  changeTabDestination,
  filterHistory,
  groupWindowTabs,
  mergeHiddenTabs,
  windowTabKey,
  type WindowTab,
} from '../src/shared/windowTabs'
import { readRosterView, rosterFilters, type RosterView } from '../src/shared/rosterView'
import { SealedFile, type VaultCipher } from './continuity'

// `tabs` is the union of every book. Versions before per-window books read only
// that field, so going back one version keeps every tab and pin.
type Saved = Pick<GatewayTabSnapshot, 'enabled' | 'tabs' | 'view'> & {
  presentations?: string[]
  windows?: Record<string, WindowTab[]>
}
type Live = Pick<WindowTab, 'busy' | 'unread' | 'needs'>
const invalid = 'Choose an available gateway tab.'
const validId = (value: unknown): value is string =>
  typeof value === 'string' && !!value && value.length <= 512 && !/[\u0000-\u001f\u007f]/.test(value)
function route(input: GatewayTabRoute, ids: Set<string>) {
  if (
    !ids.has(input?.gateway) ||
    ('draftKey' in input && input.draftKey !== undefined) ||
    !validId(input.profile) ||
    (input.sid !== undefined && !validId(input.sid)) ||
    (input.page !== undefined && (input.sid !== undefined || !validTabPage(input.page)))
  )
    throw Error(invalid)
  const { gateway, profile, sid, page } = input
  return { gateway, profile, sid, page, title: gatewayTabLabel(input.title) }
}

// Keep the main-process allowlist exhaustive without importing React or the
// renderer's icons into Electron.
const pages: Record<NonNullable<GatewayTabRoute['page']>, true> = {
  sessions: true,
  board: true,
  jobs: true,
  files: true,
  tasks: true,
  tiles: true,
  projects: true,
  activity: true,
  inbox: true,
  memory: true,
  terminal: true,
  'quick-actions': true,
}
const validTabPage = (value: unknown) => typeof value === 'string' && Object.hasOwn(pages, value)

// Never forward arbitrary renderer objects. A book has navigation metadata
// only. A draft tab stays entirely in its original window, and work state comes
// from the owning window's status report.
function strip(input: WindowTab[], ids: Set<string>) {
  if (!Array.isArray(input) || input.length > 4096) throw Error(invalid)
  const tabs = new Map<string, WindowTab>()
  for (const tab of input) {
    if (tab?.draftKey !== undefined) continue
    if (!tab) throw Error(invalid)
    const { gateway, profile, sid, title, pinned, used } = tab
    if (
      gateway === undefined ||
      !ids.has(gateway) ||
      !validId(profile) ||
      (sid !== undefined && !validId(sid))
    )
      throw Error(invalid)
    tabs.set(windowTabKey({ gateway, profile, sid }), {
      gateway,
      profile,
      sid,
      title: gatewayTabLabel(title),
      ...(pinned === true ? { pinned: true } : {}),
      ...(used !== undefined && Number.isSafeInteger(used) && used >= 0 ? { used } : {}),
    })
  }
  return groupWindowTabs([...tabs.values()])
}

const empty = (): GatewayTabState => ({ tabs: [], history: [], index: -1 })
const own = (id: string) => (item: { gateway?: string }) => item.gateway === id
const gatewayOf = (key: string) => (JSON.parse(key) as string[])[0]

// The compatibility list: each gateway's own order first, then tabs that only an
// All Gateways window holds. A pin in any book survives.
function union(books: Map<string, GatewayTabState>) {
  const tabs = new Map<string, WindowTab>()
  const all = [...books]
  for (const tab of [
    ...all.flatMap(([id, book]) => book.tabs.filter(own(id))),
    ...all.flatMap(([, book]) => book.tabs),
  ]) {
    const key = windowTabKey(tab)
    const old = tabs.get(key)
    if (!old) tabs.set(key, tab)
    else if (tab.pinned && !old.pinned) tabs.set(key, { ...old, pinned: true })
  }
  return groupWindowTabs([...tabs.values()])
}

/** One main-process owner keeps a separate book for each gateway window and
 * serializes its changes. A window reads and writes only its own book.
 * The encrypted disk copy contains neither navigation history nor work state. */
export class GatewayTabs {
  private readonly file: SealedFile<Saved>
  private gateways: GatewayTabSnapshot['gateways'] = []
  private ids = new Set<string>()
  private books = new Map<string, GatewayTabState>()
  // Work state of chats, reported only by the gateway window that owns them.
  private live = new Map<string, Live>()
  private views = new Map<string, string>()
  private revisions = new Map<string, number>()
  private losses = new Map<string, number>()
  private retired = new Map<string, Set<string>>()

  /** Only a complete Hermes profile response (including hidden profiles)
   * reaches here. Rooms have their own membership authority. */
  reconcileRoster(id: string, profiles: ReadonlySet<string>) {
    if (!profiles.size) return
    this.load()
    if (!this.ids.has(id)) return
    const missing = this.retired.get(id) ?? new Set<string>()
    for (const profile of profiles) missing.delete(profile)
    const keep = (tab: WindowTab) => {
      if (tab.gateway !== id || tab.profile.startsWith('room:') || profiles.has(tab.profile)) return true
      missing.add(tab.profile)
      this.live.delete(windowTabKey(tab))
      return false
    }
    let changed = false
    for (const [owner, book] of this.books) {
      const tabs = book.tabs.filter(keep)
      const next = filterHistory(book, route => !!route.page || keep(route))
      if (tabs.length === book.tabs.length && next === book) continue
      this.books.set(owner, {tabs, history:next.history, index:next.index})
      this.losses.set(owner, (this.losses.get(owner) ?? 0) + 1)
      changed = true
    }
    if (missing.size) this.retired.set(id, missing)
    else this.retired.delete(id)
    if (!changed) return
    this.broadcast()
    // As on gateway removal, a locked vault cannot keep these rows live.
    try { this.save() } catch { /* The next book save includes the removal. */ }
  }
  private enabled = false
  private presentations = new Set<string>()
  private rosterView?: RosterView
  private focusedId?: string
  private revision = 0

  constructor(
    root: string,
    cipher: VaultCipher,
    private list: () => RemoteGatewayState,
    private publish: (snapshot: GatewayTabSnapshot) => void,
  ) {
    this.file = new SealedFile(root, cipher, 'gateway-tabs')
  }

  private load() {
    if (this.revision) return
    const saved = this.file.read()
    this.updateDirectory()
    if (saved) {
      this.enabled = saved.enabled === true && this.ids.size > 1
      if (this.enabled && Array.isArray(saved.presentations))
        this.presentations = new Set(saved.presentations.filter(id => this.ids.has(id)))
      const known = (tabs: WindowTab[]) =>
        strip(tabs.filter((t) => t.gateway !== undefined && this.ids.has(t.gateway)), this.ids)
      // A file from before per-window books has one shared list. Each gateway
      // window gets its own tabs, and an All Gateways window gets all of them.
      const shared = saved.windows ? [] : known(saved.tabs)
      for (const id of this.ids) {
        const tabs = saved.windows
          ? known(saved.windows[id] ?? [])
          : this.presentations.has(id) ? shared : shared.filter(own(id))
        this.books.set(id, { ...empty(), tabs })
      }
      if (saved.view) this.rosterView = readRosterView(saved.view, this.ids)
    }
    this.commit()
  }

  private updateDirectory() {
    this.gateways = [
      { id: '', name: 'Local Hermes' },
      ...this.list()
        .gateways
        .map(({ id, name }) => ({ id, name })),
    ]
    // Saved labels need not be unique. Keep the suffix stable when a sign-in
    // changes the directory order, without exposing account IDs or origins.
    const labels = new Set<string>()
    for (const gateway of [...this.gateways].sort((a, b) => a.id.localeCompare(b.id))) {
      const name = gateway.name
      let suffix = 2
      while (labels.has(gateway.name.toLowerCase())) gateway.name = name + ' (' + suffix++ + ')'
      labels.add(gateway.name.toLowerCase())
    }
    this.ids = new Set(this.gateways.map((g) => g.id))
  }

  private book(id: string) {
    let book = this.books.get(id)
    if (!book) this.books.set(id, (book = empty()))
    return book
  }

  private presenting(id: string) {
    return this.enabled && this.presentations.has(id)
  }

  // This gateway's chats that other windows show in All Gateways view. Only
  // identifiers, so the owner can report their titles and work state.
  private watched(id: string) {
    const chats = new Map<string, { profile: string; sid?: string }>()
    for (const [other, book] of this.books) {
      if (other === id || !this.presenting(other)) continue
      for (const tab of book.tabs.filter(own(id)))
        chats.set(windowTabKey(tab), { profile: tab.profile, sid: tab.sid })
    }
    return [...chats].sort(([a], [b]) => a.localeCompare(b)).map(([, chat]) => chat)
  }

  // What one window may see. With its All Gateways view off, a window keeps the
  // other gateways' tabs in its book but shows and visits only its own.
  private view(id: string): GatewayTabState & Pick<GatewayTabSnapshot, 'watched'> {
    if (!this.enabled) return { ...empty(), watched: [] }
    const book = this.book(id)
    const all = this.presenting(id)
    const tabs = (all ? book.tabs : book.tabs.filter(own(id))).map((tab) =>
      tab.gateway === id ? tab : { ...tab, ...this.live.get(windowTabKey(tab)) })
    const { history, index } = all ? book : filterHistory(book, own(id))
    return { tabs, history, index, watched: this.watched(id) }
  }

  private body(id: string) {
    return {
      gateways: this.gateways,
      available: this.ids.size > 1,
      enabled: this.enabled,
      presentation: this.presenting(id),
      ...(this.losses.has(id) && {rosterLoss:this.losses.get(id)}),
      ...this.view(id),
      ...(this.enabled && this.rosterView ? { view: this.rosterView } : {}),
    }
  }

  private snapshot(id: string): GatewayTabSnapshot {
    return {
      id,
      focusedId: this.focusedId !== undefined && this.ids.has(this.focusedId) ? this.focusedId : undefined,
      revision: this.revisions.get(id) ?? this.revision,
      ...this.body(id),
    }
  }

  // Advance the revision only of windows whose own view changed, so edits in one
  // window never make another window's pending edit conflict.
  private commit() {
    const next = this.revision + 1
    const changed = new Set<string>()
    for (const id of this.ids) {
      const view = JSON.stringify(this.body(id))
      if (view === this.views.get(id)) continue
      this.views.set(id, view)
      this.revisions.set(id, next)
      this.revision = next
      changed.add(id)
    }
    return changed
  }

  // Publish to the windows that changed. An activation receipt also reaches the
  // window that is waiting to finish a tab command.
  private broadcast(except?: string, activationId?: string) {
    const changed = this.commit()
    for (const id of this.ids) {
      if (id === except || (!changed.has(id) && !activationId)) continue
      const snapshot = this.snapshot(id)
      if (activationId) snapshot.activationId = activationId
      this.publish(snapshot)
    }
  }

  private save(enabled = this.enabled, books = this.books, presentations = this.presentations) {
    const view = this.rosterView && { ...this.rosterView }
    if (view) for (const key of rosterFilters) delete view[key]
    this.file.save({
      ...(view ? { view } : {}),
      enabled,
      tabs: union(books),
      windows: Object.fromEntries([...books].map(([id, book]) => [id, strip(book.tabs, this.ids)])),
      ...(enabled && presentations.size
        ? { presentations: [...presentations].filter(id => this.ids.has(id)) }
        : {}),
    })
  }

  // Store first, so unavailable secure storage leaves every book as it was.
  private replace(changes: Map<string, GatewayTabState>) {
    const next = new Map([...this.books, ...changes])
    const changed = [...changes].some(([id, book]) =>
      JSON.stringify(book.tabs) !== JSON.stringify(this.books.get(id)?.tabs ?? []))
    if (changed) this.save(this.enabled, next)
    this.books = next
  }

  sharing(id: string) {
    return this.enabled && this.ids.has(id)
  }

  checkSelection(source: string, target: string, selection: GatewaySelection) {
    if (!this.sharing(source)) throw Error(invalid)
    const { historyIndex, profile, sid, page, activationId } = selection
    if (activationId !== undefined && !validId(activationId)) throw Error(invalid)
    route({ gateway: target, profile, sid, page }, this.ids)
    if (historyIndex === undefined) return
    const entry = this.view(source).history[historyIndex]
    if (
      !Number.isInteger(historyIndex) ||
      !entry ||
      entry.gateway !== target ||
      entry.profile !== profile ||
      entry.sid !== sid ||
      entry.page !== page
    )
      throw Error('That tab history has changed. Try again.')
  }

  // A window speaks only for its own gateway's watched chats. This adds no tab.
  private report(id: string, input: GatewayTabStatus[]) {
    if (
      !Array.isArray(input) ||
      input.length > 4096 ||
      input.some((item) => !validId(item?.profile) || (item.sid !== undefined && !validId(item.sid)))
    )
      throw Error(invalid)
    const watched = new Set(this.watched(id).map((chat) => windowTabKey({ ...chat, gateway: id })))
    const titles = new Map<string, string>()
    const live = new Map(this.live)
    for (const { profile, sid, title, busy, unread, needs } of input) {
      const key = windowTabKey({ gateway: id, profile, sid })
      if (!watched.has(key)) continue
      const label = gatewayTabLabel(title)
      if (label) titles.set(key, label)
      live.set(key, {
        busy: busy === true || undefined,
        unread: unread === true || undefined,
        needs: needs === true || undefined,
      })
    }
    const renamed = (tab: WindowTab) => {
      const title = titles.get(windowTabKey(tab))
      return title && title !== tab.title ? title : undefined
    }
    const changes = new Map<string, GatewayTabState>()
    for (const [other, book] of this.books)
      if (book.tabs.some(renamed))
        changes.set(other, {
          ...book,
          tabs: book.tabs.map((tab) => ({ ...tab, title: renamed(tab) ?? tab.title })),
        })
    this.replace(changes)
    this.live = live
  }

  // A closed gateway's chat that its list now names by another id. The books of
  // other windows follow. The gateway's own book waits for its own window: only
  // that window knows whether a draft or a file still waits under the old id,
  // and its tab is then the way back to it.
  moveLinked(id: string, profile: string, sid: string, moved: string) {
    this.load()
    if (!this.ids.has(id) || !validId(profile) || !validId(sid) || !validId(moved) || sid === moved) return
    const changes = new Map<string, GatewayTabState>()
    for (const [other, book] of this.books) {
      if (other === id) continue
      const next = changeTabDestination(book, { profile, sid, moved }, id)
      if (next !== book) changes.set(other, next)
    }
    if (!changes.size) return
    this.replace(changes)
    this.broadcast()
  }

  request(id: string, request: GatewayTabRequest): GatewayTabSnapshot {
    this.load()
    if (!this.ids.has(id)) throw Error(invalid)
    if ('enabled' in request) {
      if (typeof request.enabled !== 'boolean' || (request.enabled && this.ids.size < 2)) throw Error(invalid)
      if (request.enabled !== this.enabled) {
        this.save(request.enabled)
        this.enabled = request.enabled
        if (!this.enabled) this.presentations.clear()
        for (const [other, book] of this.books) this.books.set(other, { ...empty(), tabs: book.tabs })
        this.broadcast()
      }
    } else if ('presentation' in request) {
      if (typeof request.presentation !== 'boolean' || (request.presentation && !this.enabled)) throw Error(invalid)
      if (request.presentation !== this.presentations.has(id)) {
        const next = new Set(this.presentations)
        if (request.presentation) next.add(id); else next.delete(id)
        this.save(this.enabled, this.books, next)
        this.presentations = next
        this.broadcast()
      }
    } else if ('view' in request) {
      if (!this.enabled || (request.seed && this.rosterView)) return this.snapshot(id)
      const view = readRosterView(request.view, this.ids)
      if (JSON.stringify(view) !== JSON.stringify(this.rosterView)) {
        const previous = this.rosterView
        this.rosterView = view
        try {
          this.save()
        } catch (error) {
          this.rosterView = previous
          throw error
        }
        this.broadcast(id)
      }
    } else if ('destination' in request) {
      const change = request.destination
      if (
        !validId(change?.profile) ||
        (change.sid !== undefined && !validId(change.sid)) ||
        (change.rename !== undefined &&
          (!validId(change.rename) || change.rename === change.profile || change.sid !== undefined)) ||
        (change.moved !== undefined &&
          (!validId(change.moved) || change.moved === change.sid || change.sid === undefined || change.rename !== undefined))
      )
        throw Error(invalid)
      // Only the owning gateway can retire a destination, and it does so in
      // every book, including those of closed windows.
      const changes = new Map<string, GatewayTabState>()
      for (const [other, book] of this.books) {
        const next = changeTabDestination(book, change, id)
        if (next !== book) changes.set(other, next)
      }
      if (changes.size) {
        this.replace(changes)
        this.broadcast(id)
      }
    } else if ('status' in request) {
      if (this.enabled) {
        this.report(id, request.status)
        this.broadcast(id)
      }
    } else if ('revision' in request) {
      if (!this.enabled || request.revision !== this.revisions.get(id)) return { ...this.snapshot(id), conflict: true }
      const { index, history, activationId } = request
      if (activationId !== undefined && !validId(activationId)) throw Error(invalid)
      if (
        !Array.isArray(history) ||
        history.length > 40 ||
        !Number.isInteger(index) ||
        index < (history.length ? 0 : -1) ||
        index >= history.length
      )
        throw Error(invalid)
      const allowed = (tab: WindowTab) => !this.retired.get(tab.gateway!)?.has(tab.profile)
      let tabs = strip(request.tabs, this.ids).filter(allowed)
      let next = filterHistory({ history: history.map((entry) => route(entry, this.ids)), index },
        entry => !!entry.page || allowed(entry))
      if (!this.presenting(id)) {
        const book = this.book(id)
        tabs = mergeHiddenTabs(book.tabs, tabs.filter(own(id)), own(id))
        const shown = filterHistory(book, own(id))
        // Keep the hidden entries until this window actually navigates.
        next = index === shown.index && JSON.stringify(next.history) === JSON.stringify(shown.history)
          ? book
          : filterHistory(next, own(id))
      }
      this.replace(new Map([[id, { tabs, history: next.history, index: next.index }]]))
      this.broadcast(id, activationId)
    }
    return this.snapshot(id)
  }

  focus(id: string) {
    if (this.focusedId === id) return
    this.focusedId = id
    if (this.enabled) for (const other of this.ids) this.publish(this.snapshot(other))
  }

  closed(id: string) {
    let changed = false
    for (const [key, state] of this.live) {
      if (gatewayOf(key) !== id || (!state.busy && !state.needs)) continue
      this.live.set(key, { unread: state.unread })
      changed = true
    }
    if (changed) this.broadcast()
  }

  accountsChanged() {
    if (!this.revision) return
    this.updateDirectory()
    if (this.rosterView) this.rosterView = readRosterView(this.rosterView, this.ids)
    const enabled = this.enabled && this.ids.size > 1
    let changed = this.enabled !== enabled
    for (const id of this.presentations)
      if (!enabled || !this.ids.has(id)) changed = this.presentations.delete(id) || changed
    const known = (item: { gateway?: string }) => item.gateway !== undefined && this.ids.has(item.gateway)
    for (const [id, book] of this.books) {
      if (!this.ids.has(id)) {
        this.books.delete(id)
        this.retired.delete(id)
        this.losses.delete(id)
        this.views.delete(id)
        changed = true
        continue
      }
      const tabs = book.tabs.filter(known)
      changed ||= tabs.length !== book.tabs.length
      const { history, index } = filterHistory(book, (entry) => enabled && known(entry))
      this.books.set(id, { tabs, history, index })
    }
    for (const key of this.live.keys()) if (!this.ids.has(gatewayOf(key))) this.live.delete(key)
    this.enabled = enabled
    this.broadcast()
    // The account was already removed. A locked Keychain must never bring it
    // back into an open strip. Loading rechecks each saved id against the vault.
    if (changed) {
      try {
        this.save()
      } catch {
        /* Keep remaining gateways' encrypted pins intact. */
      }
    }
  }
}
