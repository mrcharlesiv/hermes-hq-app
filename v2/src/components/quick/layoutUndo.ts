import { pageNameOf } from '../../shared/favoriteBoard'
import { uiText } from '../../shared/localization'
import {
  quickPageOf,
  readQuickBoard,
  type QuickAction,
  type QuickBoard,
  type QuickPage,
} from '../../shared/quickActions'

export const lastUndoKey = 'hq.quickActions.lastUndo'

export type LayoutScope = {
  pageId: string
  pageName: string
  totalOnPage: number
  replaceableIds: string[]
  visibleReplaceable: number
  hiddenReplaceable: number
  visibleOnPageCount: number
  otherGatewayCount: number
  otherGatewayNames: string[]
  gatewayOnly: boolean
  searching: boolean
  visibleOtherPages: string[]
}

export type UndoRemoved = {
  action: QuickAction
  at: number
}

export type UndoRecord = {
  kind: 'layout' | 'remove'
  text: string
  pageId: string
  pageName: string
  gatewayId?: string
  added: QuickAction[]
  removed: UndoRemoved[]
}

export type UndoOutcome = {
  board: QuickBoard
  removedAdditions: QuickAction[]
  keptEdits: QuickAction[]
  restoredOriginals: QuickAction[]
  notice: string
}

function fill(template: string, ...values: string[]): string {
  return values.reduce((out, value, index) => out.replace(`%${index + 1}$@`, () => value), template)
}

function cloneAction(action: QuickAction): QuickAction {
  return JSON.parse(JSON.stringify(action)) as QuickAction
}

function normalizeValue(value: unknown, root = false): unknown {
  if (Array.isArray(value)) return value.map((item) => normalizeValue(item))
  if (value && typeof value === 'object') {
    const out: Record<string, unknown> = {}
    for (const key of Object.keys(value as Record<string, unknown>).sort()) {
      const entry = (value as Record<string, unknown>)[key]
      if (entry === undefined) continue
      // Home stores pageId either omitted or as 'main'; treat both as identical.
      if (root && key === 'pageId' && entry === 'main') continue
      out[key] = normalizeValue(entry)
    }
    return out
  }
  return value
}

export function canonicalAction(action: QuickAction): string {
  return JSON.stringify(normalizeValue(action, true))
}

export function sameAction(left: QuickAction, right: QuickAction): boolean {
  return canonicalAction(left) === canonicalAction(right)
}

export function describeLayoutScope({
  board,
  page,
  visibleRows,
  gatewayOnly,
  searching,
  isOtherGateway,
}: {
  board: QuickBoard
  page: QuickPage
  visibleRows: QuickAction[]
  gatewayOnly: boolean
  searching: boolean
  isOtherGateway: (a: QuickAction) => boolean
}): LayoutScope {
  const pageTiles = board.tiles.filter((a) => quickPageOf(board, a) === page.id)
  const otherGateway: QuickAction[] = []
  const replaceable: QuickAction[] = []
  for (const tile of pageTiles) {
    if (isOtherGateway(tile)) otherGateway.push(tile)
    else replaceable.push(tile)
  }
  const visibleIds = new Set(visibleRows.map((a) => a.id))
  const visibleReplaceable = replaceable.filter((a) => visibleIds.has(a.id)).length
  const visibleOnPageCount = visibleRows.filter((a) => quickPageOf(board, a) === page.id).length
  const visibleOtherPages: string[] = []
  if (searching) {
    const seen = new Set<string>()
    for (const row of visibleRows) {
      if (quickPageOf(board, row) === page.id) continue
      const name = pageNameOf(board, row)
      if (name && !seen.has(name)) {
        seen.add(name)
        visibleOtherPages.push(name)
      }
    }
  }
  return {
    pageId: page.id,
    pageName: page.name,
    totalOnPage: pageTiles.length,
    replaceableIds: replaceable.map((a) => a.id),
    visibleReplaceable,
    hiddenReplaceable: replaceable.length - visibleReplaceable,
    visibleOnPageCount,
    otherGatewayCount: otherGateway.length,
    otherGatewayNames: otherGateway.map((a) => a.name),
    gatewayOnly,
    searching,
    visibleOtherPages,
  }
}

export function layoutScopeCopy(scope: LayoutScope) {
  const replaceCount = scope.replaceableIds.length
  const addLabel = uiText('Add to %@').replace('%@', () => scope.pageName)
  const addDetail =
    scope.totalOnPage === 1
      ? uiText('Keep 1 existing card on %@.').replace('%@', () => scope.pageName)
      : scope.totalOnPage > 1
        ? fill(uiText('Keep all %1$@ existing cards on %2$@.'), String(scope.totalOnPage), scope.pageName)
        : uiText('Adds cards to %@.').replace('%@', () => scope.pageName)
  const replaceLabel =
    replaceCount === 1
      ? uiText('Replace 1 card on %@').replace('%@', () => scope.pageName)
      : fill(uiText('Replace %1$@ cards on %2$@'), String(replaceCount), scope.pageName)

  const otherNote =
    scope.otherGatewayCount > 0
      ? scope.gatewayOnly
        ? scope.otherGatewayCount === 1
          ? uiText('Keeps 1 hidden card from other gateways.')
          : uiText('Keeps %@ hidden cards from other gateways.').replace('%@', String(scope.otherGatewayCount))
        : scope.otherGatewayCount === 1
          ? uiText('Keeps 1 card from other gateways.')
          : uiText('Keeps %@ cards from other gateways.').replace('%@', String(scope.otherGatewayCount))
      : ''

  const replaceParts: string[] = []
  if (scope.hiddenReplaceable > 0) {
    replaceParts.push(
      fill(
        uiText('%1$@ visible, %2$@ hidden on %3$@.'),
        String(scope.visibleReplaceable),
        String(scope.hiddenReplaceable),
        scope.pageName,
      ),
    )
  } else if (!otherNote) {
    replaceParts.push(
      scope.visibleReplaceable === 1
        ? uiText('Replaces 1 visible card on %@.').replace('%@', () => scope.pageName)
        : fill(uiText('Replaces %1$@ visible cards on %2$@.'), String(scope.visibleReplaceable), scope.pageName),
    )
  }
  if (otherNote) replaceParts.push(otherNote)
  const replaceDetail = replaceParts.join(' ')

  let searchNote = ''
  if (scope.searching && scope.visibleOtherPages.length > 0) {
    const others = scope.visibleOtherPages.join(', ')
    searchNote =
      scope.visibleOnPageCount === 0
        ? fill(
            uiText('Applies to %1$@. Your search only shows cards from %2$@, which stay where they are.'),
            scope.pageName,
            others,
          )
        : fill(
            uiText('Applies to %1$@. Your search also shows cards from %2$@, which stay where they are.'),
            scope.pageName,
            others,
          )
  } else if (scope.searching) {
    searchNote = uiText('Applies to %@. Cards hidden by your search still count below.').replace(
      '%@',
      () => scope.pageName,
    )
  }

  const emptyReplaceNote = [
    uiText('Adds cards to %@.').replace('%@', () => scope.pageName),
    otherNote,
  ]
    .filter(Boolean)
    .join(' ')

  return {
    modeLegend: uiText('How to apply to %@').replace('%@', () => scope.pageName),
    addLabel,
    addDetail,
    replaceLabel,
    replaceDetail,
    searchNote,
    emptyReplaceNote,
  }
}

export function planLayoutApply({
  board,
  page,
  cards,
  replace,
  replaceableIds,
  layoutTitle,
  gatewayId,
}: {
  board: QuickBoard
  page: QuickPage
  cards: QuickAction[]
  replace: boolean
  replaceableIds: string[]
  layoutTitle: string
  gatewayId?: string
}): { board: QuickBoard; undo: UndoRecord } {
  const allowed = replace ? new Set(replaceableIds) : new Set<string>()
  const removed: UndoRemoved[] = replace
    ? board.tiles.flatMap((action, at) =>
        quickPageOf(board, action) === page.id && allowed.has(action.id)
          ? [{ action: cloneAction(action), at }]
          : [],
      )
    : []
  const gone = new Set(removed.map(({ action }) => action.id))
  const added = cards.map(cloneAction)
  const text =
    removed.length === 1
      ? fill(uiText('Replaced 1 card on %1$@ with %2$@'), page.name, layoutTitle)
      : removed.length > 1
        ? fill(uiText('Replaced %1$@ cards on %2$@ with %3$@'), String(removed.length), page.name, layoutTitle)
        : fill(uiText('Added %1$@ to %2$@'), layoutTitle, page.name)
  return {
    board: {
      ...board,
      tiles: [...board.tiles.filter((tile) => !gone.has(tile.id)), ...added],
    },
    undo: {
      kind: 'layout',
      text,
      pageId: page.id,
      pageName: page.name,
      gatewayId,
      added: added.map(cloneAction),
      removed,
    },
  }
}

export function planRemoveAction({
  board,
  page,
  action,
  gatewayId,
}: {
  board: QuickBoard
  page: QuickPage
  action: QuickAction
  gatewayId?: string
}): { board: QuickBoard; undo: UndoRecord } {
  const at = board.tiles.findIndex((tile) => tile.id === action.id)
  return {
    board: {
      ...board,
      tiles: board.tiles.filter((tile) => tile.id !== action.id),
    },
    undo: {
      kind: 'remove',
      text: uiText('Removed %@').replace('%@', () => action.name),
      pageId: page.id,
      pageName: page.name,
      gatewayId,
      added: [],
      removed: at >= 0 ? [{ action: cloneAction(action), at }] : [],
    },
  }
}

export function applyUndo(board: QuickBoard, record: UndoRecord): UndoOutcome {
  const addedById = new Map(record.added.map((action) => [action.id, action]))
  const tiles: QuickAction[] = []
  const removedAdditions: QuickAction[] = []
  const keptEdits: QuickAction[] = []

  for (const tile of board.tiles) {
    const snapshot = addedById.get(tile.id)
    if (!snapshot) {
      tiles.push(tile)
    } else if (sameAction(tile, snapshot)) {
      removedAdditions.push(tile)
    } else {
      tiles.push(tile)
      keptEdits.push(tile)
    }
  }

  const restoredOriginals: QuickAction[] = []
  const orderedRemoved = [...record.removed].sort((a, b) => a.at - b.at)
  for (const { action, at } of orderedRemoved) {
    if (tiles.some((tile) => tile.id === action.id)) continue
    const index = Math.min(Math.max(0, at), tiles.length)
    tiles.splice(index, 0, cloneAction(action))
    restoredOriginals.push(action)
  }

  const nextBoard: QuickBoard = { ...board, tiles }
  let notice = ''
  if (keptEdits.length > 0) {
    const labels = keptEdits.map((action) =>
      quickPageOf(nextBoard, action) !== record.pageId
        ? `${action.name} (${pageNameOf(nextBoard, action)})`
        : action.name,
    )
    if (labels.length === 1) {
      notice = uiText('Kept your edited action: %@.').replace('%@', () => labels[0])
    } else {
      const shown =
        labels.length <= 3
          ? labels.join(', ')
          : fill(uiText('%1$@ and %2$@ more'), labels.slice(0, 3).join(', '), String(labels.length - 3))
      notice = fill(uiText('Kept %1$@ edited actions: %2$@.'), String(labels.length), shown)
    }
  }

  return {
    board: nextBoard,
    removedAdditions,
    keptEdits,
    restoredOriginals,
    notice,
  }
}

export function undoRelevant(board: QuickBoard, record: UndoRecord, gatewayId?: string): boolean {
  if (record.gatewayId !== gatewayId || !board.pages.some((page) => page.id === record.pageId)) return false
  const presentIds = new Set(board.tiles.map((tile) => tile.id))
  if (record.added.some((action) => presentIds.has(action.id))) return true
  if (record.removed.some(({ action }) => !presentIds.has(action.id))) return true
  return false
}

function parseAction(raw: unknown): QuickAction | undefined {
  const checked = readQuickBoard({ tiles: [raw], pages: [] }).tiles[0]
  return checked && !checked.unreadable ? checked : undefined
}

// Removed cards can contain private instructions. Keep the last operation
// through a reload in this window only, never in another window or launch.
export function readPersistedUndo(
  storage: Pick<Storage, 'getItem'> | undefined = typeof sessionStorage === 'undefined' ? undefined : sessionStorage,
  key = lastUndoKey,
): UndoRecord | undefined {
  if (!storage) return undefined
  try {
    const raw = storage.getItem(key)
    if (!raw) return undefined
    const parsed = JSON.parse(raw) as Record<string, unknown>
    if (!parsed || typeof parsed !== 'object') return undefined
    if (parsed.kind !== 'layout' && parsed.kind !== 'remove') return undefined
    if (typeof parsed.text !== 'string' || !parsed.text) return undefined
    if (typeof parsed.pageId !== 'string' || typeof parsed.pageName !== 'string') return undefined
    if (parsed.gatewayId !== undefined && typeof parsed.gatewayId !== 'string') return undefined
    if (!Array.isArray(parsed.added) || !Array.isArray(parsed.removed)) return undefined

    const added: QuickAction[] = []
    for (const item of parsed.added) {
      const action = parseAction(item)
      if (!action) return undefined
      added.push(action)
    }
    const removed: UndoRemoved[] = []
    for (const entry of parsed.removed) {
      if (!entry || typeof entry !== 'object') return undefined
      const row = entry as Record<string, unknown>
      if (typeof row.at !== 'number' || !Number.isInteger(row.at) || row.at < 0) return undefined
      const action = parseAction(row.action)
      if (!action) return undefined
      removed.push({ action, at: row.at })
    }
    return {
      kind: parsed.kind,
      text: parsed.text,
      pageId: parsed.pageId,
      pageName: parsed.pageName,
      gatewayId: parsed.gatewayId,
      added,
      removed,
    }
  } catch {
    return undefined
  }
}

export function writePersistedUndo(
  record: UndoRecord | undefined,
  storage: Pick<Storage, 'setItem' | 'removeItem'> | undefined = typeof sessionStorage === 'undefined'
    ? undefined
    : sessionStorage,
  key = lastUndoKey,
): void {
  if (!storage) return
  try {
    if (record) storage.setItem(key, JSON.stringify(record))
    else storage.removeItem(key)
  } catch {
    // Undo still works in memory for the open page if local storage is unavailable.
  }
}
