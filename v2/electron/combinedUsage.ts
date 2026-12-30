import type { ModelOptionsResult, UsageModel } from '../vendor/hermes/gateway-contract.generated'
import { ProfileUsage, usageRows, demandDeadline } from '../src/components/railUsage'
import { onDemand, providerLimits, type ProviderLimits } from '../src/shared/usageLimits'

export type UsageState = 'online' | 'offline' | 'sleeping' | 'locked' | 'closed' | 'unavailable'
export type UsageOwner = {
  id: string; name: string; incarnation: string; current: () => boolean
  primary: string; profiles: string[]; status?: Exclude<UsageState, 'online'>
  read?: (profile: string, demand: boolean, refresh?: boolean) => Promise<ModelOptionsResult>
  available?: (profile: string) => boolean
  bars?: (profile: string, refresh?: boolean) => Promise<UsageModel>
  statusRead?: (profile: string) => Promise<ProviderLimits[]>
}
export type UsageGateway = {
  key: string; id: string; name: string; profile: string; state: UsageState; groups: ProviderLimits[]; provider?: string
}

/** Explicit visits and existing usage events only. No timer, polling, connection or window creation. */
export class CombinedUsage {
  private next = 0
  private cache = new Map<string, { owner: string; entry: ProfileUsage }>()
  private flights = new Map<string, Promise<unknown>>()
  private catalogs = new Map<string, Promise<ModelOptionsResult>>()

  observe(owner: UsageOwner, profile: string, demand: boolean, fetch: () => Promise<ModelOptionsResult>) {
    const key = JSON.stringify([owner.id, owner.incarnation, profile, demand])
    const existing = this.catalogs.get(key)
    if (existing) return existing
    const work = Promise.resolve().then(fetch).then(async value => {
      // Keeping a copy for the shared list must never cost the window its own answer.
      await this.remember(owner, profile, value, demand).catch(() => {})
      return value
    }).finally(() => { if (this.catalogs.get(key) === work) this.catalogs.delete(key) })
    this.catalogs.set(key, work)
    return work
  }

  async remember(owner: UsageOwner, profile: string, value: ModelOptionsResult, demand: boolean) {
    if (!owner.current() || owner.status || !owner.profiles.includes(profile) || owner.available?.(profile) === false) return
    const key = JSON.stringify([owner.id, owner.incarnation, profile])
    let cached = this.cache.get(key)
    if (!cached) { cached = { owner: owner.incarnation, entry: new ProfileUsage(++this.next, profile) }; this.cache.set(key, cached) }
    const { entry } = cached
    if (demand) {
      if (entry.demand.snapshot().loading) return
      entry.demand.invalidate()
      await entry.demand.load(async () => usageRows(value), demandDeadline)
    } else {
      // A broker read already owns this slot; its caller will settle the same answer.
      if (entry.catalog.snapshot().loading) return
      entry.catalog.invalidate()
      await entry.catalog.load(async () => ({ provider: value.provider, providers: entry.recall(usageRows(value), Date.now()) }),
        (catalog, now) => entry.acceptCatalog(catalog, now))
    }
  }

  forget(id: string, profile?: string) {
    for (const key of this.catalogs.keys()) {
      const [gateway, , bot] = JSON.parse(key)
      if (gateway === id && (!profile || profile === bot)) this.catalogs.delete(key)
    }
    for (const [key, value] of this.cache) if (JSON.parse(key)[0] === id && (!profile || value.entry.profile === profile))
      this.cache.delete(key)
  }

  async read(owners: UsageOwner[], selected?: { id: string; profile: string }, refresh = false): Promise<UsageGateway[]> {
    const present = new Set(owners.map(owner => owner.id))
    for (const key of this.cache.keys()) if (!present.has(JSON.parse(key)[0])) this.cache.delete(key)
    return Promise.all(owners.map(async owner => {
      const profile = selected?.id === owner.id ? selected.profile : owner.primary
      // The opaque incarnation contains the owning window's signed-in account and connection generation.
      const key = JSON.stringify([owner.id, owner.incarnation, profile])
      const result: UsageGateway = { key: JSON.stringify([owner.id, owner.status ?? 'unavailable']), id: owner.id, name: owner.name, profile, state: 'online', groups: [] }
      if (owner.status || !owner.current() || (!owner.read && !owner.statusRead) || !owner.profiles.includes(profile) || owner.available?.(profile) === false) {
        this.forget(owner.id)
        return { ...result, state: owner.status ?? 'unavailable' }
      }
      for (const [old, value] of this.cache) if (JSON.parse(old)[0] === owner.id && value.owner !== owner.incarnation) this.cache.delete(old)
      let cached = this.cache.get(key)
      if (!cached) { cached = { owner: owner.incarnation, entry: new ProfileUsage(++this.next, profile) }; this.cache.set(key, cached) }
      const { entry } = cached
      // Only a process-local number leaves main; never the account identity or endpoint in the cache key.
      result.key = 'usage:' + entry.id
      // Queue by gateway, not account label or Bot: even different Bots never overlap reads.
      const previous = this.flights.get(owner.id) ?? Promise.resolve()
      const work = previous.catch(() => {}).then(async () => {
        if (!owner.current() || this.cache.get(key)?.entry !== entry) throw Error('unavailable')
        if (refresh) entry.refresh(true)
        if (owner.statusRead) {
          await entry.status.load(async () => ({ groups: await owner.statusRead!(profile), at: Date.now(), refreshing: false }))
          const status = entry.status.snapshot()
          if (status.error) throw Error('unavailable')
          return { ...result, groups: status.value?.groups ?? [] }
        }
        await entry.catalog.load(async () => {
          const value = await entry.readCatalog(() => owner.read!(profile, false, refresh))
          return { provider: value.provider, providers: entry.recall(usageRows(value), Date.now()) }
        }, (value, now) => entry.acceptCatalog(value, now))
        const catalog = entry.catalog.snapshot()
        if (catalog.error) throw Error('unavailable')
        const rows = catalog.value?.providers ?? []
        if (rows.some(onDemand)) await entry.demand.load(async () => usageRows(await owner.read!(profile, true, refresh)), demandDeadline)
        // The same optional balance source as the existing allowance reader.
        if (owner.bars && rows.some(row => row.slug === 'nous' || row.slug === 'nous-portal'))
          await entry.bars.load(() => owner.bars!(profile, refresh))
        const groups = providerLimits({ providers: rows, current: catalog.value?.provider ?? '',
          demand: entry.demand.snapshot().value, bars: entry.bars.snapshot().value, now: Date.now() })
        return { ...result, provider: catalog.value?.provider ?? undefined, groups }
      })
      this.flights.set(owner.id, work)
      try {
        const value = await work
        return owner.current() && owner.available?.(profile) !== false && this.cache.get(key)?.entry === entry ? value : { ...result, state: 'unavailable' as const }
      } catch { return { ...result, state: 'unavailable' as const } }
      finally { if (this.flights.get(owner.id) === work) this.flights.delete(owner.id) }
    }))
  }
}
