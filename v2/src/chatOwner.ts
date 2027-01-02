import { releasedTarget, releaseRoute, unsent, unsentKey, type Target } from './shared/unsent'
// Owners come from a verified host, never from a route, tab or Bot label.
// These are storage identifiers, not credentials or authority to make an RPC.
export type ChatOwner = readonly [gateway: string, account: string]
export function ownerOf(host: { gatewayId?: string; pluginAccountScope?: string }): ChatOwner {
  if (!host.gatewayId || !host.pluginAccountScope) throw Error('Reopen the original gateway.')
  return Object.freeze([host.gatewayId, host.pluginAccountScope] as const)
}
function address(key: string) {
  const split = key.indexOf('::')
  if (split <= 0) throw Error('Couldn’t open this chat.')
  // The empty suffix is the stable main conversation, not its rotating session id.
  return [key.slice(0, split), key.slice(split + 2)] as const
}
export const chatKey = (owner: ChatOwner, key: string) => JSON.stringify([...owner, ...address(key)])

// Two-level index. The current window's legacy selectors see just the active
// table, by reference. Never copy a transcript or fan out a subscription.
export type Books<T> = Record<string, Record<string, T>>
export function withThreads<T>(prior: Books<T>, owner: ChatOwner, table: Record<string, T>) {
  const scope = JSON.stringify(owner)
  const books = { ...prior, [scope]: table }
  return { books, threads: books[scope] }
}

const legacy = 'hq.draft:'
const prefix = 'hq.chat-draft.v1:'
// A released attachment restore reads the exact local key and treats an
// absent mirror as deletion. Never put an unmirrored allocation in its slot.
const localPrefix = 'hq.chat-draft.v2:'
const privateSlot = (primary: string) => localPrefix + primary.slice(prefix.length)
const partition = 'hq.chat-draft.partition.v1'
type Disk = Pick<Storage, 'getItem' | 'setItem' | 'removeItem' | 'length' | 'key'>
function keys(disk: Disk) {
  return Array.from({ length: disk.length }, (_, i) => disk.key(i) ?? '')
}
function text(value: string) {
  try { return typeof JSON.parse(value) === 'string' } catch { return false }
}
function verified(disk: Disk, key: string, value: string | null) {
  if (value === null) disk.removeItem(key)
  else disk.setItem(key, value)
  if (disk.getItem(key) !== value) throw Error('Couldn’t confirm that your draft was saved.')
}

// Keep the release alias for one downgrade window. The first local home
// adopts the released partition once. A later one uses only its own keys.
export class DraftStorage {
  private readonly binding?: string | null
  private readonly conflicts = new Set<string>()
  constructor(private disk: Disk, private owner: ChatOwner, remote: boolean, firstHome?: boolean, isolated = false) {
    if (isolated) return
    try {
      let raw = disk.getItem(partition)
      if (raw === null) {
        if (!remote && firstHome === false) return
        // Only a genuinely new binding has no previous mirror contract. Do
        // not treat an existing owner value as older than its release alias.
        for (const key of keys(disk)) {
          if (!key.startsWith(legacy)) continue
          try {
            const saved = disk.getItem(this.primary(key))
            if (saved !== null && saved !== disk.getItem(key)) this.conflicts.add(key)
          } catch { this.conflicts.add(key) }
        }
        raw = JSON.stringify({ owner, conflicts: [...this.conflicts] })
        try { verified(disk, partition, raw) } catch {
          // Web Storage may be completely full. Main's separate durable
          // binding (or a dedicated remote partition) still proves ownership.
          if (!remote && !firstHome) return
          if (disk.getItem(partition) !== null) return
          this.binding = null
          return
        }
      }
      const item = JSON.parse(raw)
      if (JSON.stringify(item.owner) !== JSON.stringify(owner)) return
      // The unreleased v1 prototype recorded unbound local aliases. A primary
      // written while they were excluded must still win over the old text.
      const conflicts = item.conflicts ?? item.orphaned
      if (!Array.isArray(conflicts)) return
      for (const key of conflicts) {
        if (typeof key !== 'string') return
        if (item.conflicts || disk.getItem(this.primary(key)) !== null) this.conflicts.add(key)
      }
      if (!item.conflicts) {
        const upgraded = JSON.stringify({ owner, conflicts: [...this.conflicts] })
        try { verified(disk, partition, upgraded); raw = upgraded } catch {
          // Do not create apparent conflicts on the next boot. Read old keys
          // in place until this prototype binding can be replaced.
          this.binding = raw
          return
        }
      }
      this.binding = raw
      // Snapshot before copying. Each valid release value remains the retry
      // source until verified; a bad key never blocks the following entries.
      for (const key of keys(disk)) {
        if (!key.startsWith(legacy) || this.conflicts.has(key)) continue
        try { this.getItem(key) } catch { /* Retry individually on access or restart. */ }
      }
    } catch { /* No trusted binding. Use only this owner's primary keys. */ }
  }
  private slot(profile: string, target: Target) {
    return 'hq.unsent.v2:' + JSON.stringify([...this.owner, profile, target])
  }
  // Additional allocations never compete for the released client's one slot.
  // They are addressed directly (including in a local tab or a sealed row).
  allocate(route: string) {
    const target = unsent(route)?.target ?? releasedTarget(route)
    if (!target) throw Error('Choose a valid draft.')
    const key = unsentKey(address(route)[0], target, crypto.randomUUID())
    verified(this.disk,this.extra(key),'1')
    return key
  }
  private extra(key: string) {
    return 'hq.allocation.v2:' + chatKey(this.owner,key)
  }
  owns(key: string) {
    const entry = unsent(key)
    return !!entry?.id && (this.disk.getItem(this.slot(entry.profile,entry.target)) === key ||
      this.disk.getItem(this.extra(key)) === '1')
  }
  resolve(route: string, create = true) {
    const entry = unsent(route)
    if (entry?.id) return route
    const target = entry?.target ?? releasedTarget(route)
    if (!target) return route
    const profile = address(route)[0]
    const slot = this.slot(profile, target)
    try {
      const existing = this.disk.getItem(slot)
      if (existing) {
        const parsed = unsent(existing)
        if (parsed?.id && parsed.profile === profile && this.slot(profile,parsed.target) === slot) return existing
        return route
      }
      if (!create) return route
      const key = unsentKey(profile,target,crypto.randomUUID())
      verified(this.disk, slot, key)
      return key
    } catch { return releaseRoute(route) ?? route } // quota: keep the original recoverable
  }
  retire(key: string) {
    const entry = unsent(key)
    if (!entry?.id) return
    const slot = this.slot(entry.profile, entry.target)
    if (this.disk.getItem(slot) === key) this.disk.removeItem(slot)
    else this.disk.removeItem(this.extra(key))
  }
  projection(key: string) {
    const route = releaseRoute(key)
    return route && this.resolve(route,false) === key ? route : key
  }
  private alias(key: string) {
    const tail = key.endsWith('::title') && key.includes('::draft-') ? '::title' : ''
    const route = key.slice(legacy.length, tail ? -tail.length : undefined)
    if (!unsent(route)) return key
    const alias = this.projection(route)
    return alias !== route ? legacy + alias + tail : undefined
  }
  private mirror(key: string) {
    return this.binding !== undefined && !this.conflicts.has(key) && this.disk.getItem(partition) === this.binding
  }
  private primary(key: string) {
    const title = key.endsWith('::title') && key.includes('::draft-')
    const route = key.slice(legacy.length, title ? -'::title'.length : undefined)
    return prefix + JSON.stringify([...this.owner, ...address(route), title ? 'title' : 'text'])
  }
  // Used by profile rename and deletion. Never enumerate another owner's drafts.
  keys() {
    const result = new Set<string>()
    for (const k of keys(this.disk)) {
      if (k.startsWith(legacy) && this.mirror(k)) result.add(k)
      const namespace = k.startsWith(localPrefix) ? localPrefix : prefix
      if (!k.startsWith(namespace)) continue
      try {
        const [gateway, account, profile, route, kind] = JSON.parse(k.slice(namespace.length))
        if (gateway !== this.owner[0] || account !== this.owner[1]) continue
        const alias = legacy + profile + '::' + route + (kind === 'title' ? '::title' : '')
        const primary = this.primary(alias)
        if (primary === k || privateSlot(primary) === k) result.add(alias)
      } catch { /* Ignore malformed keys; don't delete or guess. */ }
    }
    return [...result]
  }
  getItem(key: string) {
    if (!key.startsWith(legacy)) return this.disk.getItem(key)
    const primary = this.primary(key)
    const saved = this.disk.getItem(primary)
    if (saved?.startsWith('{')) {
      // A failure between the two commits is not a downgrade edit. The
      // verified intent wins even if storage is still full on this boot.
      const intent = JSON.parse(saved).pending
      if (intent === null || (typeof intent === 'string' && text(intent))) {
        try { this.write(key, intent) } catch { /* Retry on the next read. */ }
        return intent as string | null
      }
    }
    const alias = this.alias(key)
    if (!alias) {
      const slot = privateSlot(primary)
      const value = this.disk.getItem(slot)
      if (value !== null || saved === null) return value
      // Adopt the prototype copy only after verifying the replacement.
      try {
        verified(this.disk, slot, saved)
        this.disk.removeItem(primary)
      } catch { /* Keep the original on quota failure. */ }
      return saved
    }
    if (!this.mirror(alias)) {
      if (saved !== null || alias === key) return saved
      const prior = this.primary(alias)
      const old = this.disk.getItem(prior)
      if (old && text(old)) {
        try {
          verified(this.disk, primary, old)
          if (this.disk.getItem(prior) === old) this.disk.removeItem(prior)
        } catch { /* Retry without discarding the only copy. */ }
      }
      return old
    }
    const old = this.disk.getItem(alias)
    if (old === saved) return saved
    // A verified mirror differing on the next launch was edited by the
    // released client. Don't migrate malformed values or destroy the source.
    if (old !== null && !text(old)) return saved ?? old
    try { verified(this.disk, primary, old) } catch { /* The release still holds it. */ }
    return old
  }
  private write(key: string, value: string | null) {
    if (!key.startsWith(legacy)) return verified(this.disk, key, value)
    const primary = this.primary(key)
    const alias = this.alias(key)
    if (!alias) {
      const slot = privateSlot(primary)
      if (value !== null) verified(this.disk, slot, value)
      this.disk.removeItem(primary)
      if (value === null) verified(this.disk, slot, null)
      return
    }
    if (!this.mirror(alias)) {
      verified(this.disk, primary, value)
      if (alias !== key) this.disk.removeItem(this.primary(alias))
      return
    }
    key = alias
    // Commit the owner key before touching the downgrade mirror. If the
    // renderer dies mid-write the intent remains recoverable under that key.
    verified(this.disk, primary, JSON.stringify({ pending: value }))
    // Web Storage atomically replaces the downgrade copy or throws. Do not
    // rescan the release key on every keystroke (Sessions watches that path).
    if (value === null) this.disk.removeItem(key)
    else this.disk.setItem(key, value)
    verified(this.disk, primary, value)
  }
  setItem(key: string, value: string) { this.write(key, value) }
  removeItem(key: string) { this.write(key, null) }
}

type Host = Parameters<typeof ownerOf>[0] & { legacyChatPartition?: boolean; firstChatHome?: boolean }
// A shared origin can hold multiple owners. Only the actual window host
// can adopt a released Web Storage partition. Admission opens no transport.
export class DraftBooks {
  private entries = new Map<string,{owner: ChatOwner; drafts: DraftStorage}>()
  constructor(private disk: Disk) {}
  admit(host: Host, home = false) {
    const owner = ownerOf(host), id = JSON.stringify(owner)
    const old = this.entries.get(id)
    if (old) return old
    const drafts = new DraftStorage(this.disk,owner,home && host.legacyChatPartition === true,
      home ? host.firstChatHome : false, !home)
    const book = { owner, drafts }
    this.entries.set(id,book)
    return book
  }
  find(owner: ChatOwner) { return this.entries.get(JSON.stringify(owner))?.drafts }
}
let registry: DraftBooks | undefined
let home: ChatOwner | undefined
export const windowOwner = () => home
export function bindChats(host: Host) {
  registry ??= new DraftBooks(localStorage)
  const owner = registry.admit(host,!home).owner
  home ??= owner
  return owner
}
export function drafts(owner = home) {
  const storage = owner && registry?.find(owner)
  if (!storage) throw Error('Wait for this gateway to open.')
  return storage
}
// Never allocate a draft just to paint a list or inspect a shelf.
export function draftLookup(profile: string, owner = home) {
  const route = profile + '::draft-new'
  return owner ? drafts(owner).resolve(route,false) : route
}
export function localDraft(key: string, owner = home) {
  return owner ? drafts(owner).resolve(key) : key
}
export function draftRef(profile: string, key: string, owner = home) {
  const projection = owner ? drafts(owner).projection(key) : key
  return projection === key ? { profile, key } : { profile, key: projection, localKey: key }
}
