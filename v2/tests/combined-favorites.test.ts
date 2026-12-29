import { test } from 'node:test'
import assert from 'node:assert/strict'
import { CombinedFavorites, type FavoriteOwner } from '../electron/combinedFavorites'
import { ambiguousFavorite, listFavorites } from '../src/shared/combinedFavorites'
import { allowsRead } from '../src/shared/readOnly'
import { createAction, readQuickBoard } from '../src/shared/quickActions'

const board = readQuickBoard({ pages: [{ id: 'main', name: 'Home' }, { id: 'work', name: 'Work' }], tiles: [
  { ...createAction('send', 'main', 'jasper', 'one'), name: 'Morning', message: 'Private words', gatewayId: 'here|a' },
  { ...createAction('link', 'work', '', 'two'), name: 'Docs', url: 'https://private.example.invalid/?key=1' },
  { ...createAction('open-chat', 'work', 'jasper', 'three'), name: 'Elsewhere', gatewayId: 'other|a' },
] })
const listed = () => listFavorites(board, 'here|a')

function gateway(id: string) {
  const state = { opened: [] as string[], current: true, value: listed() as unknown }
  const owner: FavoriteOwner = { id, name: id || 'This Mac', incarnation: id + '-login', current: () => state.current,
    profiles: () => ['default'], bots: () => [{ profile: 'jasper', name: 'Jasper of ' + (id || 'here') }],
    read: async () => state.value as never, open: page => { state.opened.push(page) } }
  return { state, owner }
}

test('a listed favorite carries names only, never what it would send or open', () => {
  const text = JSON.stringify(listed())
  assert.doesNotMatch(text, /Private words|private\.example|here\|a|other\|a/)
  assert.deepEqual(listed().items.map(item => [item.name, item.page, !!item.elsewhere]),
    [['Morning', 'main', false], ['Docs', 'work', false], ['Elsewhere', 'work', true]])
})

test('other gateways list their own favorites; this window keeps its ordinary board', async () => {
  const a = gateway(''), b = gateway('archive')
  const view = new CombinedFavorites().view(() => [a.owner, b.owner], '')
  const rows = view.catalog()
  assert.deepEqual(rows.map(row => row.own), [true, false])
  const snapshot = await view.read(rows[1].token)
  assert.equal(snapshot.state, 'online')
  if (snapshot.state !== 'online') return
  assert.deepEqual(snapshot.items.map(item => [item.name, item.bot, item.page]),
    [['Morning', 'Jasper of archive', 'Home'], ['Docs', undefined, 'Work'], ['Elsewhere', 'Jasper of archive', 'Work']])
  assert.deepEqual(snapshot.handles, ['jasper'])
  await view.request({ action: 'open', ticket: snapshot.items[1].ticket })
  await view.request({ action: 'add', token: rows[1].token })
  assert.deepEqual(b.state.opened, ['work', ''])
  assert.deepEqual(a.state.opened, [])
  await assert.rejects(view.request({ action: 'open', ticket: 'forged' }))
  b.state.current = false
  await assert.rejects(view.request({ action: 'open', ticket: snapshot.items[1].ticket }))
})

test('an answer that is not a favorites list is no list', async () => {
  const b = gateway('archive')
  b.state.value = undefined
  const view = new CombinedFavorites().view(() => [b.owner], '')
  assert.equal((await view.read(view.catalog()[0].token)).state, 'unavailable')
})

test('an entry without a gateway acts here only when that is unambiguous', () => {
  const chat = createAction('open-chat', 'main', 'jasper', 'x')
  const other = (handles?: string[]) => [{ handles }]
  assert.equal(ambiguousFavorite(chat, []), false)
  assert.equal(ambiguousFavorite(chat, other(['nova'])), false)
  assert.equal(ambiguousFavorite(chat, other(['jasper'])), true)
  assert.equal(ambiguousFavorite(chat, other(undefined)), true, 'an unlisted gateway may have this Bot')
  assert.equal(ambiguousFavorite(chat, undefined), true, 'gateways not listed yet')
  assert.equal(ambiguousFavorite({ ...chat, gatewayId: 'here|a' }, other(['jasper'])), false)
  assert.equal(ambiguousFavorite(createAction('search', 'main', ''), other(['nova'])), true, 'names no Bot')
  assert.equal(ambiguousFavorite(createAction('link', 'main', ''), other(['jasper'])), false)
  assert.equal(ambiguousFavorite({ ...createAction('routine', 'main', ''), steps: [{ id: 's', kind: 'send', bot: 'jasper' }] }, other(['jasper'])), true)
})

test('a read-only window may list favorites', () => {
  assert.equal(allowsRead('combinedFavorites', { action: 'sources' } as never), true)
})
