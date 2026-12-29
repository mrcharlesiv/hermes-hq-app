import { randomUUID } from 'node:crypto'
import type { CombinedFavoriteReply, CombinedFavoriteRequest, FavoriteSourceSnapshot, ListedFavorites } from '../src/shared/combinedFavorites'
import { CombinedPage, stalePage, type PageOwner } from './combinedPages'
import { ReadBudget } from './gatewaySourceBroker'

export type FavoriteOwner = PageOwner<ListedFavorites> & {
  /** Visible Bots of this gateway. */
  bots: () => { profile: string; name: string }[]
  /** Shows Favorites in this gateway's own window, on one of its pages. Runs nothing. */
  open: (page: string) => void
}
const text = (value: unknown, limit: number) => typeof value === 'string' ? value.slice(0, limit) : ''

/** Other gateways' favorites as names. They are run and edited in their own windows. */
export class CombinedFavorites {
  private pages: CombinedPage<ListedFavorites, FavoriteOwner>
  constructor(budget = new ReadBudget(), deadlineMs = 8000) { this.pages = new CombinedPage('favorites', budget, deadlineMs) }

  /** One view per asking window. Its own gateway is offered too, so it can be named and chosen. */
  view(sources: () => FavoriteOwner[], own: string) {
    const tickets = new Map<string, { token: string; page: string }>()
    const forget = (token: string) => { for (const [ticket, entry] of tickets) if (entry.token === token) tickets.delete(ticket) }
    const page = this.pages.view(sources, own, forget)
    const read = async (token: string): Promise<FavoriteSourceSnapshot> => {
      const result = await page.read(token)
      if (result.state !== 'online') return result
      forget(token)
      const list = result.value
      if (!Array.isArray(list?.items) || !Array.isArray(list.pages)) return { state: 'unavailable' }
      const bots = new Map(result.owner.bots().map(bot => [bot.profile, bot.name]))
      const items = list.items.slice(0, 200).map(item => {
        const ticket = randomUUID()
        tickets.set(ticket, { token, page: text(item.page, 200) })
        const bot = text(item.bot, 200)
        return { ticket, name: text(item.name, 200), type: text(item.type, 80), ...(bot && { bot: bots.get(bot) ?? '@' + bot }),
          page: text(list.pages.find(row => row.id === item.page)?.name, 80), ...(item.elsewhere === true && { elsewhere: true }) }
      })
      return { state: 'online', items, handles: [...bots.keys()] }
    }
    return {
      clear: page.clear,
      catalog: page.catalog,
      read,
      async request(q: CombinedFavoriteRequest): Promise<CombinedFavoriteReply> {
        switch (q?.action) {
          case 'sources': return { sources: page.catalog() }
          case 'read': return { snapshot: await read(q.token) }
          case 'open': {
            const entry = typeof q.ticket === 'string' ? tickets.get(q.ticket) : undefined
            if (!entry) throw Error(stalePage)
            page.fence(entry.token).owner.open(entry.page)
            return {}
          }
          case 'add': {
            if (typeof q.token !== 'string') throw Error(stalePage)
            const { owner } = page.fence(q.token)
            if (owner.status) throw Error(stalePage)
            owner.open('')
            return {}
          }
        }
        throw Error(stalePage)
      },
    }
  }
}
