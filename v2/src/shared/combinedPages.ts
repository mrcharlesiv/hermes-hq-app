// Work pages in a window showing All Gateways. Main keeps every gateway behind
// an opaque token; `id` only labels rows and local notes and is never read back.
export type PageSourceRow = { token: string; id: string; name: string; own: boolean; remote: boolean }
export type PageSourceStatus = 'offline' | 'closed' | 'sleeping' | 'unsupported' | 'unavailable' | 'busy' | 'slow'

// Projects: another gateway's projects are listed for reading. Opening one goes
// to that gateway's own window, which keeps its chats, favorites and review.
export type OfferedProject = { ticket: string; name: string; description?: string; bots: string[] }
export type ProjectSourceSnapshot =
  | { state: 'online'; projects: OfferedProject[]; failed: string[] }
  | { state: PageSourceStatus; projects?: never }
export type CombinedProjectRequest =
  | { action: 'close' | 'sources' }
  | { action: 'read'; token: string; refresh?: boolean }
  | { action: 'open'; ticket: string }
export type CombinedProjectReply = { sources?: PageSourceRow[]; snapshot?: ProjectSourceSnapshot }

// Tiles: another gateway's pinned tiles are listed as cards with no content.
// A tile's file, preview approval, edits, updates and versions stay in its own
// gateway's window; nothing here reads a tile's file or renders its HTML.
export type OfferedTile = { ticket: string; name: string; kind: 'file' | 'image' | 'link'; bot: string; page: string }
export type TileSourceSnapshot =
  | { state: 'online'; tiles: OfferedTile[] }
  | { state: PageSourceStatus; tiles?: never }
export type CombinedTileRequest =
  | { action: 'close' | 'sources' }
  | { action: 'read'; token: string }
  /** Show the tile in its own gateway's window. */
  | { action: 'open'; ticket: string }
  /** Show Tiles in that gateway's window, where a new tile is made. */
  | { action: 'add'; token: string }
export type CombinedTileReply = { sources?: PageSourceRow[]; snapshot?: TileSourceSnapshot }
export type CombinedUsageRequest = { selected?: { id: string; profile: string }; refresh?: boolean }
export type CombinedUsageReply = { gateways: import('../../electron/combinedUsage').UsageGateway[] }
export type CombinedPageOps = {
  combinedUsage: [CombinedUsageRequest, CombinedUsageReply]
  combinedFavorites: [import('./combinedFavorites').CombinedFavoriteRequest, import('./combinedFavorites').CombinedFavoriteReply]
  combinedProjects: [CombinedProjectRequest, CombinedProjectReply]
  combinedTiles: [CombinedTileRequest, CombinedTileReply]
}
export const projectSourceStatus: Record<PageSourceStatus, string> = {
  offline: 'Offline',
  closed: 'Window closed · Open this gateway to list its projects',
  sleeping: 'Sleeping',
  unsupported: 'Projects are not supported on this gateway',
  unavailable: 'Gateway unavailable · Refresh projects',
  busy: 'Waiting for other gateways',
  slow: 'Taking longer than expected',
}
export const tileSourceStatus: Record<PageSourceStatus, string> = {
  offline: 'Offline',
  closed: 'Window closed · Open this gateway to list its tiles',
  sleeping: 'Sleeping',
  unsupported: 'Tiles for this gateway open in its own window',
  unavailable: 'Gateway unavailable · Refresh tiles',
  busy: 'Waiting for other gateways',
  slow: 'Taking longer than expected',
}
