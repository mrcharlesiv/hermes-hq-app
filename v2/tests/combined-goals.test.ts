import { test } from 'node:test'
import assert from 'node:assert/strict'
import { CombinedTaskReads, type TaskSource } from '../electron/combinedTasks'
import { allowsRead } from '../src/shared/readOnly'
import { normalizeTaskList, type TaskList } from '../src/shared/tasks'
import type { TaskChange } from '../src/shared/taskActions'

// Both fictional gateways use the same goal, task and offer ids on purpose.
const list = (title: string, more: Record<string, unknown> = {}): TaskList => normalizeTaskList({
  rev: 1, settings: { goals: true }, goal_bots: true,
  goals: [{ id: 'launch', rev: 4, title, status: 'active', lead: 'jasper' }],
  tasks: [{ id: 'one', rev: 2, title: title + ' task', status: 'open', goal: 'launch' },
    { id: 'loose', rev: 1, title: 'Unrelated', status: 'open' }],
  offers: [{ id: 'plan', kind: 'plan', state: 'new', goal: 'launch', bot: 'jasper', tasks: [{ title: 'Draft' }] }],
  ...more,
})
function gateway(id: string, title = id) {
  const state = { list: list(title), writes: [] as TaskChange[], current: true, writable: true, opened: [] as string[] }
  const source: TaskSource = {
    id, name: id || 'This Mac', incarnation: id + '-login', current: () => state.current,
    read: async () => structuredClone(state.list), open: async () => {},
    writable: () => state.writable, bots: () => [{ profile: 'jasper', name: 'Jasper of ' + (id || 'here') }],
    change: async change => { state.writes.push(change); return structuredClone(state.list) },
    openGoals: async () => { state.opened.push('goals') },
    openChat: async (profile, sid) => { state.opened.push(profile + ':' + sid) },
  }
  return { state, source }
}
async function setup() {
  const a = gateway('', 'Here'), b = gateway('archive', 'There')
  const view = new CombinedTaskReads().view(() => [a.source, b.source], '')
  const rows = view.catalog()
  const snapshots = await Promise.all(rows.map(row => view.read(row.token)))
  return { a, b, view, rows, snapshots }
}
const goal = (title: string, rev?: number): TaskChange => ({ kind: 'goal', ...(rev !== undefined && { task: { id: 'launch', rev } }),
  fields: { title, why: '', due: null, status: 'paused', milestones: [], measure: null, lead: null, helpers: [], review: null, adds: 'ask', known_to_all: true } })

test('the same goal id on two gateways stays two goals, each with its own Bots and write lock', async () => {
  const { a, b, rows, snapshots } = await setup()
  b.state.writable = false
  assert.deepEqual(rows.map(row => row.own), [true, false])
  assert.deepEqual(snapshots.map(s => s.list?.goals?.[0].title), ['Here', 'There'])
  assert.deepEqual(snapshots.map(s => s.state === 'online' && s.bots?.[0].name), ['Jasper of here', 'Jasper of archive'])
  assert.equal(snapshots[0].state === 'online' && snapshots[0].writable, true)
  assert.equal(a.state.writes.length + b.state.writes.length, 0)
})

test('status, progress, tasks and proposals go only to the owning gateway', async () => {
  const { a, b, view, rows } = await setup()
  const token = rows[1].token
  await view.change(token, goal('There', 4))
  await view.change(token, goal('A new one'))
  await view.change(token, { kind: 'batch', items: [{ id: 'one', rev: 2, fields: { status: 'done' } }] })
  await view.change(token, { kind: 'offer', id: 'plan', action: 'accept' })
  assert.deepEqual(b.state.writes.map(w => w.kind), ['goal', 'goal', 'batch', 'offer'])
  assert.deepEqual(a.state.writes, [])
})

test('only listed goals, linked tasks and unchanged proposals can be changed', async () => {
  const { a, b, view, rows } = await setup()
  const token = rows[1].token
  const refused: TaskChange[] = [
    goal('Stale', 3),
    { kind: 'batch', items: [{ id: 'loose', rev: 1, fields: { status: 'done' } }] },
    { kind: 'batch', items: [{ id: 'one', rev: 2, fields: { priority: 1 } }] },
    { kind: 'batch', items: [{ id: 'one', rev: 9, fields: { status: 'done' } }] },
    { kind: 'offer', id: 'forged', action: 'accept' },
    { kind: 'delete', items: [{ id: 'one', rev: 2 }] },
    { kind: 'idea', id: 'plan', action: 'add' },
    { kind: 'preferences', before: {} as never, fields: { goals: false } },
  ]
  for (const change of refused) await assert.rejects(view.change(token, change), /Refresh|changed/, change.kind)
  b.state.list = list('There', { offers: [{ id: 'plan', kind: 'plan', state: 'new', goal: 'launch', bot: 'jasper', tasks: [{ title: 'Something else' }] }] })
  await assert.rejects(view.change(token, { kind: 'offer', id: 'plan', action: 'accept' }), /changed/)
  await assert.rejects(view.change('forged', goal('x')), /Refresh/)
  assert.equal(a.state.writes.length + b.state.writes.length, 0)
})

test('a read-only, signed-out or closed view never writes', async () => {
  const { b, view, rows } = await setup()
  const token = rows[1].token
  b.state.writable = false
  await assert.rejects(view.change(token, goal('x')), /read.only/i)
  b.state.writable = true
  // Signed out while main is listing the goals again: nothing is sent.
  let release!: () => void
  const read = b.source.read
  b.source.read = () => new Promise(resolve => { release = () => void read().then(resolve) })
  const late = view.change(token, goal('x'))
  await new Promise(done => setImmediate(done))
  b.state.current = false
  release()
  await assert.rejects(late)
  b.state.current = true
  b.source.read = read
  await view.read(token)
  const closed = view.change(token, goal('x'))
  view.clear()
  await assert.rejects(closed)
  assert.deepEqual(b.state.writes, [])
})

test('one change at a time per gateway, and an answer after sign-out is not returned', async () => {
  const { b, view, rows } = await setup()
  const token = rows[1].token
  let release!: () => void
  const change = b.source.change!
  b.source.change = async c => { const value = await change(c); await new Promise<void>(done => { release = done }); return value }
  const first = view.change(token, goal('x'))
  while (!release) await new Promise(done => setImmediate(done))
  await assert.rejects(view.change(token, goal('x')), /being saved/)
  b.state.current = false
  release()
  await assert.rejects(first, /may have been saved/)
  assert.equal(b.state.writes.length, 1)
})

test('Goals opens in the owner only for a listed chat', async () => {
  const { a, b, view, rows } = await setup()
  b.state.list = list('There', { goals: [{ id: 'launch', rev: 4, title: 'There', chat: { profile: 'jasper', session_id: 'plan-chat' } }] })
  await view.read(rows[1].token)
  await view.openGoals(rows[1].token)
  await view.openChat(rows[1].token, 'launch')
  await assert.rejects(view.openChat(rows[0].token, 'launch'))
  await assert.rejects(view.openChat(rows[1].token, 'other'))
  assert.deepEqual(b.state.opened, ['goals', 'jasper:plan-chat'])
  assert.deepEqual(a.state.opened, [])
})

test('the goal operation passes the asking window’s read-only filter; the owner’s lock decides', () => {
  assert.equal(allowsRead('combinedGoals', { action: 'change' } as never), true)
})
