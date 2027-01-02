import test from 'node:test'
import assert from 'node:assert/strict'
import { clawSection } from '../electron/clawSections'
import { canOpenAgent, canReadClawSection } from '../src/shared/availability'
import type { HostInfo } from '../src/shared/types'
import { workbench } from './support/claw-tools'

test('history, empty queues, failed reads and partial approval lists stay distinct', async () => {
  const a = workbench({ 'approval.history': () => ({ items: [{ id: 'decision-one', title: 'Previous decision' }] }) })
  const history = await a.open('decisions')
  assert.match(JSON.stringify(history), /Current approvals can’t be checked/)
  assert.doesNotMatch(JSON.stringify(history), /Nothing awaiting approval/)
  assert.match(JSON.stringify(await a.visit(history, 'View decisions')), /Previous decision/)
  a.methods['exec.approval.list'] = () => ({ pending: [] })
  assert.match(JSON.stringify(await a.open('decisions')), /Nothing awaiting approval/)
  a.methods['exec.approval.list'] = () => ({})
  const missing = JSON.stringify(await a.open('decisions'))
  assert.match(missing, /Couldn’t check current approvals/)
  assert.doesNotMatch(missing, /Nothing awaiting approval/)
  a.methods['exec.approval.list'] = () => { throw Error('Request timed out') }
  a.methods['plugin.approval.list'] = () => ({ items: [] })
  const partial = JSON.stringify(await a.open('decisions'))
  assert.match(partial, /Some approval queues couldn’t be checked/)
  assert.match(partial, /Request timed out/)
  assert.doesNotMatch(partial, /Nothing awaiting approval/)
  a.methods['plugin.approval.list'] = () => ({ approvals: [{ id: 'one', title: 'Print a proof' }] })
  const mixed = JSON.stringify(await a.open('decisions'))
  assert.match(mixed, /Print a proof/)
  assert.match(mixed, /Some approval queues couldn’t be checked/)
  a.methods['exec.approval.list'] = () => ({ items: [] })
  const active = JSON.stringify(await a.open('decisions'))
  assert.match(active, /Print a proof/)
  assert.doesNotMatch(active, /Nothing awaiting approval|couldn’t be checked/)
  a.service.clear()
})

test('optional panels explain unavailable reads and only report empty lists after a successful response', async () => {
  const a = workbench({})
  const first = await a.open('questions')
  assert.equal(first.empty?.unavailable, true)
  assert.match(first.empty!.title, /check for questions/)
  assert.equal(first.refreshAfter, undefined)
  assert.equal((await a.open('dashboards')).empty?.unavailable, true)
  assert.equal(a.calls.length, 0)
  a.methods['config.get'] = () => { throw Error('Request timed out') }
  const failed = await a.open('providers')
  assert.match(failed.empty!.title, /requested data/)
  assert.equal(failed.empty?.unavailable, undefined)
  a.state.epoch = 'new connection'
  a.methods['question.list'] = () => ({ questions: [] })
  const next = (await a.service.run({ profile: a.profile, action: 'refresh', page: first.id })).panel!
  assert.match(JSON.stringify(next), /No questions waiting/)
  assert.ok(next.refreshAfter)
  a.methods['question.list'] = () => ({})
  await assert.rejects(a.open('questions'), /question list/)
  a.methods['question.list'] = () => { throw Error('Request timed out') }
  await assert.rejects(a.open('questions'), /timed out/)
  a.methods['users.list'] = () => ({ users: [] })
  await assert.rejects(a.open('members'), /user list/)
  a.methods['users.list'] = () => ({ profiles: [] })
  assert.equal((await a.open('members')).empty?.title, 'No gateway users listed.')
  a.service.clear()
})

test('unavailable OpenClaw reads leave direct destinations reachable and mixed panels intact', () => {
  const sectionReads = {
    devices: false, logs: false, models: false, voice: false, board: false,
    configuration: false, labs: false, search: false, secrets: false,
  }
  const host = { engine: 'openclaw', clawCatalogs: {
    usage: false, channels: false, agentFiles: false, memory: false, sectionReads,
    skills: false, skillSearch: false, skillTools: false, plugins: false, pluginBrowse: false, pluginPages: false,
  } } as HostInfo
  for (const key of [
    'devices', 'logs', 'models', 'voice', 'board', 'configuration', 'labs', 'search',
    'secrets', 'usage', 'files', 'memory', 'channels',
  ] as const) {
    assert.equal(canOpenAgent(host, 'system', key), true, key)
    assert.equal(canReadClawSection(host, key), false, key)
  }
  for (const key of ['providers', 'channelManager', 'memorySettings', 'agentFiles', 'approvals'] as const)
    assert.equal(canReadClawSection(host, key), true, key)
})

test('quick views separate missing data, an explicit failure, a timeout and a successful empty list', async () => {
  const q = { profile: 'otto', section: 'skills' } as const
  assert.deepEqual(await clawSection(async () => ({ skills: [] }), q), [])
  await assert.rejects(clawSection(async () => ({}), q), /requested data/)
  await assert.rejects(clawSection(async () => ({ ok: false, skills: [] }), q), /requested data/)
  await assert.rejects(clawSection(async () => { throw Error('Request timed out') }, q), /timed out/)
})

test('the installed plugin view omits suggestions while keeping legacy entries', async () => {
  const plugins = [{ id: 'ink', installed: false }, { id: 'paper', installed: true }, { id: 'binding' }]
  const items = await clawSection(async () => ({ plugins }), { profile: 'studio', section: 'plugins' })
  assert.deepEqual(
    items.map((item) => item.name),
    ['paper', 'binding'],
  )
})
test('OpenClaw file reads require a listed Markdown file and a scoped agent', async () => {
  const calls: string[] = []
  const read = async (method: string, params?: Record<string, unknown>) => {
    calls.push(method)
    assert.equal(params?.agentId, 'studio')
    return method === 'agents.files.list'
      ? { files: [{ name: 'SOUL.md' }, { name: '../bad.md' }, { name: '.env' }] }
      : { file: { name: 'SOUL.md', content: 'token=hidden-value' } }
  }
  const q = { profile: 'studio', section: 'files' } as const
  await assert.rejects(clawSection(read, { ...q, query: '../bad.md' }))
  assert.equal(calls.length, 1)
  assert.deepEqual(await clawSection(read, { ...q, query: 'SOUL.md' }), [
    { name: 'SOUL.md', detail: 'token=[redacted]' },
  ])
  assert.deepEqual(calls, ['agents.files.list', 'agents.files.list', 'agents.files.get'])
})
test('OpenClaw device projection excludes tokens and Hermes maintenance is scoped to Hermes', async () => {
  const rows = await clawSection(async () => ({ paired: [{ displayName: 'Office', tokens: ['private'] }] }), {
    profile: 'demo',
    section: 'devices',
  })
  assert.deepEqual(rows, [{ name: 'Office', detail: '' }])
  const host = { gatewayName: 'Test', engine: 'openclaw' } as HostInfo
  assert.equal(canOpenAgent(host, 'system', 'maintenance'), false)
  assert.equal(canOpenAgent(host, 'system', 'files'), true)
  assert.equal(canOpenAgent({ gatewayName: 'Remote' } as HostInfo, 'system', 'maintenance'), true)
})
test('the job list says when the gateway turned a job off', async () => {
  const autoDisabled = { reason: 'schedule-errors', consecutiveErrors: 3 }
  const jobs = [
    { id: 'a', name: 'Brief', enabled: false, state: { autoDisabled } },
    { id: 'b', name: 'Notes', enabled: false, state: {} },
  ]
  assert.deepEqual(await clawSection(async () => ({ jobs }), { profile: 'studio', section: 'jobs' }), [
    { name: 'Brief', detail: 'Paused · Turned off by the gateway after 3 schedule errors' },
    { name: 'Notes', detail: 'Paused' },
  ])
})

test('agent-scoped sections reject mismatched, empty or null agentId and drop foreign rows', async () => {
  for (const badAgent of ['other', '', null]) {
    await assert.rejects(
      clawSection(async () => ({ agentId: badAgent, skills: [{ name: 'ok' }] }), { profile: 'studio', section: 'skills' }),
      /changed/,
    )
    await assert.rejects(
      clawSection(async () => ({ agentId: badAgent, results: [{ path: 'a.md', snippet: 'x' }] }), {
        profile: 'studio',
        section: 'memory',
        query: 'note',
      }),
      /changed/,
    )
    await assert.rejects(
      clawSection(async () => ({ agentId: badAgent, content: 'dream' }), { profile: 'studio', section: 'dreams' }),
      /changed/,
    )
    await assert.rejects(
      clawSection(async () => ({ agentId: badAgent, files: [{ name: 'SOUL.md' }] }), { profile: 'studio', section: 'files' }),
      /changed/,
    )
    await assert.rejects(
      clawSection(
        async (method) =>
          method === 'agents.files.list'
            ? { files: [{ name: 'SOUL.md' }] }
            : { file: { name: 'SOUL.md', agentId: badAgent, content: 'secret' } },
        { profile: 'studio', section: 'files', query: 'SOUL.md' },
      ),
      /changed/,
    )
  }
  assert.deepEqual(
    await clawSection(
      async () => ({
        skills: [
          { name: 'mine', agentId: 'studio' },
          { name: 'foreign', agentId: 'other' },
          { name: 'empty', agentId: '' },
          { name: 'nul', agentId: null },
        ],
      }),
      { profile: 'studio', section: 'skills' },
    ),
    [{ name: 'mine', detail: '' }],
  )
  assert.deepEqual(
    await clawSection(
      async () => ({
        results: [
          { path: 'mine.md', snippet: 'ok' },
          { path: 'foreign.md', agentId: 'other', snippet: 'no' },
          { path: 'empty.md', agentId: '', snippet: 'no' },
        ],
      }),
      { profile: 'studio', section: 'memory', query: 'ok' },
    ),
    [{ name: 'mine.md', detail: 'ok' }],
  )
  assert.deepEqual(
    await clawSection(
      async () => ({
        files: [
          { name: 'SOUL.md' },
          { name: 'FOREIGN.md', agentId: 'other' },
          { name: 'EMPTY.md', agentId: null },
        ],
      }),
      { profile: 'studio', section: 'files' },
    ),
    [{ name: 'SOUL.md', detail: '', file: 'SOUL.md' }],
  )
})
