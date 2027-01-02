import { randomUUID } from 'node:crypto'
import { taskSourceNames } from '../src/shared/combinedTasks'
import type { PageSourceRow, PageSourceStatus } from '../src/shared/combinedPages'
import { ReadBudget } from './gatewaySourceBroker'
import { OwnerReads } from './ownerReads'

// One gateway's page as its own open window can read it. Main builds this from
// the owning window; nothing here is chosen by a renderer.
export type PageOwner<T> = {
  id: string
  name: string
  incarnation: string
  status?: Extract<PageSourceStatus, 'offline' | 'closed' | 'sleeping' | 'unsupported'>
  current: () => boolean
  /** Profiles this owner may read right now. */
  profiles: () => string[]
  read: (current: () => boolean, refresh?: boolean) => Promise<T>
}
export const stalePage = 'This gateway changed. Refresh and try again.'
const slow = 'slow'

/** Offers, one budgeted read per gateway, and a fence for whatever a page adds on top. */
export class CombinedPage<T, O extends PageOwner<T> = PageOwner<T>> {
  constructor(private operation: string, private budget = new ReadBudget(), private deadlineMs = 8000) {}

  view(sources: () => O[], own: string, forget: (token: string) => void = () => {}) {
    const offers = new Map<string, { owner: O }>()
    // `generation` renews with every catalog; `lifetime` only when the view ends.
    let generation = 0, lifetime = 0
    const live = (offer: { owner: O }) => offer.owner.current() && sources().some(source =>
      source.id === offer.owner.id && source.incarnation === offer.owner.incarnation && source.current())
    const makeReader = (refresh: boolean) => new OwnerReads<T>(id => {
      const owner = sources().find(source => source.id === id)
      if (!owner || owner.status || !owner.current()) return
      const allowed = owner.profiles()
      return { id, incarnation: owner.incarnation, permits: profile => allowed.includes(profile),
        read: current => owner.read(current, refresh) }
    }, this.budget, refresh ? this.operation + ':refresh' : this.operation)
    // Do not satisfy a manual refresh with a pre-click read. Both share the same budget.
    const reader = makeReader(false), refresher = makeReader(true)
    // A display deadline never releases the transport permit or its flight.
    const bounded = async <V>(work: Promise<V>) => {
      let timer: ReturnType<typeof setTimeout> | undefined
      try {
        return await Promise.race([work,
          new Promise<never>((_, reject) => { timer = setTimeout(() => reject(Error(slow)), this.deadlineMs) })])
      } finally { clearTimeout(timer) }
    }
    return {
      clear: () => { lifetime++; generation++; for (const token of offers.keys()) forget(token); offers.clear() },
      catalog: (): PageSourceRow[] => {
        generation++
        const previous = new Map(offers)
        offers.clear()
        const rows = sources()
        const names = taskSourceNames(rows)
        const result = rows.map(owner => {
          // The same sign-in keeps its offer, so a request in flight survives a list refresh.
          const retained = [...previous].find(([, offer]) => offer.owner.id === owner.id &&
            offer.owner.incarnation === owner.incarnation)
          const token = retained?.[0] ?? randomUUID()
          offers.set(token, retained?.[1] ?? { owner })
          return { token, id: owner.id, name: names.get(owner.id)!, own: owner.id === own, remote: !!owner.id }
        })
        for (const token of previous.keys()) if (!offers.has(token)) forget(token)
        return result
      },
      /** The same view and the same signed-in owner, to be checked again after every await. */
      fence: (token: string) => {
        const offer = offers.get(token), life = lifetime
        if (!offer || !live(offer)) throw Error(stalePage)
        return { owner: offer.owner, check: () => {
          if (life !== lifetime || offers.get(token) !== offer || !live(offer)) throw Error(stalePage)
        } }
      },
      read: async (token: string, refresh = false): Promise<{ state: 'online'; value: T; owner: O } | { state: PageSourceStatus }> => {
        const offer = offers.get(token), tick = generation, life = lifetime
        if (!offer) throw Error(stalePage)
        const { owner } = offer
        const kept = () => life === lifetime && offers.get(token) === offer
        if (owner.status || !live(offer)) { forget(token); return { state: owner.status ?? 'unavailable' } }
        try {
          const { value, current } = await bounded((refresh ? refresher : reader).read(owner.id, owner.profiles(),
            () => life === lifetime && tick === generation && offers.get(token) === offer && live(offer)))
          if (!kept() || !current() || !live(offer)) { if (kept()) forget(token); return { state: 'unavailable' } }
          return { state: 'online', value, owner }
        } catch (error) {
          if (kept()) forget(token)
          if (!kept() || !live(offer)) return { state: 'unavailable' }
          const text = error instanceof Error ? error.message : ''
          return { state: text === slow ? 'slow' : text.startsWith('Gateway reads are busy') ? 'busy' :
            text.startsWith('This gateway changed') ? 'unavailable' : 'offline' }
        }
      },
    }
  }
}
