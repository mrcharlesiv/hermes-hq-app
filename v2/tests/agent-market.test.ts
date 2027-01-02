import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import test, { type TestContext } from 'node:test'
import pins from '../src/shared/agentInstructions.json'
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

test('plugin review follows Hermes defaults only for valid pins and omitted flags', async () => {
  const ref = 'a'.repeat(40)
  const cases = [
    [{ ref }, true, ref, true],
    [{ ref, required: true }, true, ref, true],
    [{ ref, required: false }, false, ref, true],
    [{}, false, '', true],
    [{ ref: 'r1' }, null, '', false],
    [{ ref, required: null }, null, ref, false],
    [{ ref: 'r1', required: false }, false, '', false],
    [{ ref, required: 'false' }, null, ref, false],
  ] as const
  for (const [fields, required, revision, reviewed] of cases) {
    const calls: HttpRequest[] = []
    const api = agentMarketplace(async (request) => {
      calls.push(request)
      return { entries: [{ ...entry, plugins: [{ name: 'studio-samples', ...fields }] }], installed: [] }
    }, identity, identity, () => [], assert.fail)
    const [listing] = (await api.agentMarket(choice)).entries
    const plugin = listing.needs.find((item) => item.kind === 'Plugin')
    assert.equal(plugin?.required, required)
    assert.equal(plugin?.ref, revision)
    assert.equal(listing.reviewed, reviewed)
    if (!reviewed) await assert.rejects(api.addMarketAgent(add))
    assert.equal(calls.length, 1)
  }
})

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
        : { entries: [{ ...entry, sha, bundled: false }], installed: [{ id: 'other', name: 'MixedCase' }], model_key: { name: 'SAMPLE_KEY' } }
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
    ...['all', 'catalog', 'active', 'sessions', 'import', 'test', 'mixedcase'].map((name) => ({ name })),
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

const review = { ...choice, version: entry.version }
const soul = '# Paper Trail\n\nReview each quotation. 📚\nKeep the final newline.\n'
function fictionalPin(t: TestContext) {
  // Give this process a fictional listing and a real digest. The shipping pins stay untouched.
  const fixture = {
    version: entry.version,
    tier: entry.tier,
    sha256: createHash('sha256').update(soul).digest('hex'),
  }
  assert.ok(!Object.hasOwn(pins.agents, entry.name))
  Object.assign(pins.agents, { [entry.name]: fixture })
  t.after(() => {
    Reflect.deleteProperty(pins.agents, entry.name)
  })
}

test('only an exact published bundle on an older, writable gateway permits an instructions review', async (t) => {
  fictionalPin(t)
  const publicEntry = (changes: object) => agentListings([{ ...entry, ...changes }])[0].pinnedInstructions
  assert.equal(publicEntry({}), true)
  for (const change of [
    { name: 'constructor' },
    { name: 'other' },
    { version: entry.version + ' ' },
    { version: 'latest' },
    { tier: 'unknown' },
    { tier: undefined },
    { tier: 'official' },
    { bundled: false },
    { repo: 'other' },
    { repo: {} },
    { sha: 'bad' },
    { sha: 'a'.repeat(40) },
    { subdir: 'fork' },
    { locked: true },
    { toolsets: [] },
    { published: false },
    { recalled: 'removed' },
  ])
    assert.equal(publicEntry(change), false)
  let fetched = 0
  t.mock.method(globalThis, 'fetch', async (url: string) => {
    if (url.endsWith('/agents.json')) return Response.json([entry])
    fetched++
    return new Response(soul)
  })
  let writable = true
  let answer: Record<string, unknown> | number = 401
  const api = agentMarketplace(
    async () => {
      if (typeof answer === 'number') throw new GatewayHttpError(answer)
      return answer
    },
    identity,
    (id) => (writable ? identity(id) : undefined),
    () => [],
    assert.fail,
    assert.fail,
  )
  for (answer of [401, 403, 500, {}, { installed: [], entries: null }, { installed: [], error: 'denied' }]) {
    assert.equal((await api.agentMarket(choice)).source, 'offline')
    await assert.rejects(api.reviewAgentInstructions(review))
  }
  answer = { installed: [], entries: [entry] }
  assert.equal((await api.agentMarket(choice)).source, 'gateway')
  await assert.rejects(api.reviewAgentInstructions(review))
  answer = { installed: [{ id: entry.name, name: 'wren', recalled: 'Removed' }] }
  assert.equal((await api.agentMarket(choice)).source, 'older')
  await assert.rejects(api.reviewAgentInstructions(review))
  answer = 404
  await api.agentMarket(choice)
  for (const patch of [{ id: '../other' }, { version: '2' }, { profile: 'other' }, { url: 'other' }])
    await assert.rejects(api.reviewAgentInstructions({ ...review, ...patch }))
  writable = false
  await assert.rejects(api.reviewAgentInstructions(review))
  assert.equal(fetched, 0)
  assert.ok(!allowsRead('reviewAgentInstructions', review))
  assert.ok(!allowsRead('addWithAgentInstructions', review))
})

test('only verified bytes from the pinned URL can be reviewed and created once, with no installation receipt', async (t) => {
  fictionalPin(t)
  const reads: [string, RequestInit][] = []
  const calls: unknown[] = []
  const added: string[] = []
  let response = () => new Response(soul)
  t.mock.method(globalThis, 'fetch', async (url: string, init: RequestInit) => {
    if (url.endsWith('/agents.json')) return Response.json([entry])
    reads.push([url, init])
    return response()
  })
  const api = agentMarketplace(
    async () => ({ installed: [] }),
    identity,
    identity,
    () => ['ivy'],
    (name) => added.push(name),
    async (profile, method, params) => {
      calls.push({ profile, method, params })
      return { name: 'wren', ok: true, soul_written: true, warnings: ['Private detail'] }
    },
  )
  const catalog = await api.agentMarket(choice)
  assert.equal(reads.length, 0)
  const create = { ...review, name: 'wren', review: 'unreviewed' }
  await assert.rejects(api.addWithAgentInstructions(create))
  for (response of [
    () => new Response(soul.slice(0, -1)),
    () => new Response(soul, { status: 302, headers: { location: 'https://example.invalid' } }),
    () => new Response(soul, { headers: { 'content-length': String(65537) } }),
    () => new Response('x'.repeat(65537)),
  ])
    await assert.rejects(api.reviewAgentInstructions(review), /verify/)
  assert.equal(reads.length, 4)
  response = () => new Response(soul)
  const approved = await api.reviewAgentInstructions(review)
  assert.equal(approved.soul, soul)
  approved.soul = 'renderer edit'
  create.review = approved.review
  for (const [url, init] of reads) {
    assert.equal(
      url,
      `https://raw.githubusercontent.com/NousResearch/hermes-agent/${pins.revision}/agent-catalog/bundled/paper-trail/SOUL.md`,
    )
    assert.equal(init.redirect, 'error')
    assert.equal(init.credentials, 'omit')
    assert.equal(init.referrerPolicy, 'no-referrer')
    assert.equal(init.headers, undefined)
  }
  for (const bad of [
    { soul: 'other' },
    { model: 'other' },
    { share_auth: true },
    { profile: 'wren' },
    { name: 'ivy' },
    { name: 'default' },
    { name: '../other' },
    { version: '2' },
    { id: 'other' },
  ])
    await assert.rejects(api.addWithAgentInstructions({ ...create, ...bad }))
  assert.deepEqual(calls, [])
  const pending = api.addWithAgentInstructions(create)
  await assert.rejects(api.addWithAgentInstructions(create))
  assert.deepEqual(await pending, { name: 'wren', warnings: true })
  assert.deepEqual(calls, [
    {
      profile: 'default',
      method: 'profiles.create',
      params: {
        name: 'wren',
        description: entry.description,
        soul,
        no_skills: true,
        no_alias: true,
        mirror_credentials: false,
        share_auth: false,
      },
    },
  ])
  assert.deepEqual(added, ['wren'])
  assert.deepEqual(catalog.installed, [])
  assert.equal(reads.length, 5)
})

test('expired, switched and unconfirmed instructions reviews never authorize a retry', async (t) => {
  fictionalPin(t)
  let owner: string | undefined = 'studio'
  let switchWhileReading = false
  t.mock.method(globalThis, 'fetch', async (url: string) => {
    if (url.endsWith('/agents.json')) return Response.json([entry])
    if (switchWhileReading) owner = 'away'
    return new Response(soul)
  })
  let count = 0
  let result: Record<string, unknown> = {}
  const api = agentMarketplace(
    async () => ({ installed: [] }),
    () => owner,
    () => owner,
    () => [],
    assert.fail,
    async () => {
      count++
      return result
    },
  )
  await api.agentMarket(choice)
  switchWhileReading = true
  await assert.rejects(api.reviewAgentInstructions(review), /changed/)
  switchWhileReading = false
  owner = 'studio'
  const first = api.reviewAgentInstructions(review)
  const second = api.reviewAgentInstructions(review)
  await assert.rejects(first, /changed/)
  const create = { ...review, name: 'wren', review: (await second).review }
  owner = undefined
  await assert.rejects(api.addWithAgentInstructions(create))
  owner = 'studio'
  await api.agentMarket(choice)
  await assert.rejects(api.addWithAgentInstructions(create))
  assert.equal(count, 0)
  for (result of [
    { name: 'wren', ok: true },
    { name: 'wren', soul_written: true },
    { name: 'wren', ok: true, soul_written: false },
    { name: 'ivy', ok: true, soul_written: true },
  ]) {
    create.review = (await api.reviewAgentInstructions(review)).review
    await assert.rejects(api.addWithAgentInstructions(create), /confirm/)
    await assert.rejects(api.addWithAgentInstructions(create), /changed/)
  }
  assert.equal(count, 4)
})
