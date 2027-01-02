import { quickPageOf, tag, type QuickAction, type QuickBoard } from './quickActions'
import type { PageSourceRow, PageSourceStatus } from './combinedPages'

// Favorites in a window showing All Gateways. Each gateway keeps its own board
// and synced document. Another gateway's board is listed by name only and is
// used and edited in its own window: nothing of it is copied into this one.
export type ListedFavorite = { name: string; type: string; bot?: string; page: string; elsewhere?: boolean }
export type ListedFavorites = { pages: { id: string; name: string }[]; items: ListedFavorite[] }

/** What a gateway's own window says about its board. No message, address, path or gateway identity. */
export function listFavorites(board: QuickBoard, gateway?: string, native?: string): ListedFavorites {
  return { pages: board.pages.map(({ id, name }) => ({ id, name })),
    items: board.tiles.filter(item => item.kind !== 'section').map(item => ({ name: item.name, type: tag(item),
      ...(item.bot && { bot: item.bot }), page: quickPageOf(board, item),
      ...(item.gatewayId && item.gatewayId !== gateway && item.gatewayId !== native && { elsewhere: true }) })) }
}

/**
 * An entry saved without a gateway. It may act on this window's gateway without
 * asking only when no other gateway could be meant. `others` holds the Bot
 * handles of every other gateway, or none for one that has not been listed.
 */
export function ambiguousFavorite(action: QuickAction, others: { handles?: string[] }[] | undefined) {
  if (action.gatewayId || action.kind === 'section' || action.kind === 'link') return false
  if (!others) return true
  if (!others.length) return false
  const named = [action, ...action.steps ?? []].flatMap(step => step.bot || step.job?.split('|')[0] || [])
  return !named.length || others.some(other => !other.handles || named.some(bot => other.handles!.includes(bot)))
}

export type OfferedFavorite = { ticket: string; name: string; type: string; bot?: string; page: string; elsewhere?: boolean }
export type FavoriteSourceSnapshot =
  | { state: 'online'; items: OfferedFavorite[]; handles: string[] }
  | { state: PageSourceStatus; items?: never; handles?: never }
export type CombinedFavoriteRequest =
  | { action: 'close' | 'sources' }
  | { action: 'read'; token: string }
  /** Show the favorite's page in its own gateway's window. Nothing is run. */
  | { action: 'open'; ticket: string }
  /** Show Favorites in that gateway's window, where an action is added. */
  | { action: 'add'; token: string }
export type CombinedFavoriteReply = { sources?: PageSourceRow[]; snapshot?: FavoriteSourceSnapshot }
export const favoriteSourceStatus: Record<PageSourceStatus, string> = {
  offline: 'Offline',
  closed: 'Window closed · Open this gateway to list its favorites',
  sleeping: 'Sleeping',
  unsupported: 'Favorites for this gateway open in its own window',
  unavailable: 'Gateway unavailable · Refresh favorites',
  busy: 'Waiting for other gateways',
  slow: 'Taking longer than expected',
}
