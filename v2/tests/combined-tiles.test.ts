import { test } from 'node:test'
import assert from 'node:assert/strict'
import { CombinedTiles, type TileOwner } from '../electron/combinedTiles'
import { ReadBudget } from '../electron/gatewaySourceBroker'
import type { Tile } from '../src/shared/tiles'

// Fictional gateways with the same Bot handle, tile id and tile name.
type Fake = TileOwner & { pins: Tile[]; reads: number; opened: string[]; added: number; login: string; live: boolean }
const pin = (profile: string, value: string, extra: Partial<Tile> = {}): Tile =>
  ({ id: profile + '\u001f' + value, profile, kind: 'file', value, label: value.split('/').pop()!, sessionId: 's1', sessionTitle: 'Private chat title', pinnedAt: 1, ...extra })
function gateway(id: string, name = id): Fake {
  const fake: Fake = {
    id, name, reads: 0, opened: [], added: 0, login: 'first', live: true,
    pins: [pin('jasper', '/srv/' + id + '/studio-agenda.html', { title: 'Studio agenda', page: 'studio' })],
    get incarnation() { return id + ':' + fake.login },
    current: () => fake.live,
    profiles: () => ['default'],
    bots: () => [{ profile: 'default', name: 'Hermes' }, { profile: 'jasper', name: 'Jasper' }],
    read: async () => { fake.reads++; return structuredClone({ pins: fake.pins, pages: [{ id: 'main', name: 'Main' }, { id: 'studio', name: 'Studio' }], ownerIds: ['default', 'jasper', 'hidden'] }) },
    open: (profile, tile) => { fake.opened.push(profile + ':' + tile) },
    add: () => { fake.added++ },
  }
  return fake
}
// Main builds a new owner object for every look, with the sign-in fixed at that moment.
const now = (sources: () => TileOwner[]) => () => sources().map((source): TileOwner => ({ ...source,
  read: current => source.read(current), open: (profile, tile) => source.open(profile, tile), add: () => source.add() }))

test('other gateways list their tiles apart as cards that carry no file, address or chat', async () => {
  const a = gateway('a', 'Home'), b = gateway('b', 'Studio'), c = gateway('c', 'Workshop')
  b.pins.push(pin('jasper', 'https://status.example.invalid/private/path?key=secret', { kind: 'link', label: '' }),
    pin('default', '/srv/b/photo.png', { kind: 'image' }),
    pin('hidden', '/srv/b/hidden.html', { title: 'Hidden Bot tile' }),
    pin('gone', '/srv/b/gone.html', { title: 'Removed Bot tile' }),
    { ...pin('jasper', '/srv/b/odd.html'), kind: 'script' as never })
  const view = new CombinedTiles().view(now(() => [a, b, c]), 'a')
  const catalog = view.catalog()
  assert.deepEqual(catalog.map(row => [row.name, row.own]), [['Studio', false], ['Workshop', false]])
  const [studio, workshop] = await Promise.all(catalog.map(row => view.read(row.token)))
  assert.deepEqual(studio.tiles!.map(({ ticket, ...row }) => row), [
    { name: 'Studio agenda', kind: 'file', bot: 'Jasper', page: 'Studio' },
    { name: 'status.example.invalid', kind: 'link', bot: 'Jasper', page: 'Main' },
    { name: 'Photo', kind: 'image', bot: 'Hermes', page: 'Main' },
  ])
  // The same Bot, tile id pattern and name on two gateways are two cards with two tickets.
  assert.deepEqual(workshop.tiles!.map(row => row.name), ['Studio agenda'])
  assert.notEqual(studio.tiles![0].ticket, workshop.tiles![0].ticket)
  const wire = JSON.stringify([studio, workshop])
  for (const secret of ['/srv/', 'secret', 'private/path', 'Private chat title', 's1', '\\u001f']) assert.ok(!wire.includes(secret), secret)
  assert.equal(a.reads, 0)
  assert.deepEqual([b.reads, c.reads], [1, 1])

  // Opening goes to the tile's own gateway, which decides about its preview there.
  await view.request({ action: 'open', ticket: workshop.tiles![0].ticket })
  assert.deepEqual(c.opened, ['jasper:jasper\u001f/srv/c/studio-agenda.html'])
  await view.request({ action: 'add', token: catalog[0].token })
  assert.deepEqual([a.added, b.added, c.added], [0, 1, 0])
  assert.deepEqual([a.opened, b.opened], [[], []])
})

test('offline, closed, sleeping and unsupported gateways are one status each, with no cards and no read', async () => {
  const a = gateway('a'), b = gateway('b', 'Studio')
  const down = (id: string, status: TileOwner['status']) => ({ ...gateway(id), status, incarnation: status + ':' + id })
  const others = [down('d', 'offline'), down('e', 'closed'), down('f', 'sleeping'), down('g', 'unsupported')]
  const view = new CombinedTiles().view(now(() => [a, b, ...others]), 'a')
  const catalog = view.catalog()
  const snapshots = await Promise.all(catalog.map(row => view.read(row.token)))
  assert.equal(snapshots[0].state, 'online')
  assert.deepEqual(snapshots.slice(1), [{ state: 'offline' }, { state: 'closed' }, { state: 'sleeping' }, { state: 'unsupported' }])
  for (const other of others) assert.equal(other.reads, 0)
  // Nothing is opened in a gateway that is not there.
  for (const row of catalog.slice(1)) await assert.rejects(view.request({ action: 'add', token: row.token }), /Refresh and try again/)
  // A failing read is "offline" without its reason; a gateway that goes away drops its cards and tickets.
  const ticket = snapshots[0].tiles![0].ticket
  const read = b.read
  b.read = async () => { throw Error('private transport detail') }
  assert.deepEqual(await view.read(catalog[0].token), { state: 'offline' })
  await assert.rejects(view.request({ action: 'open', ticket }), /Refresh and try again/)
  b.read = read
  b.live = false
  assert.deepEqual(await view.read(catalog[0].token), { state: 'unavailable' })
  assert.deepEqual(b.opened, [])
})

test('a stale ticket opens nothing: changed tile, new sign-in, closed view, another window, forged', async () => {
  const a = gateway('a'), b = gateway('b', 'Studio')
  const view = new CombinedTiles().view(now(() => [a, b]), 'a')
  const catalog = view.catalog()
  const first = (await view.read(catalog[0].token)).tiles![0].ticket
  assert.equal((await view.read(catalog[0].token)).tiles![0].ticket, first)
  // The tile now points at another file under the same id.
  b.pins[0] = { ...b.pins[0], pinnedAt: 2 }
  const changed = (await view.read(catalog[0].token)).tiles![0].ticket
  assert.notEqual(changed, first)
  await assert.rejects(view.request({ action: 'open', ticket: first }), /Refresh and try again/)
  b.login = 'second'
  await assert.rejects(view.request({ action: 'open', ticket: changed }), /Refresh and try again/)
  await assert.rejects(view.request({ action: 'add', token: catalog[0].token }), /Refresh and try again/)
  const again = view.catalog()
  assert.notEqual(again[0].token, catalog[0].token)
  const fresh = (await view.read(again[0].token)).tiles![0].ticket
  const other = new CombinedTiles().view(now(() => [a, b]), 'a')
  other.catalog()
  await assert.rejects(other.request({ action: 'open', ticket: fresh }), /Refresh and try again/)
  for (const request of [{ action: 'open', ticket: 'forged' }, { action: 'open' }, { action: 'add', token: 'b' }, { action: 'add' },
    { action: 'pin', token: again[0].token }, { action: 'edit', ticket: fresh }, { action: 'unpin', ticket: fresh }, { action: 'preview', ticket: fresh }, null])
    await assert.rejects(view.request(request as never), /Refresh and try again/)
  view.clear()
  await assert.rejects(view.request({ action: 'open', ticket: fresh }), /Refresh and try again/)
  await assert.rejects(view.request({ action: 'add', token: again[0].token }), /Refresh and try again/)
  assert.deepEqual([b.opened, b.added], [[], 0])
})

test('two windows share one read per gateway, and a slow gateway does not hold the others', async () => {
  const a = gateway('a'), b = gateway('b', 'Studio'), c = gateway('c', 'Workshop')
  let release!: () => void
  const read = b.read
  b.read = async current => { await new Promise<void>(resolve => { release = resolve }); return read(current) }
  const reads = new CombinedTiles(new ReadBudget(), 20)
  const one = reads.view(now(() => [a, b, c]), 'a'), two = reads.view(now(() => [a, b, c]), 'a')
  const left = one.catalog(), right = two.catalog()
  const [slow, quick, shared] = await Promise.all([one.read(left[0].token), one.read(left[1].token), two.read(right[0].token)])
  assert.deepEqual([slow, shared], [{ state: 'slow' }, { state: 'slow' }])
  assert.equal(quick.state, 'online')
  const retry = one.read(left[0].token)
  release()
  assert.equal((await retry).state, 'online')
  assert.equal(b.reads, 1)
})
