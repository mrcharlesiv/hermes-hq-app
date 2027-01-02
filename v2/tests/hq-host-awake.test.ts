import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, realpathSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test, { type TestContext } from 'node:test'
import { setImmediate } from 'node:timers/promises'
import { GatewayAccounts } from '../electron/accounts'
import { HostActivity, quietLimit, runLimit } from '../electron/hqHost/awake'
import { HQHostService } from '../electron/hqHost/service'
import type { Driver, DriverEnd, Fields, RunInput } from '../electron/hqHost/types'
import { KeepAwake, WorkAwake } from '../electron/keepAwake'

const minute = 60_000

async function until(ready: () => unknown) {
  for (let i = 0; i < 4000; i++) {
    if (ready()) return
    await setImmediate()
  }
  assert.fail('The host did not reach the expected state')
}

/** Real service, SQLite, scheduling, approvals and in-process client. No desktop, network or installed agent. */
async function fixture(t: TestContext) {
  t.mock.timers.enable({ apis: ['Date', 'setTimeout', 'setInterval'], now: Date.UTC(2028, 1, 1, 12) })
  const home = realpathSync(mkdtempSync(join(tmpdir(), 'hq-awake-')))
  const root = join(home, 'data')
  mkdirSync(root)
  const cipher = {
    isEncryptionAvailable: () => true,
    encryptString: (text: string) => Buffer.from(text),
    decryptString: (bytes: Buffer) => bytes.toString(),
  }
  const calls: string[] = []
  const blocks = new KeepAwake({
    start: (kind) => calls.push(kind),
    stop: () => calls.push('stop'),
  })
  const state = { readOnly: false, battery: false, fail: false }
  const work = new WorkAwake(blocks, 'hq-bots', () => state.battery)
  const runs: { input: RunInput; finish: (end?: DriverEnd) => void }[] = []
  const driver: Driver = {
    id: 'codex',
    status: async () => ({ id: 'codex', name: 'Codex', kind: 'app', state: 'ready' }),
    models: async () => [{ id: 'sample', name: 'Sample', isDefault: true }],
    close: async () => {},
    run(input) {
      if (state.fail) throw Error('driver unavailable')
      const done = new Promise<DriverEnd>((resolve) => {
        runs.push({ input, finish: (end = { reason: 'done' }) => resolve(end) })
      })
      return { done }
    },
  }
  const service = new HQHostService({
    root,
    home,
    folders: join(home, 'Bots'),
    version: '2',
    cipher,
    accounts: new GatewayAccounts(root, cipher),
    readOnly: () => state.readOnly,
    environment: () => ({}),
    log() {},
    trash: async () => {},
    showItemInFolder() {},
    fetch: async () => {
      throw Error('offline')
    },
    apps: () => [driver],
    awake: (on) => work.working(on),
  })
  t.after(async () => {
    for (const run of runs) run.finish({ reason: 'stopped' })
    await service.close()
    work.close()
    rmSync(home, { recursive: true, force: true })
  })
  await service.request(
    { action: 'start', bot: { name: 'Otto', model: { provider: 'codex', model: 'sample' } } },
    async () => undefined,
  )
  const chat = service.client(() => {})
  await chat.roster({})
  await chat.open({ profile: 'otto' })
  const { request } = chat.tools('otto')
  const send = (id: string, sessionKey = 'agent:otto:main') =>
    request('chat.send', { sessionKey, message: 'Check the garden', idempotencyKey: id })
  return { service, chat, request, send, runs, calls, state, work }
}

const app = 'prevent-app-suspension'

test('a due isolated schedule starts at login without a client and releases on service disconnect', async (t) => {
  const { service, chat, request, calls, runs } = await fixture(t)
  await request('cron.add', {
    name: 'Garden',
    agentId: 'otto',
    enabled: true,
    schedule: { kind: 'every', everyMs: 60 * minute },
    sessionTarget: 'isolated',
    payload: { kind: 'agentTurn', message: 'Check the garden' },
  })
  chat.close()
  await service.stop()
  t.mock.timers.tick(5 * 60 * minute)
  assert.deepEqual(calls, [])
  service.launch()
  await until(() => runs.length)
  assert.match(runs[0].input.sid, /^agent:otto:cron:/)
  assert.deepEqual(calls, [app])
  const stop = service.stop()
  assert.deepEqual(calls, [app, 'stop'], 'released before asynchronous cleanup')
  await until(() => runs[0].input.signal.aborted)
  runs[0].input.emit({ type: 'text', delta: 'Late' })
  runs[0].finish({ reason: 'stopped' })
  await stop
  service.launch()
  assert.deepEqual(calls, [app, 'stop'])
  assert.equal(runs.length, 1, 'no replay or extra model calls')
})

test('a hidden task and a concurrent reply share one hold, excluding questions and approvals', async (t) => {
  const { service, request, calls, runs, send } = await fixture(t)
  const { task } = (await request('tasks.create', {
    fields: { title: 'Garden', who: 'bot', bot: 'otto' },
  })) as { task: Fields }
  const key = 'agent:otto:task-' + task.id
  await request('sessions.create', { agentId: 'otto', key, hidden: true })
  await request('tasks.update', {
    id: task.id,
    rev: task.rev,
    fields: { chat: { profile: 'otto', session_id: key } },
  })
  assert.deepEqual(calls, [])
  await send('task', key)
  await until(() => runs.length === 1)
  await send('reply')
  await until(() => runs.length === 2)
  const { guard } = runs[0].input
  const approval = guard.approve({
    kind: 'command',
    title: 'Run a command',
    detail: 'npm test',
    command: 'npm test',
  })
  const question = guard.question([{ id: 'week', question: 'Which week?' }])
  assert.deepEqual(calls, [app])
  runs[1].finish({ reason: 'failed', error: { code: 'offline', message: 'Offline.' } })
  await until(() => service.working() === 1)
  assert.deepEqual(calls, [app, 'stop'])
  const { approvals } = (await request('exec.approval.list', {})) as { approvals: Fields[] }
  const { id, revision } = approvals[0]
  await request('approval.resolve', { id, revision, decision: 'deny' })
  assert.equal(await approval, 'deny')
  runs[0].input.emit({ type: 'thinking', delta: 'One' })
  assert.deepEqual(calls, [app, 'stop'], 'another question is open')
  const { questions } = (await request('question.list', {})) as { questions: Fields[] }
  await request('question.resolve', { id: questions[0].id, answers: { q1: ['June'] } })
  await question
  assert.deepEqual(calls, [app, 'stop', app])
  runs[0].finish()
  await until(() => !service.working())
  assert.deepEqual(calls, [app, 'stop', app, 'stop'])
})

test('a workflow waits unprotected, then runs without a window and stops before driver cleanup', async (t) => {
  const { chat, service, request, runs, calls } = await fixture(t)
  const agentId = 'otto'
  const change = (params: Fields) => request('hq.workflows.change', { agentId, ...params })
  const { id } = (await change({
    op: 'save',
    definition: {
      name: 'Garden',
      trigger: 'manual',
      delivery: 'chat',
      cron: '',
      sender: '',
      channel: '',
      steps: [{ botId: agentId, prompt: 'Check the garden', approval: true, contains: '' }],
    },
  })) as { id: string }
  const { runId } = (await change({ id, op: 'run', revision: 1 })) as { runId: string }
  await setImmediate()
  const { run } = (await request('hq.workflows.get', { id, agentId })) as { run: Fields }
  assert.equal(run.status, 'approval')
  assert.deepEqual(calls, [])
  await change({ id, op: 'approve', revision: 1, runId, version: run.version })
  await until(() => runs.length)
  const { input } = runs[0]
  assert.match(input.sid, /:cron:wf-step-/)
  chat.close()
  assert.deepEqual(calls, [app])
  const current = await service.request(
    { action: 'workflows', operation: 'get', params: { id, agentId } },
    async () => undefined,
  )
  await service.request(
    {
      action: 'workflows',
      operation: 'change',
      params: {
        op: 'stop',
        agentId,
        id,
        revision: 1,
        runId,
        version: current.workflows!.detail!.run!.version,
      },
    },
    async () => undefined,
  )
  assert.ok(input.signal.aborted)
  assert.deepEqual(calls, [app, 'stop'])
  input.emit({ type: 'text', delta: 'Late' })
  runs[0].finish({ reason: 'stopped' })
  await until(() => !service.working())
  assert.deepEqual(calls, [app, 'stop'])
})

test('progress only renews its own run, no traffic is generated to prove liveness', async (t) => {
  const { service, send, runs, calls, request, state } = await fixture(t)
  await send('slow')
  await until(() => runs.length === 1)
  t.mock.timers.tick(quietLimit - minute)
  await send('other', 'agent:otto:hq-side')
  await until(() => runs.length === 2)
  runs[0].input.emit({ type: 'notice', text: 'Waiting' })
  t.mock.timers.tick(minute)
  assert.deepEqual(calls, [app])
  runs[1].finish()
  await until(() => service.working() === 1)
  await request('sessions.list', {})
  assert.deepEqual(calls, [app, 'stop'])
  const { input } = runs[0]
  input.emit({ type: 'text', delta: 'Alive' })
  t.mock.timers.tick(quietLimit - 1)
  input.emit({ type: 'toolStart', id: 'one', name: 'check', input: {} })
  t.mock.timers.tick(1)
  assert.deepEqual(calls, [app, 'stop', app])
  t.mock.timers.tick(quietLimit - 1)
  assert.deepEqual(calls, [app, 'stop', app, 'stop'])
  assert.equal(input.signal.aborted, false)
  input.emit({ type: 'toolEnd', id: 'one', ok: true, output: 'Done' })
  state.readOnly = true
  service.halt()
  assert.ok(input.signal.aborted)
  assert.deepEqual(calls, [app, 'stop', app, 'stop', app, 'stop'])
  assert.equal(runs.length, 2)
})

test('a queued handoff and output cannot restart the battery limit, a thrown driver releases immediately', async (t) => {
  const { service, send, runs, calls, state } = await fixture(t)
  state.battery = true
  await send('one')
  await until(() => runs.length === 1)
  t.mock.timers.tick(9 * minute)
  await send('two')
  assert.equal(runs.length, 1)
  runs[0].finish()
  await until(() => runs.length === 2)
  assert.deepEqual(calls, [app])
  runs[1].input.emit({ type: 'text', delta: 'Hello' })
  t.mock.timers.tick(minute)
  runs[1].input.emit({ type: 'text', delta: ' again' })
  assert.deepEqual(calls, [app, 'stop'])
  runs[1].finish()
  await until(() => !service.working())
  state.fail = true
  await send('three')
  await until(() => !service.working())
  assert.deepEqual(calls, [app, 'stop', app, 'stop'])
})

test('suspend releases immediately, waking after silence needs fresh progress and never replays a run', async (t) => {
  const { service, send, work, runs, calls } = await fixture(t)
  await send('one')
  await until(() => runs.length)
  work.suspend(true)
  service.phoneSleep()
  assert.deepEqual(calls, [app, 'stop'])
  t.mock.timers.setTime(Date.now() + quietLimit + minute)
  service.phoneWake()
  work.suspend(false)
  assert.deepEqual(calls, [app, 'stop'])
  t.mock.timers.tick(3000)
  runs[0].input.emit({ type: 'text', delta: 'Still working' })
  assert.deepEqual(calls, [app, 'stop', app])
  const closing = service.close()
  assert.deepEqual(calls, [app, 'stop', app, 'stop'])
  runs[0].finish({ reason: 'stopped' })
  await closing
  assert.equal(runs.length, 1)
})

test('cancelling a pending request never reacquires the blocker during cleanup', async (t) => {
  const { send, request, runs, calls } = await fixture(t)
  await send('one')
  await until(() => runs.length)
  const pending = runs[0].input.guard.question([{ id: 'name', question: 'Which garden?' }])
  assert.deepEqual(calls, [app, 'stop'])
  await request('chat.abort', { sessionKey: runs[0].input.sid })
  await pending
  assert.equal(runs[0].input.signal.aborted, true)
  runs[0].input.emit({ type: 'thinking', delta: 'Late' })
  assert.deepEqual(calls, [app, 'stop'])
})

test('a hard deadline bounds even a noisy driver and closing invalidates every scope', (t) => {
  t.mock.timers.enable({ apis: ['setTimeout', 'Date'] })
  const events: boolean[] = []
  const activity = new HostActivity((on) => events.push(on))
  const first = activity.start(new AbortController().signal)!
  for (let at = 0; at < runLimit; at += minute) {
    first.progress()
    t.mock.timers.tick(minute)
  }
  first.progress()
  assert.deepEqual(events, [true, false])
  const next = activity.start(new AbortController().signal)!
  first.end()
  activity.close()
  next.progress()
  assert.equal(activity.start(new AbortController().signal), undefined)
  assert.deepEqual(events, [true, false, true, false])
})

test('a clock correction cannot strand a silent hold and abort invalidates late progress', (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  let now = runLimit
  t.mock.method(Date, 'now', () => now)
  const events: boolean[] = []
  const activity = new HostActivity((on) => events.push(on))
  const abort = new AbortController()
  const run = activity.start(abort.signal)!
  now = 0
  t.mock.timers.tick(quietLimit)
  assert.deepEqual(events, [true, false])
  run.progress()
  abort.abort()
  run.progress()
  assert.deepEqual(events, [true, false, true, false])
})
