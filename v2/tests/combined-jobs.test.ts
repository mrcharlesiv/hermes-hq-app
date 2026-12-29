import { test } from 'node:test'
import assert from 'node:assert/strict'
import { CombinedJobs, type JobOwner } from '../electron/combinedJobs'
import { allowsRead } from '../src/shared/readOnly'
import { ReadBudget } from '../electron/gatewaySourceBroker'
import type { CronJobRow } from '../vendor/hermes/gateway-contract.generated'

// Two fictional gateways with the same Bot handle and the same job id.
type Fake = JobOwner & { jobs: Map<string, CronJobRow[]>; calls: string[]; login: string; locked: boolean; live: boolean }
function gateway(id: string, name = id): Fake {
  const jobs = new Map<string, CronJobRow[]>([['jasper', [
    { job_id: 'studio-0', name: name + ' briefing', schedule: '0 8 * * 1-5', enabled: true, state: 'scheduled' },
  ]]])
  const fake: Fake = {
    id, name, jobs, calls: [], login: 'first', locked: false, live: true,
    get incarnation() { return id + ':' + fake.login },
    current: () => fake.live,
    writable: () => !fake.locked,
    bots: () => [...jobs.keys()].map(profile => ({ profile, name: profile[0].toUpperCase() + profile.slice(1) })),
    list: async profile => { fake.calls.push('list:' + profile); return { success: true, jobs: structuredClone(jobs.get(profile) ?? []) } },
    manage: async (profile, params) => {
      fake.calls.push(params.action + ':' + profile + ':' + (params.name ?? ''))
      const rows = jobs.get(profile) ?? []
      if (params.action === 'add') { rows.push({ job_id: 'new-' + rows.length, name: String(params.name) }); return { success: true, job_id: 'new-' + (rows.length - 1) } }
      const row = rows.find(job => job.job_id === params.name)
      if (!row) return { success: false, error: 'Unknown job' }
      if (params.action === 'remove') rows.splice(rows.indexOf(row), 1)
      else Object.assign(row, { enabled: params.action === 'resume', state: params.action === 'pause' ? 'paused' : 'scheduled' })
      return { success: true }
    },
    details: async request => {
      fake.calls.push(request.action + ':' + request.profile + ':' + ('id' in request ? request.id : ''))
      if (request.action === 'runs') return { runs: [
        { id: 'run-chat', session: true, output: false, started: 1, title: name + ' run', preview: '', state: '' },
        { id: 'cron_output:studio-0:2026-01-01_08-00-00', session: false, output: true, started: 2, title: '', preview: '', state: '' },
      ] }
      if (request.action === 'create') return { id: 'made-here' }
      if (request.action === 'run') return { dispatch: 'queued' }
      if (request.action === 'get') return { id: 'studio-0', revision: 'rev-' + name, job: { name: '', prompt: '', schedule: '', deliver: '', model: '', provider: '' } }
      return {}
    },
    models: async profile => { fake.calls.push('models:' + profile); return { providers: [] } },
  }
  return fake
}
const writes = (fake: Fake) => fake.calls.filter(call => !/^(list|runs|get|models|catalog|builtins|output|blueprint):/.test(call))
// Main builds a new owner object for every look, with the sign-in fixed at that moment.
const now = (sources: () => JobOwner[]) => () => sources().map((source): JobOwner => ({ ...source,
  list: profile => source.list(profile), manage: (profile, params) => source.manage(profile, params),
  details: request => source.details(request), models: profile => source.models(profile) }))
async function opened(sources: () => JobOwner[], own = 'a') {
  const view = new CombinedJobs().view(now(sources), own)
  const catalog = view.catalog()
  const snapshots = await Promise.all(catalog.map(row => view.read(row.token)))
  return { view, catalog, snapshots }
}
const first = (snapshot: Awaited<ReturnType<typeof opened>>['snapshots'][number]) => {
  assert.equal(snapshot.state, 'online')
  return snapshot.bots![0]
}

test('two gateways list the same Bot and job id apart, and each change reaches only its owner', async () => {
  const a = gateway('a', 'Home'), b = gateway('b', 'Studio')
  const { view, catalog, snapshots } = await opened(() => [a, b])
  assert.deepEqual(catalog.map(row => [row.name, row.own]), [['Home', true], ['Studio', false]])
  // Nothing about an account, an address or a connection crosses to the page.
  assert.deepEqual(Object.keys(catalog[0]).sort(), ['id', 'name', 'own', 'remote', 'token'])
  const [home, studio] = snapshots.map(first)
  assert.equal(home.jobs[0].job.name, 'Home briefing')
  assert.equal(studio.jobs[0].job.name, 'Studio briefing')
  assert.equal(home.jobs[0].job.job_id, studio.jobs[0].job.job_id)
  assert.notEqual(home.jobs[0].ticket, studio.jobs[0].ticket)

  await view.request({ action: 'pause', ticket: studio.jobs[0].ticket })
  assert.deepEqual(writes(b), ['pause:jasper:studio-0'])
  assert.deepEqual(writes(a), [])
  assert.equal(a.jobs.get('jasper')![0].state, 'scheduled')
  assert.equal(b.jobs.get('jasper')![0].state, 'paused')

  await view.request({ action: 'remove', ticket: home.jobs[0].ticket })
  assert.deepEqual(writes(a), ['remove:jasper:studio-0'])
  assert.deepEqual(writes(b), ['pause:jasper:studio-0'])
  assert.equal(b.jobs.get('jasper')!.length, 1)
})

test('history, output, edit and run stay with the job’s gateway; a run chat opens only from its listed history', async () => {
  const a = gateway('a', 'Home'), b = gateway('b', 'Studio')
  const { view, snapshots } = await opened(() => [a, b])
  const ticket = first(snapshots[1]).jobs[0].ticket
  await assert.rejects(view.request({ action: 'chat', ticket, run: 'run-chat' }), /Refresh Jobs/)
  const { details } = await view.request({ action: 'runs', ticket })
  assert.equal(details?.runs?.[0].title, 'Studio run')
  assert.deepEqual(await view.request({ action: 'chat', ticket, run: 'run-chat' }), { open: { id: 'b', profile: 'jasper', sid: 'run-chat' } })
  await assert.rejects(view.request({ action: 'chat', ticket, run: 'another-session' }), /Refresh Jobs/)
  await assert.rejects(view.request({ action: 'chat', ticket, run: 'cron_output:studio-0:2026-01-01_08-00-00' }), /Refresh Jobs/)
  await view.request({ action: 'output', ticket, run: 'cron_output:studio-0:2026-01-01_08-00-00' })
  const got = await view.request({ action: 'get', ticket })
  await view.request({ action: 'update', ticket, expected: got.details!.revision!, fields: { name: 'Renamed' } })
  await view.request({ action: 'editor', ticket, request: { action: 'models' } })
  await assert.rejects(view.request({ action: 'editor', ticket, request: { action: 'create', fields: { name: 'x', prompt: 'x', schedule: 'x', deliver: 'x', model: '', provider: '' } } }))
  await view.request({ action: 'run', ticket })
  assert.deepEqual(b.calls.filter(call => !call.startsWith('list:')), ['runs:jasper:studio-0', 'output:jasper:studio-0',
    'get:jasper:studio-0', 'update:jasper:studio-0', 'models:jasper', 'run:jasper:studio-0'])
  assert.deepEqual(a.calls.filter(call => !call.startsWith('list:')), [])
})

test('a new job goes to the Bot the person chose, and only that editor can start its first run', async () => {
  const a = gateway('a', 'Home'), b = gateway('b', 'Studio')
  const { view, snapshots } = await opened(() => [a, b])
  const bot = first(snapshots[1]).bot
  assert.notEqual(bot, first(snapshots[0]).bot)
  await view.request({ action: 'editor', bot, request: { action: 'catalog' } })
  const made = await view.request({ action: 'editor', bot, request: { action: 'create',
    fields: { name: 'Recap', prompt: 'Summarize', schedule: '0 17 * * 5', deliver: 'bot-chat', model: '', provider: '' } } })
  assert.equal(made.details?.id, 'made-here')
  await assert.rejects(view.request({ action: 'editor', bot, request: { action: 'run', id: 'studio-0' } }), /Refresh Jobs/)
  await view.request({ action: 'editor', bot, request: { action: 'run', id: 'made-here' } })
  await assert.rejects(view.request({ action: 'editor', bot, request: { action: 'run', id: 'made-here' } }), /Refresh Jobs/)
  const added = await view.request({ action: 'editor', bot, request: { action: 'add', name: 'Plain', schedule: '0 9 * * *', prompt: 'Check', deliver: 'bot-chat' } })
  assert.equal(added.saved?.id, 'new-1')
  assert.deepEqual(writes(b), ['create:jasper:', 'run:jasper:made-here', 'add:jasper:Plain'])
  assert.deepEqual(writes(a), [])
  await assert.rejects(view.request({ action: 'editor', bot: 'forged', request: { action: 'catalog' } }), /Refresh Jobs/)
  await assert.rejects(view.request({ action: 'editor', request: { action: 'catalog' } }), /Refresh Jobs/)
})

test('offline, closed, sleeping and unsupported gateways are one status each with no rows, and the rest stay usable', async () => {
  const a = gateway('a', 'Home')
  const down = (id: string, status: JobOwner['status']) => ({ ...gateway(id), status, incarnation: status + ':' + id })
  const others = [down('b', 'offline'), down('c', 'closed'), down('d', 'sleeping'), down('e', 'unsupported')]
  const { view, catalog, snapshots } = await opened(() => [a, ...others])
  assert.deepEqual(snapshots.slice(1), [{ state: 'offline' }, { state: 'closed' }, { state: 'sleeping' }, { state: 'unsupported' }])
  for (const other of others) assert.deepEqual(other.calls, [])
  await view.request({ action: 'pause', ticket: first(snapshots[0]).jobs[0].ticket })
  assert.deepEqual(writes(a), ['pause:jasper:studio-0'])

  // A gateway that goes away keeps none of its rows and none of its tickets.
  const b = gateway('b', 'Studio')
  const live = await opened(() => [a, b])
  const ticket = first(live.snapshots[1]).jobs[0].ticket
  b.live = false
  assert.deepEqual(await live.view.read(live.catalog[1].token), { state: 'unavailable' })
  await assert.rejects(live.view.request({ action: 'pause', ticket }), /Refresh Jobs/)
  assert.deepEqual(writes(b), [])
  assert.equal(catalog.length, 5)
})

test('one Bot that fails is marked without hiding the other Bots of that gateway', async () => {
  const a = gateway('a', 'Home')
  a.jobs.set('mira', [{ job_id: 'studio-0', name: 'Mira recap' }])
  const list = a.list
  a.list = async profile => { if (profile === 'jasper') throw Error('private transport detail'); return list(profile) }
  const { snapshots } = await opened(() => [a])
  assert.equal(snapshots[0].state, 'online')
  assert.deepEqual(snapshots[0].bots!.map(bot => [bot.profile, bot.failed === true, bot.jobs.length]), [['jasper', true, 0], ['mira', false, 1]])
  assert.ok(!JSON.stringify(snapshots[0]).includes('private transport detail'))
})

test('a stale ticket is refused: changed row, new sign-in, another window, forged or reused', async () => {
  const a = gateway('a', 'Home'), b = gateway('b', 'Studio')
  const { view, catalog, snapshots } = await opened(() => [a, b])
  const ticket = first(snapshots[1]).jobs[0].ticket
  // The job changed on its gateway after this view listed it.
  b.jobs.get('jasper')![0].schedule = '0 9 * * *'
  await assert.rejects(view.request({ action: 'pause', ticket }), /schedule changed/)
  assert.deepEqual(writes(b), [])
  // Reading again issues a new ticket for the changed row; the unchanged gateway keeps its own.
  const again = await view.read(catalog[1].token)
  assert.notEqual(first(again).jobs[0].ticket, ticket)
  assert.equal(first(await view.read(catalog[0].token)).jobs[0].ticket, first(snapshots[0]).jobs[0].ticket)
  await assert.rejects(view.request({ action: 'pause', ticket }), /Refresh Jobs/)
  // A used ticket cannot repeat its change.
  const fresh = first(again).jobs[0].ticket
  await view.request({ action: 'pause', ticket: fresh })
  await assert.rejects(view.request({ action: 'pause', ticket: fresh }), /Refresh Jobs/)
  assert.deepEqual(writes(b), ['pause:jasper:studio-0'])
  // Signing in again on the same gateway id ends every earlier offer, also after A → B → A.
  const kept = first(await view.read(catalog[1].token)).jobs[0].ticket
  b.login = 'second'
  await assert.rejects(view.request({ action: 'resume', ticket: kept }), /Refresh Jobs/)
  await assert.rejects(view.read(catalog[1].token).then(snapshot => { if (snapshot.state !== 'online') throw Error('Refresh Jobs') }), /Refresh Jobs/)
  const renewed = view.catalog()
  assert.notEqual(renewed[1].token, catalog[1].token)
  assert.equal(renewed[0].token, catalog[0].token)
  b.login = 'first'
  await assert.rejects(view.request({ action: 'resume', ticket: kept }), /Refresh Jobs/)
  // Another window's view never accepts this window's tickets, and a made-up one is nothing.
  const other = new CombinedJobs().view(now(() => [a, b]), 'b')
  other.catalog()
  await assert.rejects(other.request({ action: 'pause', ticket: first(snapshots[0]).jobs[0].ticket }), /Refresh Jobs/)
  await assert.rejects(view.request({ action: 'pause', ticket: 'forged' }), /Refresh Jobs/)
  await assert.rejects(view.request({ action: 'pause', ticket: undefined as never }), /Refresh Jobs/)
  assert.deepEqual(writes(b), ['pause:jasper:studio-0'])
  assert.deepEqual(writes(a), [])
})

test('leaving the view during a change sends nothing more; a refresh of the list does not cancel it', async () => {
  const a = gateway('a', 'Home'), b = gateway('b', 'Studio')
  const { view, snapshots } = await opened(() => [a, b])
  const ticket = first(snapshots[1]).jobs[0].ticket
  const list = b.list
  let release!: () => void
  b.list = async profile => { await new Promise<void>(resolve => { release = resolve }); return list(profile) }
  const change = view.request({ action: 'remove', ticket })
  await new Promise(resolve => setImmediate(resolve))
  view.clear()
  release()
  await assert.rejects(change, /Refresh Jobs/)
  assert.deepEqual(writes(b), [])
  assert.equal(b.jobs.get('jasper')!.length, 1)

  // The same change with only a catalog refresh in between still reaches its owner once.
  b.list = list
  const second = await opened(() => [a, b])
  const next = first(second.snapshots[1]).jobs[0].ticket
  b.list = async profile => { await new Promise<void>(resolve => { release = resolve }); return list(profile) }
  const kept = second.view.request({ action: 'pause', ticket: next })
  await new Promise(resolve => setImmediate(resolve))
  second.view.catalog()
  release()
  await kept
  assert.deepEqual(writes(b), ['pause:jasper:studio-0'])
  assert.deepEqual(writes(a), [])

  // The owner signs out while its list is being checked: nothing is written.
  b.list = list
  const third = await opened(() => [a, b])
  const last = first(third.snapshots[1]).jobs[0].ticket
  b.list = async profile => { await new Promise<void>(resolve => { release = resolve }); return list(profile) }
  const lost = third.view.request({ action: 'resume', ticket: last })
  await new Promise(resolve => setImmediate(resolve))
  b.live = false
  release()
  await assert.rejects(lost, /Refresh Jobs/)
  assert.deepEqual(writes(b), ['pause:jasper:studio-0'])
})

test('a read-only gateway lists its jobs and refuses every change before it is sent', async () => {
  const b = gateway('b', 'Studio')
  b.locked = true
  const { view, snapshots } = await opened(() => [b])
  assert.equal(snapshots[0].state === 'online' && snapshots[0].writable, false)
  const { ticket } = first(snapshots[0]).jobs[0], { bot } = first(snapshots[0])
  for (const action of ['pause', 'resume', 'remove', 'run'] as const)
    await assert.rejects(view.request({ action, ticket }), /Read-only gateway/)
  await assert.rejects(view.request({ action: 'update', ticket, expected: 'rev', fields: { name: 'x' } }), /Read-only gateway/)
  await assert.rejects(view.request({ action: 'editor', bot, request: { action: 'add', name: 'x', schedule: 'x', prompt: 'x', deliver: 'x' } }), /Read-only gateway/)
  assert.deepEqual(writes(b), [])
  // A read-only asking window may still change a job on a gateway that allows it:
  // the lock that counts is the owner's, checked above before anything is sent.
  assert.equal(allowsRead('combinedJobs', { action: 'pause' }), true)
  b.locked = false
  await view.request({ action: 'pause', ticket })
  assert.deepEqual(writes(b), ['pause:jasper:studio-0'])
})

test('a list that repeats a job id offers neither copy, and unknown requests are refused', async () => {
  const a = gateway('a', 'Home')
  a.jobs.set('jasper', [{ job_id: 'twin', name: 'One' }, { job_id: 'twin', name: 'Two' }, { job_id: 'solo', name: 'Solo' },
    { job_id: '../escape', name: 'Path' }])
  const { view, snapshots } = await opened(() => [a])
  assert.deepEqual(first(snapshots[0]).jobs.map(row => row.job.job_id), ['solo'])
  await assert.rejects(view.request({ action: 'made-up' } as never), /Refresh Jobs/)
  await assert.rejects(view.request(undefined as never), /Refresh Jobs/)
})

test('two windows share one read per gateway, one Bot at a time, inside the common budget', async () => {
  const a = gateway('a', 'Home')
  a.jobs.set('mira', [])
  a.jobs.set('nora', [])
  let active = 0, peak = 0
  const finishes: (() => void)[] = []
  const list = a.list
  a.list = async profile => {
    active++; peak = Math.max(peak, active)
    await new Promise<void>(resolve => finishes.push(resolve))
    active--
    return list(profile)
  }
  const reads = new CombinedJobs(new ReadBudget())
  const one = reads.view(now(() => [a]), 'a'), two = reads.view(now(() => [a]), 'b')
  const pending = [one.read(one.catalog()[0].token), two.read(two.catalog()[0].token)]
  for (let i = 0; i < 3; i++) {
    await new Promise(resolve => setImmediate(resolve))
    assert.equal(finishes.length, 1)
    finishes.shift()!()
  }
  const [left, right] = await Promise.all(pending)
  assert.equal(peak, 1)
  assert.equal(a.calls.filter(call => call.startsWith('list:')).length, 3)
  assert.equal(left.state, 'online')
  assert.equal(right.state, 'online')
  // Each window still holds its own tickets for the shared answer.
  assert.notEqual(first(left).jobs[0].ticket, first(right).jobs[0].ticket)
})

test('a slow gateway shows as slow without holding back the others or dropping its permit', async () => {
  const a = gateway('a', 'Home'), b = gateway('b', 'Studio')
  let release!: () => void
  const list = b.list
  b.list = async profile => { await new Promise<void>(resolve => { release = resolve }); return list(profile) }
  const view = new CombinedJobs(new ReadBudget(), 20).view(now(() => [a, b]), 'a')
  const catalog = view.catalog()
  const [home, studio] = await Promise.all(catalog.map(row => view.read(row.token)))
  assert.equal(home.state, 'online')
  assert.deepEqual(studio, { state: 'slow' })
  // Asking again joins the read that is still on the wire.
  const retry = view.read(catalog[1].token)
  release()
  assert.equal((await retry).state, 'online')
  assert.equal(b.calls.filter(call => call.startsWith('list:')).length, 1)
})
