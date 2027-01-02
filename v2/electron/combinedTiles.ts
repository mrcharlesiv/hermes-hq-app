import { randomUUID } from 'node:crypto'
import { tileName, tilePage, tileSource, type Tile, type TileBoard } from '../src/shared/tiles'
import type { CombinedTileReply, CombinedTileRequest, TileSourceSnapshot } from '../src/shared/combinedPages'
import { CombinedPage, stalePage, type PageOwner } from './combinedPages'
import { ReadBudget } from './gatewaySourceBroker'

export type ListedTiles = Pick<TileBoard, 'pins' | 'pages' | 'ownerIds'>
export type TileOwner = PageOwner<ListedTiles> & {
  /** Visible Bots of this gateway, for a card's Bot name. */
  bots: () => { profile: string; name: string }[]
  /** Shows the tile in this gateway's own window, which decides whether it may be previewed. */
  open: (profile: string, tile: string) => void
  /** Shows Tiles in this gateway's own window. */
  add: () => void
}
type Ticket = { token: string; id: string; profile: string; source: string }
const kinds = ['file', 'image', 'link']
const text = (value: unknown, limit: number) => typeof value === 'string' ? value.slice(0, limit) : ''

/**
 * Other gateways' pinned tiles as inert cards. Only the gateway's saved pin list
 * is read. No tile file is read, approved, rendered or changed from here.
 */
export class CombinedTiles {
  private pages: CombinedPage<ListedTiles, TileOwner>
  constructor(budget = new ReadBudget(), deadlineMs = 8000) { this.pages = new CombinedPage('tiles', budget, deadlineMs) }

  /** One view per asking window. Its own gateway keeps its ordinary Tiles board and is not offered here. */
  view(sources: () => TileOwner[], own: string) {
    const tickets = new Map<string, Ticket>()
    const forget = (token: string) => { for (const [ticket, entry] of tickets) if (entry.token === token) tickets.delete(ticket) }
    const page = this.pages.view(() => sources().filter(source => source.id !== own), own, forget)
    const read = async (token: string): Promise<TileSourceSnapshot> => {
      const result = await page.read(token)
      if (result.state !== 'online') return result
      const before = [...tickets].filter(([, entry]) => entry.token === token)
      forget(token)
      const board = result.value, bots = new Map(result.owner.bots().map(bot => [bot.profile, bot.name]))
      const pins = Array.isArray(board?.pins) ? board.pins : [], pages = Array.isArray(board?.pages) ? board.pages : []
      const tiles = pins.flatMap((pin: Tile) => {
        // Only a visible Bot's tile, as the gateway's own Tiles page shows it.
        if (!pin || typeof pin.id !== 'string' || !pin.id || !kinds.includes(pin.kind) || !bots.has(pin.profile) ||
          (board.ownerIds && !board.ownerIds.includes(pin.profile))) return []
        const source = tileSource(pin)
        const same = before.find(([, entry]) => entry.id === pin.id && entry.source === source)
        const ticket = same?.[0] ?? randomUUID()
        tickets.set(ticket, same?.[1] ?? { token, id: pin.id, profile: pin.profile, source })
        // A link tile without a title is named by its address; show its host only.
        let name = text(tileName(pin), 200)
        if (pin.kind === 'link' && !pin.title && !pin.pageTitle && !pin.label) try { name = new URL(pin.value).hostname } catch { name = 'Web link' }
        const place = tilePage(pages, pin)
        return [{ ticket, name: name || 'Tile', kind: pin.kind, bot: bots.get(pin.profile)!,
          page: text(pages.find(row => row.id === place)?.name, 80) || 'Main' }]
      })
      return { state: 'online', tiles }
    }
    return {
      clear: page.clear,
      catalog: page.catalog,
      read,
      async request(q: CombinedTileRequest): Promise<CombinedTileReply> {
        switch (q?.action) {
          case 'sources': return { sources: page.catalog() }
          case 'read': return { snapshot: await read(q.token) }
          case 'open': {
            const entry = typeof q.ticket === 'string' ? tickets.get(q.ticket) : undefined
            if (!entry) throw Error(stalePage)
            page.fence(entry.token).owner.open(entry.profile, entry.id)
            return {}
          }
          case 'add': {
            if (typeof q.token !== 'string') throw Error(stalePage)
            const { owner } = page.fence(q.token)
            if (owner.status) throw Error(stalePage)
            owner.add()
            return {}
          }
        }
        throw Error(stalePage)
      },
    }
  }
}
