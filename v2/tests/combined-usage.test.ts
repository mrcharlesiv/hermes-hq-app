import { test } from 'node:test'
import assert from 'node:assert/strict'
import { CombinedUsage, type UsageOwner } from '../electron/combinedUsage'

function owner(id: string, slug: string, left: number) {
  const calls: string[] = []
  const source: UsageOwner = {
    id, name: id, incarnation: id + ':account-1', current: () => true,
    primary: 'jasper', profiles: ['jasper', 'ivy'],
    read: async (profile, demand) => {
      calls.push(profile + ':' + demand)
      return { provider: slug, providers: [{ slug, name: slug, authenticated: true,
        usage: { accounts: [{ id: 'login-1', state: 'ready', label: 'demo@example.com', windows: [{ label: 'Weekly', used_percent: 100 - left }] }] } }] }
    },
  }
  return { source, calls }
}

test('two gateways retain different providers and duplicate account labels separately', async () => {
  const a = owner('Garden', 'openai-codex', 80), b = owner('Archive', 'anthropic', 20)
  const usage = new CombinedUsage()
  const rows = await usage.read([a.source, b.source])
  assert.deepEqual(rows.map(row => [row.name, row.groups[0].slug]), [['Garden', 'openai-codex'], ['Archive', 'anthropic']])
  b.source.read = a.source.read
  b.source.incarnation += ':replacement'
  const duplicate = await usage.read([a.source, b.source])
  assert.equal(duplicate.length, 2)
  assert.notEqual(duplicate[0].key, duplicate[1].key)
  assert.equal(duplicate[0].groups[0].account, duplicate[1].groups[0].account)
})

test('selected chat chooses its Bot only; ten chat switches reuse gateway account Bot cache', async () => {
  const a = owner('Garden', 'openai-codex', 80), b = owner('Archive', 'anthropic', 20)
  const usage = new CombinedUsage()
  await usage.read([a.source, b.source])
  for (let n = 0; n < 10; n++) await usage.read([a.source, b.source], { id: n % 2 ? 'Garden' : 'Archive', profile: 'ivy' })
  assert.deepEqual(a.calls, ['jasper:false', 'ivy:false'])
  assert.deepEqual(b.calls, ['jasper:false', 'ivy:false'])
})

for (const state of ['offline', 'sleeping', 'locked', 'closed'] as const) test(state + ' stays listed without reads and recovers', async () => {
  const a = owner('Garden', 'openai-codex', 80)
  const usage = new CombinedUsage()
  await usage.read([a.source])
  a.source.status = state
  const rows = await usage.read([a.source])
  assert.equal(rows[0].state, state)
  assert.deepEqual(rows[0].groups, [])
  assert.equal(a.calls.length, 1)
  a.source.status = undefined
  await usage.read([a.source])
  assert.equal(a.calls.length, 2)
})

test('account replacement discards old readings, including late replies', async () => {
  const a = owner('Garden', 'openai-codex', 80), usage = new CombinedUsage()
  await usage.read([a.source])
  a.source.incarnation = 'account-2'
  a.source.read = async () => ({ providers: [] })
  assert.deepEqual((await usage.read([a.source]))[0].groups, [])
})

test('missing client is unavailable, never another gateway answer', async () => {
  const a = owner('Garden', 'openai-codex', 80), b = owner('Archive', 'anthropic', 20)
  b.source.read = undefined
  const rows = await new CombinedUsage().read([a.source, b.source])
  assert.equal(rows[1].state, 'unavailable')
  assert.deepEqual(rows[1].groups, [])
  assert.equal(a.calls.length, 1)
})

test('an existing window catalog flight is reused when All Gateways opens', async () => {
  const a = owner('Garden', 'openai-codex', 80), usage = new CombinedUsage()
  const fetch = a.source.read!
  a.source.read = (profile, demand) => usage.observe(a.source, profile, demand, () => fetch(profile, demand))
  const existing = a.source.read('jasper', false)
  const shared = usage.read([a.source])
  await Promise.all([existing, shared])
  assert.equal(a.calls.length, 1)
})

test('a missing selected Bot never falls back to the primary Bot limits', async () => {
  const a = owner('Garden', 'openai-codex', 80), usage = new CombinedUsage()
  const rows = await usage.read([a.source], { id: 'Garden', profile: 'absent' })
  assert.equal(rows[0].state, 'unavailable')
  assert.equal(rows[0].profile, 'absent')
  assert.deepEqual(rows[0].groups, [])
  assert.equal(a.calls.length, 0)
})

test('a lost selected Bot client drops a warm reading without another read', async () => {
  const a = owner('Garden', 'openai-codex', 80), usage = new CombinedUsage()
  let online = true
  a.source.available = () => online
  await usage.read([a.source], { id: 'Garden', profile: 'ivy' })
  online = false
  const rows = await usage.read([a.source], { id: 'Garden', profile: 'ivy' })
  assert.equal(rows[0].state, 'unavailable')
  assert.deepEqual(rows[0].groups, [])
  assert.equal(a.calls.length, 1)
})

test('simultaneous surfaces share one in-flight gateway read', async () => {
  const a = owner('Garden', 'openai-codex', 80), usage = new CombinedUsage()
  await Promise.all([usage.read([a.source]), usage.read([a.source]), usage.read([a.source])])
  assert.equal(a.calls.length, 1)
})

test('a window still gets its own answer when it cannot be kept for the shared list', async () => {
  const usage = new CombinedUsage()
  usage.remember = async () => { throw Error('Fictional failure') }
  const value = { provider: 'studio', providers: [] } as never
  const owner = { id: '', name: 'This Mac', incarnation: 'a', primary: 'jasper', profiles: ['jasper'], current: () => true }
  assert.equal(await usage.observe(owner, 'jasper', false, async () => value), value)
})
