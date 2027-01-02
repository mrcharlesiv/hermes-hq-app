import assert from 'node:assert/strict'
import { test } from 'node:test'
import { ViewingLease } from '../electron/viewing'
import type { GatewayHttp, HttpRequest } from '../electron/gatewayHttp'
import { viewingChats, viewingState } from '../src/viewing'
import { isForeground } from '../src/shared/notifications'
import type { State } from '../src/store'
import { createRemoteSession } from '../electron/remoteAuth'
import type { GuardedRequestInit } from '../electron/requestAdmission'

test('closed file metadata never suppresses a visible own chat in either gateway mode', () => {
  const metadata = { preview: { id: 'report', name: 'report.txt' }, viewer: { key: 'main', profile: 'jasper', photos: [] } }
  for (const id of ['', 'remote-own']) {
    for (const presentation of [false, true]) {
      const s = { ...state(), ...metadata, gatewayTabs: { id, presentation },
        allGatewaySections: [{ id, state: 'online' }] } as unknown as State
      assert.deepEqual(viewingChats(s, true), [A])
      // Retained file metadata never made the shared seen/sound predicate false.
      assert.equal(isForeground(s.key, s, true), true)
      assert.deepEqual(viewingChats({ ...s, modal: 'file' }, true), [])
      assert.equal(isForeground(s.key, { ...s, modal: 'file' }, true), false)
      assert.deepEqual(viewingChats({ ...s, modal: undefined }, true), [A])
      assert.equal(viewingState(s, true).reason, 'visible')
      assert.equal(viewingState(s, false).reason, 'no focus')
      assert.equal(viewingState({ ...s, modal: 'file' }, true).reason, 'covered')
      assert.equal(viewingState({ ...s, status: 'offline' }, true).reason, 'not online')
    }
  }
})

test('own source gates stay fail-closed for a missing, mismatched or offline directory', () => {
  const s = { ...state(), gatewayTabs: { id: 'remote-own', presentation: true } } as unknown as State
  for (const sections of [undefined, [], [{ id: '', state: 'online' }], [{ id: 'remote-own', state: 'offline' }]]) {
    const value = { ...s, allGatewaySections: sections } as State
    assert.deepEqual(viewingChats(value, true), [])
    assert.equal(viewingState(value, true).reason, 'not online')
  }
  const own = { ...s, allGatewaySections: [{ id: 'remote-own', state: 'online' }] } as State
  assert.deepEqual(viewingChats(own, true), [A])
  const task = { ...own, workspace: { page: 'tasks' }, panelChat: { key: 'main' } } as unknown as State
  assert.deepEqual(viewingChats(task, true), [A])
  assert.deepEqual(viewingChats({ ...task, panelChat: undefined }, true), [])
  for (const thread of [{ loading: true }, { error: 'failed' }, { storedId: undefined }, { subscriptionOnly: true as const }])
    assert.deepEqual(viewingChats({ ...own, threads: { main: { ...own.threads.main, ...thread } } }, true), [])
})

const A = { profile: 'jasper', session: 'chat-a' }
const B = { profile: 'scout', session: 'chat-b' }
const gate = () => { let release!: () => void; const promise = new Promise<void>(r => { release = r }); return { promise, release } }
const tick = () => new Promise<void>(r => setImmediate(r))
function fixture(block?: (q: HttpRequest) => Promise<void>) {
  const calls: HttpRequest[] = []
  let focused = true, owner = 'first-client'
  const http: GatewayHttp = async q => { calls.push(q); await block?.(q); return { ok: true } }
  const viewing = new ViewingLease(http, () => focused, () => owner)
  return { viewing, calls, focus: (v: boolean) => { focused = v }, owner: (v: string) => { owner = v } }
}
const puts = (calls: HttpRequest[]) => calls.filter(c => c.method === 'PUT').map(c => c.body)

test('specific stored chats report without APNs registration; heartbeat and withdrawal share device IDs', async () => {
  const { viewing, calls } = fixture()
  await viewing.update([A, B])
  await viewing.update([A, B])
  await viewing.update()
  assert.deepEqual(puts(calls), [A, B, A, B].map(c => ({ ...c, ttl: 45 })))
  assert.ok(calls.every(c => c.profile === 'default' && !c.query && c.path.startsWith('/api/plugins/hermes-hq-push/viewing/')))
  assert.equal(calls[0].path, calls[2].path)
  assert.notEqual(calls[0].path, calls[1].path)
  assert.deepEqual(calls.filter(c => c.method === 'DELETE').map(c => c.path), [calls[0].path, calls[1].path])
})

test('delayed DELETE A → B → A fences B and rechecks the visible target after await', async () => {
  const deleted = gate()
  let blocked = true
  const f = fixture(async q => { if (q.method === 'DELETE' && blocked) { blocked = false; await deleted.promise } })
  await f.viewing.update([A])
  const b = f.viewing.update([B])
  await tick()
  const a = f.viewing.update([A])
  deleted.release()
  await Promise.all([a, b])
  assert.deepEqual(puts(f.calls), [A, A].map(c => ({ ...c, ttl: 45 })))
})

test('background during DELETE prevents the pending next chat PUT', async () => {
  const deleted = gate()
  const f = fixture(async q => { if (q.method === 'DELETE') await deleted.promise })
  await f.viewing.update([A])
  const next = f.viewing.update([B])
  await tick()
  f.focus(false)
  deleted.release()
  await next
  assert.equal(puts(f.calls).length, 1)
})

test('retirement fences pending B synchronously and waits for withdrawal before the client closes', async () => {
  const deleted = gate()
  const f = fixture(async q => { if (q.method === 'DELETE') await deleted.promise })
  await f.viewing.update([A])
  const b = f.viewing.update([B])
  await tick()
  let retired = false
  const end = f.viewing.retire().then(() => { retired = true })
  await tick()
  assert.equal(retired, false)
  deleted.release()
  await Promise.all([b, end])
  await f.viewing.update([B])
  assert.equal(retired, true)
  assert.equal(puts(f.calls).length, 1)
})

test('a PUT overtaken by retirement is still withdrawn, including a lost response', async () => {
  for (const lost of [false, true]) {
    const sent = gate(), deleted = gate()
    const f = fixture(async q => {
      if (q.method === 'PUT') { await sent.promise; if (lost) throw Error('lost response') }
      if (q.method === 'DELETE') await deleted.promise
    })
    const put = f.viewing.update([A])
    await tick()
    let retired = false
    const end = f.viewing.retire().then(() => { retired = true })
    assert.equal(f.calls[0].current!(), false)
    sent.release()
    await tick()
    assert.equal(f.calls.at(-1)?.method, 'DELETE')
    assert.equal(retired, false)
    deleted.release()
    await Promise.all([put, end])
  }
})

test('a replacement owner never inherits pending reports or sends an old DELETE with new credentials', async () => {
  const sent = gate()
  const f = fixture(async q => { if (q.method === 'PUT') await sent.promise })
  const put = f.viewing.update([A])
  await tick()
  f.owner('replacement-client')
  assert.equal(f.calls[0].current!(), false)
  const end = f.viewing.retire()
  sent.release()
  await Promise.all([put, end])
  assert.equal(f.calls.length, 1)
  const replacement = new ViewingLease(async () => ({ ok: true }), () => true, () => 'replacement-client')
  await replacement.update([A])
  await replacement.retire()
})

test('unfocused and malformed targets never PUT; missing add-ons do not block the conversation', async () => {
  const f = fixture()
  f.focus(false)
  await f.viewing.update([A])
  assert.equal(f.calls.length, 0)
  assert.throws(() => f.viewing.update([{ profile: '*', session: '*' }]))
  const absent = new ViewingLease(async () => { throw Error('404') }, () => true, () => 'client')
  await absent.update([A])
  await absent.retire()
})

test('removing a closed account during retirement is best effort, not an unhandled rejection', async () => {
  const sent = gate()
  const calls: HttpRequest[] = []
  let removed = false
  const viewing = new ViewingLease(async q => { calls.push(q); await sent.promise; return {} }, () => true,
    () => { if (removed) throw Error('Account removed'); return 'first-client' })
  const put = viewing.update([A])
  await tick()
  removed = true
  const end = viewing.retire()
  sent.release()
  await Promise.all([put, end])
  assert.equal(calls.length, 1)
})

function state() {
  return { status: 'online', host: {}, key: 'main', active: 'jasper', prefs: { compact: false },
    bots: [{ id: 'jasper' }, { id: 'scout' }],
    threads: { main: { profile: 'jasper', sid: 'runtime-a', storedId: 'chat-a' },
      side: { profile: 'scout', sid: 'runtime-b', storedId: 'chat-b' } } } as unknown as State
}
test('production selector shares local notification visibility and uses stored IDs, never draft or subscription-only chats', () => {
  const s = state()
  assert.deepEqual(viewingChats(s, true), [A])
  assert.deepEqual(viewingChats(s, false), [])
  for (const extra of [{ workspace: 'sessions' }, { modal: 'settings' }, { gatewayOpen: true },
    { noChat: true }, { sidebarOpen: true, sessionPanel: 'collapsed' }, { host: { readOnly: true } },
    { host: { engine: 'openclaw' } }, { status: 'offline' }]) {
    assert.deepEqual(viewingChats({ ...s, ...extra } as State, true), [])
  }
  assert.deepEqual(viewingChats({ ...s, reply: { key: 'side' } } as State, true), [A, B])
  for (const extra of [{ loading: true }, { error: 'failure' }, { cachedAt: 123 }, { storedId: undefined }]) {
    assert.deepEqual(viewingChats({ ...s, threads: { ...s.threads, main: { ...s.threads.main, ...extra } } }, true), [])
  }
  assert.deepEqual(viewingChats({ ...s, reply: { key: 'main' } } as State, true), [A])
  assert.deepEqual(viewingChats({ ...s, modal: 'linkedChat' }, true), [])
  assert.deepEqual(viewingChats({ ...s, threads: { ...s.threads, main: { ...s.threads.main, subscriptionOnly: true } } }, true), [])
})

test('a remote cookie queue re-samples current visibility immediately before the PUT leaves the process', async t => {
  const first = gate(), started = gate()
  const calls: string[] = []
  t.mock.method(globalThis, 'fetch', async (url: string) => {
    calls.push(url)
    if (url.endsWith('/api/slow')) { started.release(); await first.promise }
    return Response.json({ ok: true })
  })
  const session = createRemoteSession({ base: 'https://studio.example.invalid', cookies: { hermes_session_at: 'fixture-cookie' },
    userId: '42', accessToken: '', refreshToken: '', obtainedAt: 0, expiresAt: 0 }, async () => {})
  const slow = session.authenticatedFetch('/api/slow')
  await started.promise
  let visible = true
  const init: GuardedRequestInit = { method: 'PUT', body: '{}', current: () => visible }
  const pending = session.authenticatedFetch('/api/plugins/hermes-hq-push/viewing/desktop-fixture', init)
  visible = false
  first.release()
  await slow
  await assert.rejects(pending)
  assert.equal(calls.length, 1)
})

test('embedded presentation selects only its visible owner even when the host is offline', () => {
  const s = state()
  const linked = {
    profile: 'jasper',
    session: 'same-session',
    linked: {
      token: 'fixture',
      scope: 'scope',
      owner: { account: 'B', generation: '1', bot: 'jasper', session: 'same-session' },
    },
  }
  const embedded = {
    ...s,
    gatewayTabs: { id: 'A', presentation: true },
    allGatewayTarget: { target: { id: 'B' } },
    allGatewaySections: [
      { id: 'A', state: 'online' },
      { id: 'B', state: 'online' },
    ],
    linkedViewing: linked,
  } as unknown as State
  assert.deepEqual(viewingChats(embedded, true), [linked])
  assert.deepEqual(viewingChats({ ...embedded, status: 'offline' }, true), [linked])
  for (const extra of [
    { modal: 'settings' },
    { workspace: 'sessions' },
    { sidebarOpen: true, sessionPanel: 'collapsed' },
    { gatewayOpen: true },
    { noChat: true },
    { manage: true },
    { linkedViewing: undefined },
    {
      allGatewaySections: [
        { id: 'A', state: 'online' },
        { id: 'B', state: 'offline' },
      ],
    },
  ])
    assert.deepEqual(viewingChats({ ...embedded, ...extra } as State, true), [])
  assert.deepEqual(viewingChats({ ...embedded, allGatewayTarget: undefined }, true), [A])
  assert.deepEqual(
    viewingChats({ ...embedded, allGatewayTarget: undefined, allGatewaySections: [] }, true),
    [],
  )
})

test('linked modal uses the same selector and never reports its duplicate host chat', () => {
  const s = state()
  const linked = {profile:'jasper',session:'same-session',linked:{token:'fixture',scope:'scope',
    owner:{account:'B',generation:'1',bot:'jasper',session:'same-session'}}}
  const covered = {...s,modal:'linkedChat',linkedViewing:linked} as State
  assert.deepEqual(viewingChats(covered,true),[linked])
  assert.deepEqual(viewingChats({...covered,gatewayOpen:true},true),[])
  assert.deepEqual(viewingChats(covered,false),[])
  assert.deepEqual(viewingChats({...covered,linkedViewing:undefined},true),[])
  assert.deepEqual(viewingChats({...s,linkedViewing:linked},true),[A])
})
