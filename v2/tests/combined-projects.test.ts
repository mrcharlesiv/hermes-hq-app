import { test } from 'node:test'
import assert from 'node:assert/strict'
import { CombinedProjects, listProjects, type ProjectOwner } from '../electron/combinedProjects'
import { ReadBudget } from '../electron/gatewaySourceBroker'
import type { ProjectInfo } from '../vendor/hermes/gateway-contract.generated'

// Fictional gateways with the same Bot handle, project id and project name.
type Fake = ProjectOwner & { rows: Map<string, ProjectInfo[]>; reads: string[]; opened: string[]; login: string; live: boolean }
const project = (id: string, name: string, extra: Partial<ProjectInfo> = {}): ProjectInfo =>
  ({ id, slug: id, name, created_at: 1, ...extra })
function gateway(id: string, name = id): Fake {
  const rows = new Map([['jasper', [project('p1', 'Sample finishes', { description: name + ' notes' })]]])
  const fake: Fake = {
    id, name, rows, reads: [], opened: [], login: 'first', live: true,
    get incarnation() { return id + ':' + fake.login },
    current: () => fake.live,
    profiles: () => [...rows.keys()],
    read: current => listProjects([...rows.keys()].map(profile => ({ profile, name: profile[0].toUpperCase() + profile.slice(1) })),
      current, async profile => { fake.reads.push(profile); return { projects: structuredClone(rows.get(profile)!) } }),
    open: (profile, key) => { fake.opened.push(profile + ':' + key) },
  }
  return fake
}
// Main builds a new owner object for every look, with the sign-in fixed at that moment.
const now = (sources: () => ProjectOwner[]) => () => sources().map((source): ProjectOwner => ({ ...source,
  read: current => source.read(current), open: (profile, key) => source.open(profile, key) }))

test('other gateways list their projects apart, and this window’s own gateway is not offered', async () => {
  const a = gateway('a', 'Home'), b = gateway('b', 'Studio'), c = gateway('c', 'Workshop')
  const view = new CombinedProjects().view(now(() => [a, b, c]), 'a')
  const catalog = view.catalog()
  assert.deepEqual(catalog.map(row => [row.name, row.own]), [['Studio', false], ['Workshop', false]])
  const [studio, workshop] = await Promise.all(catalog.map(row => view.read(row.token)))
  assert.equal(studio.state, 'online')
  assert.equal(workshop.state, 'online')
  // The same id and name on two gateways are two rows with two tickets.
  assert.deepEqual(studio.projects!.map(row => [row.name, row.description, row.bots]), [['Sample finishes', 'Studio notes', ['Jasper']]])
  assert.deepEqual(workshop.projects!.map(row => row.name), ['Sample finishes'])
  assert.notEqual(studio.projects![0].ticket, workshop.projects![0].ticket)
  // A row carries a name, a note and Bot names: no id, folder or address.
  assert.deepEqual(Object.keys(studio.projects![0]).sort(), ['bots', 'description', 'name', 'ticket'])
  assert.deepEqual(a.reads, [])

  await view.request({ action: 'open', ticket: workshop.projects![0].ticket })
  assert.deepEqual(c.opened, ['jasper:id:jasper/p1'])
  assert.deepEqual(b.opened, [])
  assert.deepEqual(a.opened, [])
})

test('one folder held by several Bots is one project, and archived projects stay out', async () => {
  const b = gateway('b', 'Studio')
  b.rows.set('jasper', [project('p1', 'Shared folder', { primary_path: '/srv/samples/' }), project('p2', 'Old work', { archived: true })])
  b.rows.set('mira', [project('p9', 'Shared folder', { primary_path: '/srv/samples' }), project('p1', 'Mira only')])
  const view = new CombinedProjects().view(now(() => [gateway('a'), b]), 'a')
  const snapshot = await view.read(view.catalog()[0].token)
  assert.deepEqual(snapshot.projects!.map(row => [row.name, row.bots]), [['Shared folder', ['Jasper', 'Mira']], ['Mira only', ['Mira']]])
  assert.ok(!JSON.stringify(snapshot).includes('/srv/samples'))
  await view.request({ action: 'open', ticket: snapshot.projects![0].ticket })
  assert.deepEqual(b.opened, ['jasper:/srv/samples'])
})

test('a gateway answers with none, fails for one Bot, or is not available: each says so without old rows', async () => {
  const a = gateway('a'), empty = gateway('b', 'Empty'), partial = gateway('c', 'Partial')
  empty.rows.set('jasper', [])
  partial.rows.set('mira', [project('p2', 'Mira project')])
  const read = partial.read
  partial.read = current => listProjects([{ profile: 'jasper', name: 'Jasper' }, { profile: 'mira', name: 'Mira' }], current,
    async profile => { if (profile === 'jasper') throw Error('private transport detail'); return { projects: partial.rows.get(profile)! } })
  const down = (id: string, status: ProjectOwner['status']) => ({ ...gateway(id), status, incarnation: status + ':' + id })
  const others = [down('d', 'offline'), down('e', 'closed'), down('f', 'sleeping'), down('g', 'unsupported')]
  const view = new CombinedProjects().view(now(() => [a, empty, partial, ...others]), 'a')
  const catalog = view.catalog()
  const snapshots = await Promise.all(catalog.map(row => view.read(row.token)))
  assert.deepEqual(snapshots[0], { state: 'online', projects: [], failed: [] })
  assert.deepEqual([snapshots[1].projects!.map(row => row.name), snapshots[1].state === 'online' && snapshots[1].failed], [['Mira project'], ['Jasper']])
  assert.ok(!JSON.stringify(snapshots[1]).includes('private transport detail'))
  assert.deepEqual(snapshots.slice(2), [{ state: 'offline' }, { state: 'closed' }, { state: 'sleeping' }, { state: 'unsupported' }])
  for (const other of others) assert.deepEqual(other.reads, [])
  partial.read = read

  // A gateway that goes away keeps no rows and no tickets.
  const ticket = snapshots[1].projects![0].ticket
  partial.live = false
  assert.deepEqual(await view.read(catalog[1].token), { state: 'unavailable' })
  await assert.rejects(view.request({ action: 'open', ticket }), /Refresh and try again/)
  assert.deepEqual(partial.opened, [])
})

test('a stale ticket opens nothing: new sign-in, renamed project, closed view, another window, forged', async () => {
  const a = gateway('a'), b = gateway('b', 'Studio')
  const view = new CombinedProjects().view(now(() => [a, b]), 'a')
  const catalog = view.catalog()
  const first = (await view.read(catalog[0].token)).projects![0].ticket
  // Reading again keeps the ticket of an unchanged project and renews a renamed one.
  assert.equal((await view.read(catalog[0].token)).projects![0].ticket, first)
  b.rows.get('jasper')![0].name = 'Renamed'
  const renamed = (await view.read(catalog[0].token)).projects![0].ticket
  assert.notEqual(renamed, first)
  await assert.rejects(view.request({ action: 'open', ticket: first }), /Refresh and try again/)
  // Signing in again on the same gateway id ends every earlier offer, also after A → B → A.
  b.login = 'second'
  await assert.rejects(view.request({ action: 'open', ticket: renamed }), /Refresh and try again/)
  assert.notEqual(view.catalog()[0].token, catalog[0].token)
  b.login = 'first'
  await assert.rejects(view.request({ action: 'open', ticket: renamed }), /Refresh and try again/)
  const again = view.catalog()
  const fresh = (await view.read(again[0].token)).projects![0].ticket
  const other = new CombinedProjects().view(now(() => [a, b]), 'a')
  other.catalog()
  await assert.rejects(other.request({ action: 'open', ticket: fresh }), /Refresh and try again/)
  await assert.rejects(view.request({ action: 'open', ticket: 'forged' }), /Refresh and try again/)
  await assert.rejects(view.request({ action: 'open', ticket: undefined as never }), /Refresh and try again/)
  await assert.rejects(view.request({ action: 'made-up' } as never), /Refresh and try again/)
  view.clear()
  await assert.rejects(view.request({ action: 'open', ticket: fresh }), /Refresh and try again/)
  assert.deepEqual(b.opened, [])
})

test('two windows share one read per gateway, and a slow gateway does not hold the others', async () => {
  const a = gateway('a'), b = gateway('b', 'Studio'), c = gateway('c', 'Workshop')
  let release!: () => void
  const read = b.read
  b.read = async current => { await new Promise<void>(resolve => { release = resolve }); return read(current) }
  const reads = new CombinedProjects(new ReadBudget(), 20)
  const one = reads.view(now(() => [a, b, c]), 'a'), two = reads.view(now(() => [a, b, c]), 'a')
  const left = one.catalog(), right = two.catalog()
  const [slow, quick, shared] = await Promise.all([one.read(left[0].token), one.read(left[1].token), two.read(right[0].token)])
  assert.deepEqual(slow, { state: 'slow' })
  assert.deepEqual(shared, { state: 'slow' })
  assert.equal(quick.state, 'online')
  // Asking again joins the read that is still on its way.
  const retry = one.read(left[0].token)
  release()
  assert.equal((await retry).state, 'online')
  assert.deepEqual(b.reads, ['jasper'])
})
