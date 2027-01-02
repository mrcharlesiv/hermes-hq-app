import assert from 'node:assert/strict'
import test from 'node:test'
import { editParams } from '../electron/profiles'
import { toBot } from '../src/shared/identity'
import { pinRanks, sharedPins } from '../src/shared/allGatewayList'
import { botCommand, safePresence, type BrowseSection } from '../src/shared/gateways'

const row = (meta: Record<string, unknown>, name = 'default') => ({ name, path: '', ui_meta: { 'hermes-bots': meta } })

test('the main profile stays pinned until it is unpinned, and others are unchanged', () => {
  assert.equal(toBot(row({})).pinned, true)
  assert.equal(toBot(row({ pinned: false })).pinned, false)
  assert.equal(toBot(row({}, 'jasper')).pinned, false)
  assert.equal((editParams(row({}), { pinned: false }).ui_meta!['hermes-bots'] as any).pinned, false)
})

test('unpinning the main profile leaves the phone\u2019s Pinned section', () => {
  const meta = editParams(row({ pinned: true, sectionId: 'hermes-hq-pinned', sectionName: 'Pinned', pinnedFrom: { id: 'work', name: 'Work' } }),
    { pinned: false }).ui_meta!['hermes-bots'] as any
  assert.deepEqual([meta.pinned, meta.sectionId, meta.sectionName, meta.pinnedFrom], [false, 'work', 'Work', false])
})

test('shared pins keep gateway order, then each gateway\u2019s own order, without a limit', () => {
  const ranks = pinRanks([{ id: 'a' }, { id: 'main', primary: true }, { id: 'b' }], ['b', 'a', 'main'])
  assert.deepEqual([...ranks.keys()], ['main', 'b', 'a'])
  const source = (id: string, state: 'online' | 'offline', count: number) => ({ id, name: id, state, row: id,
    bots: Array.from({ length: count }, (_, i) => ({ profile: id + i, name: id, unread: 0, working: false, pinned: true, pinOrder: count - i, row: id + i })) }) as BrowseSection
  assert.deepEqual(sharedPins([source('x', 'online', 5), source('gone', 'offline', 2), source('y', 'online', 4)]).map(p => p.bot.profile),
    ['x4', 'x3', 'x2', 'x1', 'x0', 'y3', 'y2', 'y1', 'y0'])
})

test('menu choices and menu state are checked at the boundary', () => {
  assert.deepEqual(botCommand({ kind: 'pin', pinned: false }), { kind: 'pin', pinned: false })
  for (const bad of [null, { kind: 'delete' }, { kind: 'pin' }, { kind: 'pin', pinned: true, profile: 'other' },
    { kind: 'mute', hours: -1 }, { kind: 'section', section: '' }])
    assert.throws(() => botCommand(bad))
  const presence = { state: 'online' as const, readOnly: true, sections: ['Work'],
    bots: [{ profile: 'a', name: 'A', unread: 0, working: false, main: true, muted: 'forever' as const, under: ['desk', 7 as any, ''], unreadChats: [] }] }
  // Only the All Gateways projection carries menu state.
  assert.deepEqual(safePresence(presence), { state: 'online', bots: [{ profile: 'a', name: 'A', unread: 0, working: false }] })
  assert.equal(safePresence(presence, true).bots[0].muted, 'forever')
  assert.deepEqual([safePresence(presence, true).bots[0].under, safePresence(presence, true).bots[0].unreadChats], [['desk'], undefined])
})
