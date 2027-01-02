import assert from 'node:assert/strict'
import test from 'node:test'
import { agentListings, agentMarketplace } from '../electron/agentMarket'
import { GatewayHttpError, type HttpRequest } from '../electron/gatewayHttp'
import { allowsRead } from '../src/shared/readOnly'

const entry = {
  name: 'paper-trail',
  title: 'Paper Trail',
  version: '1.2.0',
  tier: 'community',
  category: 'research',
  description: 'Compare two papers.',
  maintainer: 'Wren',
  bundled: true,
  toolsets: ['file', 'web'],
  playbooks: [{ name: 'notes', title: 'Compare notes' }],
  starters: [{ label: 'Compare', prompt: 'Which sources overlap?' }],
  routines: [{ name: 'Digest', schedule: '0 9 * * 1', deliver: 'inbox' }],
  connectors: [{ slug: 'mail', required: false }],
  mcpServers: [
    {
      name: 'sample',
      command: 'sample',
      args: ['--quiet'],
      env: { SAMPLE_KEY: 'hidden' },
      headers: { Authorization: 'hidden' },
    },
  ],
}
const choice = { profile: 'ivy', id: 'paper-trail' }
const add = { ...choice, name: 'wren', version: entry.version, sha: '' }
const identity = (id: string) => (['ivy', 'wren'].includes(id) ? 'gateway/' + id : undefined)

test('agents retain review details, never environment or header values, and use only known artwork', async (t) => {
  const [agent, unpinned] = agentListings([
    entry,
    entry,
    { ...entry, name: '../other' },
    { ...entry, name: 'other', bundled: false, avatarPath: 'https://example.com/other.webp' },
  ])
  assert.equal(agent.skills[0].title, 'Compare notes')
  assert.equal(agent.routines[0].deliver, 'inbox')
  assert.equal(agent.starters[0].label, 'Compare')
  const server = agent.needs.find((item) => item.kind === 'MCP server')
  assert.deepEqual(server?.keys, ['Authorization', 'SAMPLE_KEY'])
  assert.equal(server?.command, '["sample","--quiet"]')
  assert.equal(server?.required, false)
  const long = 'x'.repeat(300)
  const [full, invalid] = agentListings([
    { ...entry, mcpServers: [{ name: 'example', command: 'sample', args: ['a b', long] }] },
    { ...entry, name: 'invalid', mcpServers: [{ name: 'example', url: 'https://user:pass@example.com' }] },
  ])
  assert.deepEqual(JSON.parse(full.needs.find((item) => item.kind === 'MCP server')!.command), [
    'sample',
    'a b',
    long,
  ])
  assert.equal(invalid.reviewed, false)
  assert.doesNotMatch(JSON.stringify(invalid), /user:pass/)
  for (const missing of [{ version: '' }, { sha: 'abc' }, { toolsets: [] }, { mcpServers: [{}] }])
    assert.equal(agentListings([{ ...entry, ...missing }])[0].reviewed, false)
  assert.doesNotMatch(JSON.stringify(agent), /hidden/)
  assert.equal(unpinned.artwork, false)
  assert.equal(unpinned.reviewed, false)
  const urls: string[] = []
  t.mock.method(globalThis, 'fetch', async (url: string) => {
    urls.push(url)
    return new Response(null, { status: 302, headers: { location: 'https://example.com/art.webp' } })
  })
  const api = agentMarketplace(
    async () => ({ entries: [entry], installed: [] }),
    identity,
    identity,
    () => [],
    assert.fail,
  )
  await assert.rejects(api.agentArtwork(choice))
  await api.agentMarket(choice)
  assert.equal(await api.agentArtwork(choice), '')
  assert.deepEqual(urls, ['https://nousresearch.github.io/hermes-agent/docs/api/agent-art/paper-trail.webp'])
})

test('only an explicit, writable, version-matched Add creates an independent profile', async () => {
  const requests: HttpRequest[] = []
  const created: string[] = []
  const sha = 'a'.repeat(40)
  let access = false
  const api = agentMarketplace(
    async (q) => {
      requests.push(q)
      return q.method === 'POST'
        ? { name: 'wren', warnings: [] }
        : { entries: [{ ...entry, sha, bundled: false }], installed: [], model_key: { name: 'SAMPLE_KEY' } }
    },
    identity,
    (id) => (access ? identity(id) : undefined),
    () => ['ivy'],
    (name) => created.push(name),
  )
  const read = await api.agentMarket(choice)
  assert.equal(read.source, 'gateway')
  assert.doesNotMatch(JSON.stringify(read), /model_key/)
  await assert.rejects(api.addMarketAgent({ ...add, sha }))
  access = true
  for (const bad of [
    { sha: '' },
    { id: 'other' },
    { name: 'ivy' },
    { name: 'default' },
    { version: '2' },
    { name: '../root' },
    { name: ['john'] as unknown as string },
    { profile: 'wren' },
  ])
    await assert.rejects(api.addMarketAgent({ ...add, sha, ...bad }))
  assert.equal(requests.length, 1)
  await api.addMarketAgent({ ...add, sha })
  assert.deepEqual(created, ['wren'])
  assert.deepEqual(requests[1].body, {
    id: choice.id,
    name: 'wren',
    display_name: 'Paper Trail',
    expected_version: '1.2.0',
    expected_sha: sha,
  })
  assert.equal(requests[1].purpose, 'native-profile-create')
  assert.equal(requests[1].path, '/api/profiles/catalog')
  assert.equal(requests[1].profile, 'ivy')
  await assert.rejects(api.addMarketAgent({ ...add, sha }))
  assert.equal(requests.length, 2)
  assert.ok(allowsRead('agentMarket', choice))
  assert.ok(allowsRead('agentArtwork', choice))
  assert.ok(allowsRead('marketAgentSetup', choice))
  assert.ok(!allowsRead('addMarketAgent', add))
})

test('a missing gateway catalog can browse the Nous feed but can never install from it', async (t) => {
  t.mock.method(globalThis, 'fetch', async () => Response.json([entry]))
  let calls = 0
  const api = agentMarketplace(
    async () => {
      calls++
      throw new GatewayHttpError(404)
    },
    identity,
    identity,
    () => [],
    assert.fail,
  )
  const catalog = await api.agentMarket(choice)
  assert.equal(catalog.source, 'older')
  assert.equal(catalog.entries[0].id, entry.name)
  await assert.rejects(api.addMarketAgent(add))
  await assert.rejects(api.marketAgentSetup(choice))
  assert.equal(calls, 1)
})

test('setup belongs to the selected copy, and a removal blocks adding or using that agent', async () => {
  const installed = [{ id: choice.id, name: 'wren', recalled: '' }]
  const api = agentMarketplace(
    async (q) => {
      if (!q.query) return { installed, entries: [entry] }
      assert.equal(q.profile, 'wren')
      assert.deepEqual(q.query, { id: choice.id, name: 'wren' })
      return {
        ...q.query,
        plugins: [],
        requirements: [{ name: 'Mail', required: true, status: 'needs_setup' }],
        toolsets: ['web'],
      }
    },
    identity,
    identity,
    () => [],
    assert.fail,
  )
  await api.agentMarket(choice)
  await assert.rejects(api.marketAgentSetup({ ...choice, name: 'ivy' }))
  assert.deepEqual(await api.marketAgentSetup(add), { tools: ['web'], pending: ['Mail'] })
  installed[0].recalled = 'Removed'
  await api.agentMarket(choice)
  await assert.rejects(api.addMarketAgent({ ...add, name: 'juno' }))
  await assert.rejects(api.marketAgentSetup(add))
})

test('an unconfirmed response is never counted as an installation or automatically retried', async () => {
  let writes = 0
  const api = agentMarketplace(
    async (q) => {
      if (q.method !== 'POST') return { entries: [entry], installed: [] }
      writes++
      return writes === 1 ? { name: 'different' } : { name: add.name, ok: false }
    },
    identity,
    identity,
    () => [],
    assert.fail,
  )
  await api.agentMarket(choice)
  const pending = api.addMarketAgent(add)
  await assert.rejects(api.addMarketAgent(add), /already being added/)
  await assert.rejects(pending, /confirm/)
  assert.equal(writes, 1)
  await assert.rejects(api.addMarketAgent(add), /confirm/)
  assert.equal(writes, 2)
})

test('changing gateways invalidates an open review, including late setup responses', async () => {
  let gateway = 'home'
  const owner = (name: string) => gateway + '/' + name
  const api = agentMarketplace(
    async (q) => {
      assert.notEqual(q.method, 'POST')
      if (!q.query) return { entries: [entry], installed: [] }
      gateway = 'studio'
      assert.equal(q.current?.(), false)
      return { id: choice.id, name: null, toolsets: ['terminal'] }
    },
    owner,
    owner,
    () => [],
    assert.fail,
  )
  await api.agentMarket(choice)
  await assert.rejects(api.marketAgentSetup(choice), /gateway changed/)
  await assert.rejects(api.addMarketAgent(add), /gateway changed/)
  await assert.rejects(api.agentArtwork(choice), /gateway changed/)
})
