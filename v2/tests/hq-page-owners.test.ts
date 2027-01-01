import assert from 'node:assert/strict'
import { test } from 'node:test'
import { hqPageOwners } from '../electron/hqPageOwners'
import { CombinedProjects } from '../electron/combinedProjects'
import { CombinedTiles } from '../electron/combinedTiles'
import type { Bot } from '../src/shared/types'
import type { TileBoard } from '../src/shared/tiles'

function fixture(directoryReady = true) {
  let live = true, incarnation = 'account-one', closed = 0
  let release: (() => void) | undefined
  const held = new Promise<void>(resolve => { release = resolve })
  const calls: string[] = [], opened: unknown[] = []
  const board: TileBoard = { at: 1, pages: [{ id: 'main', name: 'Main' }], previewKeys: {}, ownerIds: ['otto'], pins: [
    { id: 'tile-one', profile: 'otto', kind: 'link', value: 'https://example.test/secret', title: 'Garden', label: '', sessionId: '', sessionTitle: '', pinnedAt: 1 },
  ] }
  const owners = () => hqPageOwners({ id: 'hq', name: 'Garden HQ', incarnation,
    current: () => live, bots: () => directoryReady ? [{ profile: 'otto', name: 'Otto' }] : [],
    client: check => ({
      roster: async () => { check(); return [{ id: 'otto', name: 'Otto' }] as Bot[] },
      rpc: async (_profile, method) => {
        calls.push(method); await held
        return { projects: [{ id: 'garden', name: 'Garden' }] } as never
      },
      close: () => { closed++ },
    }),
    tiles: async () => { calls.push('tiles:list'); await held; return board },
    open: event => { opened.push(event) },
  })
  return { owners, calls, opened, release: () => release!(), retire: () => { live = false; incarnation = 'account-two' }, closed: () => closed }
}

test('closed HQ tile labels come from the completed read before directory publication', async () => {
  const f = fixture(false); f.release()
  const owner = f.owners().tiles
  const view = new CombinedTiles().view(() => [owner], 'asking')
  const answer = await view.read(view.catalog()[0].token)
  assert.equal(answer.state, 'online')
  if (answer.state === 'online') assert.deepEqual(answer.tiles.map(tile => [tile.name, tile.bot]), [['Garden', 'Otto']])
})

for (const kind of ['projects', 'tiles'] as const) {
  test(`closed HQ ${kind} rejects a result held across sign-out or removal`, async () => {
    const f = fixture()
    const read = f.owners()[kind].read(() => true)
    // Let roster settle and the allowed read begin, then retire this account.
    await new Promise(resolve => setImmediate(resolve))
    assert.equal(f.calls.length, 1)
    f.retire(); f.release()
    await assert.rejects(read, /gateway changed/)
    assert.equal(f.closed(), 1)
    assert.deepEqual(f.opened, [])
  })
  test(`closed HQ ${kind} cannot open with an old offered ticket`, async () => {
    const f = fixture(); f.release()
    if (kind === 'projects') {
      const view = new CombinedProjects().view(() => [f.owners().projects], 'asking')
      const source = view.catalog()[0]
      const answer = await view.read(source.token)
      assert.equal(answer.state, 'online')
      if (answer.state !== 'online') return
      assert.equal(answer.projects[0].name, 'Garden')
      f.retire()
      await assert.rejects(view.request({ action: 'open', ticket: answer.projects[0].ticket }), /gateway changed/)
    } else {
      const view = new CombinedTiles().view(() => [f.owners().tiles], 'asking')
      const source = view.catalog()[0]
      const answer = await view.read(source.token)
      assert.equal(answer.state, 'online')
      if (answer.state !== 'online') return
      assert.equal(answer.tiles[0].name, 'Garden')
      assert.ok(!JSON.stringify(answer).includes('example.test'))
      f.retire()
      await assert.rejects(view.request({ action: 'open', ticket: answer.tiles[0].ticket }), /gateway changed/)
      await assert.rejects(view.request({ action: 'add', token: source.token }), /gateway changed/)
    }
    assert.deepEqual(f.opened, [])
    assert.deepEqual(f.calls, [kind === 'projects' ? 'projects.list' : 'tiles:list'])
  })
}
