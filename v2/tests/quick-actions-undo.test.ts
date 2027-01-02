import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import {
  applyUndo,
  describeLayoutScope,
  lastUndoKey,
  layoutScopeCopy,
  planLayoutApply,
  planRemoveAction,
  readPersistedUndo,
  undoRelevant,
  writePersistedUndo,
} from '../src/components/quick/layoutUndo'
import { fromOtherGateway, searchFavorites } from '../src/shared/favoriteBoard'
import { layoutCards } from '../src/shared/favoriteLayouts'
import {
  createAction,
  duplicateAction,
  moveToPage,
  quickRows,
  type QuickAction,
  type QuickBoard,
} from '../src/shared/quickActions'

const pages = [
  { id: 'main', name: 'Home' },
  { id: 'proof', name: 'Proofs' },
]

function makeBoard(tiles: QuickAction[]): QuickBoard {
  return { pages, tiles }
}

function memoryStorage() {
  const map = new Map<string, string>()
  return {
    getItem: (key: string) => map.get(key) ?? null,
    setItem: (key: string, value: string) => {
      map.set(key, value)
    },
    removeItem: (key: string) => {
      map.delete(key)
    },
  }
}

test('R07: layout Undo removes only unchanged additions, preserves edited/moved/duplicated/synced cards and reports kept edits', () => {
  const originalProof = { ...createAction('search', 'proof', 'jasper', 'orig-proof'), name: 'Original search' }
  const homeCard = { ...createAction('search', 'main', 'jasper', 'orig-home'), name: 'Already home' }
  const initial = makeBoard([originalProof, homeCard])
  const cards = layoutCards('voiceFirst', {
    page: 'proof',
    bot: { id: 'jasper', name: 'Jasper' },
    gatewayId: 'gw-local',
  })

  const applied = planLayoutApply({
    board: initial,
    page: pages[1],
    cards,
    replace: true,
    replaceableIds: [originalProof.id],
    layoutTitle: 'Voice & Capture',
    gatewayId: 'gw-local',
  })
  assert.equal(applied.undo.text, 'Replaced 1 card on Proofs with Voice & Capture')
  assert.equal(applied.undo.added.length, cards.length)

  // Edit Quick Ask: rename, enter starter text and move to Home.
  const quickAsk = applied.board.tiles.find((t) => t.kind === 'quick-ask')!
  let editedBoard: QuickBoard = {
    ...applied.board,
    tiles: applied.board.tiles.map((t) =>
      t.id === quickAsk.id ? { ...t, name: 'My saved workflow', message: 'Check proofs', pageId: 'main' } : t,
    ),
  }
  // Also simulate a card edited via moveToPage (which strips pageId for Home) and a duplicated generated card.
  const memo = editedBoard.tiles.find((t) => t.kind === 'memo')!
  editedBoard = duplicateAction(editedBoard, memo.id, 'memo-copy')
  const talk = editedBoard.tiles.find((t) => t.kind === 'talk')!
  editedBoard = moveToPage(editedBoard, talk.id, 'main')

  const undone = applyUndo(editedBoard, applied.undo)
  const namesAndPages = undone.board.tiles.map((t) => [t.name, t.pageId ?? 'main'])
  assert.deepEqual(namesAndPages, [
    ['Original search', 'proof'],
    ['Already home', 'main'],
    ['Voice Memo Copy', 'proof'],
    ['Talk', 'main'],
    ['My saved workflow', 'main'],
  ])
  const preservedWorkflow = undone.board.tiles.find((t) => t.id === quickAsk.id)
  assert.equal(preservedWorkflow?.message, 'Check proofs')
  assert.equal(undone.keptEdits.length, 2)
  assert.equal(undone.restoredOriginals.length, 1)
  assert.match(undone.notice, /Kept 2 edited actions: Talk \(Home\), My saved workflow \(Home\)\./)

  // Single-card deletion uses its own Undo and restores without disturbing other cards.
  const removed = planRemoveAction({
    board: undone.board,
    page: pages[1],
    action: undone.board.tiles[0],
    gatewayId: 'gw-local',
  })
  assert.equal(removed.undo.text, 'Removed Original search')
  const restored = applyUndo(removed.board, removed.undo)
  assert.deepEqual(
    restored.board.tiles.map((t) => t.id),
    undone.board.tiles.map((t) => t.id),
  )
  assert.equal(restored.notice, '')
})

test('R08: Starter Layouts scope names the destination page, counts hidden/visible cards and warns about cross-page search results', () => {
  const proofCard = { ...createAction('search', 'proof', 'jasper', 'p1'), name: 'Proofs search' }
  const homeCard = { ...createAction('search', 'main', 'jasper', 'h1'), name: 'Cobalt' }
  const board = makeBoard([proofCard, homeCard])
  const visibleRows = searchFavorites(board, 'Cobalt')

  const scope = describeLayoutScope({
    board,
    page: pages[1],
    visibleRows,
    gatewayOnly: false,
    searching: true,
    isOtherGateway: () => false,
  })
  assert.equal(scope.pageName, 'Proofs')
  assert.equal(scope.totalOnPage, 1)
  assert.deepEqual(scope.replaceableIds, ['p1'])
  assert.equal(scope.visibleReplaceable, 0)
  assert.equal(scope.hiddenReplaceable, 1)
  assert.deepEqual(scope.visibleOtherPages, ['Home'])

  const copy = layoutScopeCopy(scope)
  assert.equal(copy.addLabel, 'Add to Proofs')
  assert.equal(copy.addDetail, 'Keep 1 existing card on Proofs.')
  assert.equal(copy.replaceLabel, 'Replace 1 card on Proofs')
  assert.equal(copy.replaceDetail, '0 visible, 1 hidden on Proofs.')
  assert.equal(copy.searchNote, 'Applies to Proofs. Your search only shows cards from Home, which stay where they are.')

  // Collapsed sections on the same page also count as hidden replaceable cards.
  const section = { ...createAction('section', 'proof', 'jasper', 'sec'), name: 'Folded', collapsed: true }
  const inside = { ...createAction('search', 'proof', 'jasper', 'in1'), name: 'Inside' }
  const foldedBoard = makeBoard([section, inside])
  const foldedScope = describeLayoutScope({
    board: foldedBoard,
    page: pages[1],
    visibleRows: quickRows(foldedBoard, 'proof', false, 'gw-local'),
    gatewayOnly: false,
    searching: false,
    isOtherGateway: () => false,
  })
  assert.equal(foldedScope.visibleReplaceable, 1)
  assert.equal(foldedScope.hiddenReplaceable, 1)
  assert.equal(layoutScopeCopy(foldedScope).replaceDetail, '1 visible, 1 hidden on Proofs.')
})

test('V05: mixed-gateway replacement protects other gateways and persists recoverable Undo across reload', () => {
  const localCard = { ...createAction('search', 'proof', 'jasper', 'local-1'), name: 'Here', gatewayId: 'gw-local' }
  const remoteCard = {
    ...createAction('send', 'proof', 'jasper', 'remote-1'),
    name: 'Elsewhere',
    gatewayId: 'https://example.invalid|two',
    message: 'Hi',
  }
  const board = makeBoard([localCard, remoteCard])
  const isOther = (a: QuickAction) => fromOtherGateway(a, 'gw-local', undefined, () => false)

  // Filtered view (This Gateway Only ON).
  const filteredScope = describeLayoutScope({
    board,
    page: pages[1],
    visibleRows: [localCard],
    gatewayOnly: true,
    searching: false,
    isOtherGateway: isOther,
  })
  assert.deepEqual(filteredScope.replaceableIds, ['local-1'])
  assert.equal(filteredScope.otherGatewayCount, 1)
  const filteredCopy = layoutScopeCopy(filteredScope)
  assert.equal(filteredCopy.replaceLabel, 'Replace 1 card on Proofs')
  assert.equal(filteredCopy.replaceDetail, 'Keeps 1 hidden card from other gateways.')

  // Unfiltered mixed board also protects other gateways without calling them hidden.
  const unfilteredScope = describeLayoutScope({
    board,
    page: pages[1],
    visibleRows: [localCard, remoteCard],
    gatewayOnly: false,
    searching: false,
    isOtherGateway: isOther,
  })
  assert.equal(layoutScopeCopy(unfilteredScope).replaceDetail, 'Keeps 1 card from other gateways.')

  const newCards = layoutCards('builderOps', {
    page: 'proof',
    bot: { id: 'jasper', name: 'Jasper' },
    gatewayId: 'gw-local',
  })
  const applied = planLayoutApply({
    board,
    page: pages[1],
    cards: newCards,
    replace: true,
    replaceableIds: filteredScope.replaceableIds,
    layoutTitle: 'Builder & Ops',
    gatewayId: 'gw-local',
  })

  // The other-gateway card stayed on the board even in replacement mode.
  assert.ok(applied.board.tiles.some((t) => t.id === 'remote-1'))
  assert.ok(!applied.board.tiles.some((t) => t.id === 'local-1'))
  assert.equal(applied.undo.text, 'Replaced 1 card on Proofs with Builder & Ops')

  // Persisted Undo survives reload and restores the replaced card cleanly.
  const storage = memoryStorage()
  writePersistedUndo(applied.undo, storage)
  const restoredRecord = readPersistedUndo(storage)
  assert.deepEqual(restoredRecord, applied.undo)
  assert.equal(undoRelevant(applied.board, restoredRecord!, 'gw-local'), true)
  assert.equal(undoRelevant(applied.board, restoredRecord!, 'gw-other'), false)

  const undone = applyUndo(applied.board, restoredRecord!)
  assert.deepEqual(
    undone.board.tiles.map((t) => t.id),
    ['local-1', 'remote-1'],
  )
  assert.equal(undoRelevant(undone.board, restoredRecord!, 'gw-local'), false)

  // Malformed storage never throws or produces a broken Undo record.
  storage.setItem(lastUndoKey, '{"kind":"layout","added":[null]}')
  assert.equal(readPersistedUndo(storage), undefined)
  writePersistedUndo(undefined, storage)
  assert.equal(readPersistedUndo(storage), undefined)
})

test('V01: TileModels imports standalone layout styles with capped select, readable label width and container stacking', () => {
  const source = readFileSync('src/components/TileModels.tsx', 'utf8')
  const css = readFileSync('src/components/tileModels.css', 'utf8')
  assert.match(source, /import\s+['"]\.\/tileModels\.css['"]/)
  assert.match(css, /\.tile-models\s*\{[^}]*container-type:\s*inline-size/)
  assert.match(css, /\.tile-models\s+\.row:has\(>\s*\.field\)\s*>\s*\.row-body\s*\{[^}]*min-width:/)
  assert.match(css, /\.tile-models\s+\.row\s*>\s*\.field\s*\{[^}]*width:\s*min\(56%,\s*300px\)/)
  assert.match(css, /@container\s*\(max-width:\s*520px\)/)
})
