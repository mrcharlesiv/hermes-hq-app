import assert from 'node:assert/strict'
import test from 'node:test'

// The store reads these at import time. Every name and message is fictional.
const saved = new Map<string, string>()
const storage = {
  getItem: (k: string) => saved.get(k) ?? null,
  setItem(k: string, v: string) {
    saved.set(k, String(v))
    Object.defineProperty(storage, k, { value: String(v), enumerable: true, configurable: true })
  },
  removeItem(k: string) {
    saved.delete(k)
    delete (storage as Record<string, unknown>)[k]
  },
}
for (const k of Object.keys(storage)) Object.defineProperty(storage, k, { enumerable: false })
type Reply = (method: string, params: never) => Promise<unknown>
let call: Reply = async () => undefined
let rpc: (profile: string, method: string, params: never) => Promise<unknown> = async () => ({})
const page = Object.assign(globalThis, {
  localStorage: storage as unknown as Storage,
  hq: {
    call: (method: string, params: never) => call(method, params),
    rpc: (profile: string, method: string, params: never) => rpc(profile, method, params),
    windowAction: async () => undefined,
  },
  innerWidth: 1280,
  matchMedia: () => ({ matches: false, addEventListener() {} }),
  requestAnimationFrame: (f: () => void) => setTimeout(f, 0),
  document: {
    querySelector: () => null, querySelectorAll: () => [], getElementById: () => null, activeElement: null,
    hasFocus: () => true, visibilityState: 'visible', addEventListener() {}, documentElement: { dataset: {}, style: {} },
  },
})
Object.assign(page, { window: page })
const { set, earlier, loadChat, loadRoster, cancelSetup, discardFailed, markSeen, receive, send, setDraft, startDraft, syncGroups, update, useHQ } =
  await import('../src/store')
type State = ReturnType<typeof useHQ.getState>

const settle = (ms = 20) => new Promise((done) => setTimeout(done, ms))
const state = () => useHQ.getState()
const thread = (key = state().key) => state().threads[key]
function reset() {
  // Clear the conversation state, not the identity of this window.
  for (const k of [...saved.keys()]) if (k !== 'hq.chat-draft.partition.v1') storage.removeItem(k)
  call = async () => undefined
  rpc = async () => ({})
  set({
    status: 'online',
    host: { engine: 'hermes', gatewayId: 'studio', pluginAccountScope: 'fixture' } as unknown as State['host'],
    bots: [{ id: 'atlas', name: 'Atlas' }, { id: 'default', name: 'Hermes' }] as unknown as State['bots'],
    threads: {},
    key: '',
  })
}
async function draft(text = '') {
  startDraft('atlas')
  await settle()
  if (text) {
    setDraft(text, state().key)
    await settle(600)
  }
  return state().key
}
const opened = { profile: 'atlas', sid: 's1', rows: [], prompts: [], queued: [], running: false, files: [] }

test('activity alone cannot resurrect a seen reply during an hour of failed read marks', async () => {
  reset()
  const { hasUnread } = await import('../src/store')
  const prefs = { ...state().prefs, unread: [], seen: { atlas: 1000 }, readMarks: {
    atlas: { sid: 's1', watermark: 200, owed: { through: 1000, unread: false } },
  } }
  for (let minute = 1; minute <= 60; minute++) {
    const bot = { ...state().bots[0], session: 's1', lastActive: minute * 60000 }
    assert.equal(hasUnread(bot, prefs), false)
    assert.equal(hasUnread({ ...bot, unreadAt: 900 }, prefs), false)
    assert.equal(hasUnread({ ...bot, unreadAt: 8000 }, prefs), true)
  }
})

for (const front of [true, false]) for (const audience of [false, true])
  test(`audience outage, foreground=${front}, to person=${audience}`, async () => {
    reset()
    const { emptyThread } = await import('../src/shared/messages')
    const key = 'atlas::'
    useHQ.setState(s => ({ key: front ? key : 'default::', active: front ? 'atlas' : 'default', noChat: false,
      modal: undefined, workspace: undefined, prefs: { ...s.prefs, notifications: false, unread: [], seen: {} },
      threads: { [key]: { ...emptyThread('atlas'), sid: 's1', loading: false } } }))
    let checks = 0
    call = async method => {
      if (method === 'replyAudience') {
        if (++checks === 1) throw Error('Disconnected')
        return audience
      }
      if (method === 'open') return opened
    }
    const chat = { kind: 'chat' as const, profile: 'atlas', sid: 's1', run: 'other' }
    receive({ ...chat, type: 'message.start', payload: {} })
    receive({ ...chat, type: 'message.complete', payload: { text: 'Drawing ready', status: 'completed' } })
    await settle()
    assert.deepEqual(state().prefs.unread, [])
    await settle(1150)
    assert.equal(checks, 2)
    assert.deepEqual(state().prefs.unread, audience && !front ? ['atlas'] : [])
  })

for (const online of [true, false]) test(`All Gateways: a Bot DM stays quiet, own section online=${online}`, async () => {
  reset()
  const { emptyThread } = await import('../src/shared/messages')
  const { isForeground } = await import('../src/shared/notifications')
  const key = 'atlas::'
  useHQ.setState(s => ({ key, active: 'atlas', noChat: false, modal: undefined, workspace: undefined,
    gatewayTabs: { id: 'one', presentation: true } as never,
    allGatewaySections: (online ? [{id:'one', state:'online'}] : []) as never,
    prefs: { ...s.prefs, notifications: false, unread: [], seen: {atlas: 10} },
    threads: { [key]: { ...emptyThread('atlas'), sid: 's1', loading: false } } }))
  try {
    assert.equal(isForeground(key, state(), true), online)
    let checked = 0
    call = async method => {
      if (method === 'replyAudience') { checked++; return 'withheld' }
      if (method === 'open') return opened
    }
    const chat = { kind: 'chat' as const, profile: 'atlas', sid: 's1', run: 'other' }
    receive({ ...chat, type: 'message.start', payload: {} })
    receive({ ...chat, type: 'message.complete', payload: { text: 'Drawing ready', status: 'completed' } })
    await settle()
    assert.equal(checked, 1)
    assert.deepEqual(state().prefs.unread, [])
    assert.ok(!thread(key).rows.some(row => row.text === 'Drawing ready'))
  } finally { useHQ.setState({ gatewayTabs: undefined, allGatewaySections: undefined }) }
})

test('an accepted request survives a delayed page before its reply and reconciles by admission, not text', async () => {
  reset()
  const key = await draft('Continue')
  update(key, { sid: 's1', requested: 's1', generation: 1, epoch: 'one' })
  const reply = { id: 'row:12', role: 'assistant' as const, text: 'Checking the samples', time: 12, run: 'r1' }
  let rows: State['threads'][string]['rows'] = [reply]
  let release: (() => void) | undefined
  call = async (method) => {
    if (method === 'send') return { status: 'accepted', sid: 's1', run: 'r1', generation: 1 }
    if (method === 'open') {
      await new Promise<void>(done => { release = done })
      return { ...opened, rows, running: true, generation: 1, epoch: 'one' }
    }
  }
  await send(undefined, false, undefined, key)
  const sent = thread(key).rows.find(m => m.role === 'user')!
  const refresh = loadChat(key, true)
  await settle()
  release!()
  await refresh
  assert.deepEqual(thread(key).rows.map(m => m.text), ['Continue', reply.text])
  const stored = { id: 'row:11', role: 'user' as const, text: sent.text, run: sent.run, time: 11 }
  rows = [stored, reply]
  const fresh = loadChat(key, true)
  await settle()
  release!()
  await fresh
  assert.deepEqual(thread(key).rows.map(m => m.id), ['row:11', 'row:12'])
})

test('two identical accepted requests are reconciled independently and a removed local row is never resurrected', async () => {
  reset()
  const key = await draft('Continue')
  update(key, { sid: 's1', requested: 's1', generation: 1 })
  let admission = 0
  let pageRows: State['threads'][string]['rows'] = []
  call = async method => {
    if (method === 'send') return { status: 'accepted', sid: 's1', run: 'r' + ++admission, generation: 1 }
    if (method === 'open') return { ...opened, generation: 1, rows: pageRows }
  }
  await send(undefined, false, undefined, key)
  const first = thread(key).rows[0]
  update(key, { running: false, draft: 'Continue' })
  await send(undefined, false, undefined, key)
  const second = thread(key).rows[1]
  const storedFirst = { id: 'row:11', role: 'user' as const, text: first.text, run: first.run, time: first.time }
  const storedSecond = { id: 'row:12', role: 'user' as const, text: second.text, run: second.run, time: second.time }
  pageRows = [storedFirst]
  await loadChat(key, true)
  assert.deepEqual(thread(key).rows.map(m => m.run), ['r1', 'r2'])
  assert.deepEqual(thread(key).rows.map(m => m.id), ['row:11', second.id])
  pageRows = [storedFirst, storedSecond]
  await loadChat(key, true)
  await loadChat(key, true)
  assert.deepEqual(thread(key).rows.map(m => m.id), ['row:11', 'row:12'])
  // Rewind/edit/queue cancellation remove rows in the store, not in a second
  // retention cache. A later old empty page must not bring them back.
  update(key, { rows: [] })
  pageRows = []
  await loadChat(key, true)
  assert.deepEqual(thread(key).rows, [])
})

test('a group retains its accepted event until the delayed log contains that exact event id', async () => {
  reset()
  const base = thread(await draft())
  const key = 'room:r::main'
  useHQ.setState({ key, threads: { [key]: { ...base, profile: 'room:r', sid: 'r', requested: undefined,
    draft: 'Continue', loading: false, generation: 0 } } })
  let id = ''
  let stored = false
  call = async (method, payload) => {
    if (method === 'sendGroup') { id = (payload as { id: string }).id; return { accepted: true } }
  }
  rpc = async (_profile, method) => {
    if (method === 'groups.state') return { room: { room_id: 'r', name: 'Studio', latest_seq: stored ? 1 : 0, revision: 1, members: [] },
      driver_status: { working: false, pending_actions: [] } }
    if (method === 'groups.capabilities') return { methods: [] }
    return { latest_seq: stored ? 1 : 0, has_more: false, events: stored ? [{ seq: 1, event_id: id,
      kind: 'message.user', created_at: 1700000000, actor: { kind: 'user', id: 'reader' }, payload: { text: 'Continue' } }] : [] }
  }
  await send(undefined, false, undefined, key)
  await settle(60)
  assert.deepEqual(thread(key).rows.map(m => m.id), [id])
  assert.equal(thread(key).rows[0].delivery, undefined)
  stored = true
  await loadChat(key, true)
  assert.deepEqual(thread(key).rows.map(m => m.id), [id])
  assert.equal(thread(key).rows[0].time, 1700000000000)
})

test('a first draft send follows its assigned session without losing its retained request', async () => {
  reset()
  const draftKey = await draft('First sample')
  call = async method => {
    if (method === 'send') return { status: 'accepted', sid: 's1', run: 'first', generation: 1 }
    if (method === 'open') return { ...opened, generation: 1,
      rows: [{ id: 'row:2', role: 'assistant', text: 'Checking', run: 'first', time: 2 }] }
  }
  await send(undefined, false, undefined, draftKey)
  const key = state().key
  assert.notEqual(key, draftKey)
  assert.equal(thread(key).sid, 's1')
  await loadChat(key, true)
  assert.deepEqual(thread(key).rows.map(m => m.text), ['First sample', 'Checking'])
})

test('retained requests do not cross a gateway/account replacement or a compacted session', async () => {
  for (const change of ['gateway', 'scope', 'account', 'session', 'compaction', 'generation'] as const) {
    reset()
    const key = await draft('Continue')
    update(key, { sid: 's1', requested: 's1', generation: 1, storedId: 'original' })
    let page = { ...opened, generation: 1, storedId: 'original' }
    call = async method => {
      if (method === 'send') return { status: 'accepted', sid: 's1', run: 'r1', generation: 1 }
      if (method === 'open') return page
    }
    await send(undefined, false, undefined, key)
    if (change === 'gateway') useHQ.setState({ host: { ...state().host, gatewayId: 'another' } as State['host'] })
    if (change === 'scope') useHQ.setState({ host: { ...state().host, pluginAccountScope: 'another' } as State['host'] })
    if (change === 'account') useHQ.setState({ host: { ...state().host, account: { user: 'another', provider: 'fixture' } } as State['host'] })
    if (change === 'session') page = { ...page, sid: 'other' }
    if (change === 'compaction') page = { ...page, storedId: 'compacted' }
    if (change === 'generation') page = { ...page, generation: 2 }
    await loadChat(key, true)
    assert.deepEqual(thread(key).rows, [], change)
  }
})

test('a failed Try again shows its error when the connection reports offline first', async () => {
  reset()
  const base = thread(await draft())
  const key = 'atlas::main'
  for (const mode of ['retry', 'start'] as const) {
    useHQ.setState({ key, threads: { [key]: { ...base, requested: undefined, sid: undefined, error: 'First failure', loading: false } } })
    call = async (method) => {
      if (method !== 'open') return
      receive({ kind: 'connection', profile: 'atlas', state: 'offline' })
      await settle()
      throw Error('Hermes could not start')
    }
    await loadChat(key, false, mode)
    assert.equal(thread(key).loading, false)
    assert.equal(thread(key).error, 'Hermes could not start')
  }
})

test('retrying a failed first message does not leave its text in New chat', async () => {
  reset()
  const key = await draft('Order the brass samples')
  let fail = true
  call = async (method) => {
    if (method === 'open') return opened
    if (method !== 'send') return
    if (!fail) return { status: 'accepted', sid: 's1', run: 'r1' }
    fail = false
    return { status: 'unknown', sid: '', run: '', failure: { stage: 'refused', retry: false, reason: 'Please try again' } }
  }
  await send(undefined, false, undefined, key)
  const failed = thread(key).rows.find((m) => m.delivery === 'failed')
  assert.ok(failed)
  assert.match(key,/^atlas::draft-v2:/)
  assert.equal(saved.get('hq.draft:atlas::draft-new'), '"Order the brass samples"')
  await send(undefined, false, failed.id, key)
  await settle()
  await draft()
  assert.equal(thread().draft, '')
})

test('dismissing a failed quoted reply clears only the saved draft that supplied it', async () => {
  for (const replacement of ['', 'A newer note']) {
    reset()
    const key = await draft('Order the brass samples')
    update(key, { quoted: { id: 'row:1', role: 'assistant', text: 'What next?', time: 1 } })
    call = async (method) => {
      if (method === 'send') return { status: 'unknown', sid: '', run: '', failure: { stage: 'refused', retry: false, reason: 'Please try again' } }
    }
    await send(undefined, false, undefined, key)
    const failed = thread(key).rows.find((m) => m.delivery === 'failed')
    assert.ok(failed)
    // The quote travels beside the words, so the saved text is only what was typed.
    assert.equal(failed.text, 'Order the brass samples')
    assert.equal(failed.replyContext?.text, 'What next?')
    if (replacement) storage.setItem('hq.draft:atlas::draft-new', JSON.stringify(replacement))
    discardFailed(failed.id, key)
    useHQ.setState({ threads: {} })
    await draft()
    assert.equal(thread().draft, replacement)
  }
})

test('reconciliation clears the matching draft when a lost send was accepted', async () => {
  reset()
  const key = await draft('Order the brass samples')
  update(key, { sid: 's1', requested: 's1' })
  let accepted: string[] = []
  call = async (method) => {
    if (method === 'send') throw Error('Connection lost')
    if (method === 'open') return opened
    if (method === 'recoveryReview') return { accepted, waiting: [] }
  }
  await send(undefined, false, undefined, key)
  const unknown = thread(key).rows.find((m) => m.delivery === 'unknown')
  assert.ok(unknown)
  assert.match(key,/^atlas::draft-v2:/)
  assert.equal(saved.get('hq.draft:atlas::draft-new'), '"Order the brass samples"')
  accepted = [unknown.id]
  await loadChat(key, true)
  assert.match(key,/^atlas::draft-v2:/)
  assert.equal(saved.get('hq.draft:atlas::draft-new'), '""')
  assert.equal(thread(key).rows.some((row) => row.id === unknown.id), false)
})

test('New chat stays empty while the first message is sending, and a newer draft survives', async () => {
  reset()
  const key = await draft('Order the brass samples')
  call = async (method) => {
    if (method === 'open') return opened
    if (method !== 'send') return
    await settle(120)
    return { status: 'accepted', sid: 's1', run: 'r1' }
  }
  const sending = send(undefined, false, undefined, key)
  await settle()
  await draft()
  assert.equal(thread().draft, '')
  await sending
  await settle()
  assert.equal(thread().draft, '')
  useHQ.setState({ threads: {} })
  storage.setItem('hq.draft:atlas::draft-new', '"A newer note"')
  await draft()
  assert.equal(thread().draft, 'A newer note')
})

test('a group keeps its loaded history through a reconnect or a message that arrives mid-refresh', async () => {
  for (const change of ['reconnect', 'race', 'new authority'] as const) {
    reset()
    let latest = 300, ahead = 0, gateway = 'one'
    rpc = async (_profile, method, params) => {
      const { since_seq, limit } = params as { since_seq: number; limit: number }
      const room = { room_id: 'r', name: 'Studio', revision: 1, latest_seq: latest, members: [], authority_gateway_id: gateway }
      if (method === 'groups.state') return { room, driver_status: { working: false, pending_actions: [] } }
      if (method === 'groups.capabilities') return { methods: [] }
      if (method !== 'groups.log') return {}
      const end = latest + ahead
      return {
        latest_seq: end,
        has_more: since_seq + limit < end,
        events: Array.from({ length: Math.min(limit, end - since_seq) }, (_, i) => ({
          seq: since_seq + i + 1, event_id: 'e' + (since_seq + i + 1), kind: 'message.user', created_at: 1700000000 + since_seq + i,
          actor: { kind: 'user', id: 'reader' }, payload: { text: 'Entry ' + (since_seq + i + 1) },
        })),
      }
    }
    const base = thread(await draft())
    const key = 'room:r::main'
    useHQ.setState({ key, threads: { [key]: { ...base, profile: 'room:r', requested: undefined, sid: undefined, rows: [], loading: false } } })
    await loadChat(key)
    await earlier(key)
    assert.equal(thread(key).rows.length, 300)
    if (change === 'race') {
      latest = 301
      ahead = 1
      await loadChat(key, true)
    } else {
      if (change === 'new authority') gateway = 'two'
      receive({ kind: 'connection', profile: 'default', state: 'offline' })
      receive({ kind: 'connection', profile: 'default', state: 'online' })
      await settle(1500)
    }
    // Another gateway's copy of a room must never be joined to this one.
    assert.equal(thread(key).rows.length >= 300, change !== 'new authority', change)
  }
})

test('a group reply is marked unread when two list refreshes overlap, and not after it was read', async () => {
  for (const second of ['none', 'overlap', 'read'] as const) {
    reset()
    let seq = 1
    rpc = async (_profile, method) => {
      if (method === 'groups.list')
        return { rooms: [{ room_id: 'r', name: 'Design', members: [{ profile: 'default' }, { profile: 'atlas' }], revision: 1, latest_seq: seq, updated_at: 1700000000 + (seq - 1) * 60 }] }
      await settle()
      return {
        latest_seq: seq,
        has_more: false,
        events: Array.from({ length: seq }, (_, i) => ({
          seq: i + 1, room_id: 'r', event_id: 'e' + (i + 1), kind: i ? 'message.member' : 'message.user', created_at: 1700000000 + i * 60,
          actor: { kind: i ? 'member' : 'user', id: i ? 'atlas' : 'reader' }, payload: { text: 'Note ' + i },
        })),
      }
    }
    useHQ.setState((s) => ({ active: 'default', key: 'default::main', prefs: { ...s.prefs, unread: [], seen: {} } }))
    await syncGroups()
    seq = 2
    const first = syncGroups()
    if (second !== 'none') {
      await settle(8)
      if (second === 'read') markSeen('room:r', Date.now(), true)
      await syncGroups()
    }
    await first
    assert.deepEqual(state().prefs.unread, second === 'read' ? [] : ['room:r'], second)
  }
})

test('marking a Bot read clears its side chats, and only its own', async () => {
  reset()
  const base = thread(await draft())
  const side = (profile: string) => ({ ...base, profile, sid: 'side', requested: 'side', unread: true })
  useHQ.setState({ threads: { 'atlas::side': side('atlas'), 'default::side': side('default') } })
  markSeen('atlas', Date.now(), true)
  assert.equal(thread('atlas::side').unread, false)
  assert.equal(thread('default::side').unread, true)
})

for (const change of ['other reply', 'manual mark', 'background', 'covered', 'failed', 'cached', 'older session'] as const)
test(`All Gateways visiting main respects ${change} during load`, async () => {
  reset()
  const { emptyThread } = await import('../src/shared/messages')
  const { keyFor } = await import('../src/shared/identity')
  const key = keyFor('atlas')
  useHQ.setState(s => ({ active: 'atlas', key, noChat: false, modal: undefined, workspace: undefined,
    gatewayTabs: { ...s.gatewayTabs!, id: 'studio', presentation: true },
    allGatewayTarget: undefined, allGatewaySections: [{ id: 'studio', row: 'studio-offer', name: 'Studio', state: 'online', bots: [] }],
    prefs: { ...s.prefs, unread: ['atlas'], seen: {} },
    threads: { [key]: { ...emptyThread('atlas'), loading: true } } }))
  const { markUnread } = await import('../src/store')
  call = async method => {
    if (method === 'open') {
      useHQ.setState(s => ({ prefs: { ...s.prefs, unread: [...s.prefs.unread, 'default'] } }))
      if (change === 'manual mark') markUnread('atlas')
      if (change === 'background') Object.assign(page.document, { hasFocus: () => false })
      if (change === 'covered') useHQ.setState({ modal: 'search' })
      if (change === 'older session') useHQ.setState(s => ({ bots: s.bots.map(b => b.id === 'atlas' ? { ...b, session: 'new-session' } : b) }))
      if (change === 'failed') throw Error('Fictional load failed')
      return { ...opened, storedId: 's1', ...(change === 'cached' ? { subscriptionOnly: true } : {}) }
    }
  }
  // An old current-session request must not mark the newer Bot chat.
  if (change === 'older session') update(key, { sid: 's1' })
  try {
    await loadChat(key)
    assert.deepEqual(state().prefs.unread, change === 'other reply' ? ['default'] : ['atlas', 'default'])
  } finally {
    page.document.hasFocus = () => true
    useHQ.setState({ gatewayTabs: undefined, allGatewaySections: undefined, modal: undefined })
  }
})

for (const [name, before] of [['a first open', undefined], ['a reopened failed chat', { error: 'Fictional load failed' }],
  ['a reopened saved copy', { cachedAt: 1 }]] as const) for (const works of [true, false])
test(`one gateway: ${name} clears a mark set by hand once it has loaded, loads=${works}`, async () => {
  reset()
  const { emptyThread } = await import('../src/shared/messages')
  const { keyFor } = await import('../src/shared/identity')
  const { markUnread, selectBot } = await import('../src/store')
  const key = keyFor('atlas')
  useHQ.setState(s => ({ active: 'default', key: keyFor('default'), noChat: false, modal: undefined, workspace: undefined,
    gatewayTabs: undefined, allGatewayTarget: undefined, prefs: { ...s.prefs, unread: [], seen: {} },
    threads: before ? { [key]: { ...emptyThread('atlas'), sid: 's1', storedId: 's1', ...before } } : {} }))
  markUnread('atlas')
  call = async method => {
    if (method !== 'open') return
    assert.deepEqual(state().prefs.unread, ['atlas'], 'opening is not a read yet')
    if (!works) throw Error('Fictional load failed')
    return { ...opened, storedId: 's1' }
  }
  await selectBot('atlas', undefined, true)
  assert.deepEqual(state().prefs.unread, works ? [] : ['atlas'])
})

for (const state of ['loading', 'failed', 'cached', 'superseded'] as const)
test(`focus cannot mark a ${state} main chat read`, async () => {
  reset()
  const { emptyThread } = await import('../src/shared/messages')
  const { keyFor } = await import('../src/shared/identity')
  const { readVisibleChats } = await import('../src/store')
  const key = keyFor('atlas')
  useHQ.setState(s => ({ active: 'atlas', key, noChat: false, modal: undefined, workspace: undefined,
    gatewayTabs: undefined, prefs: { ...s.prefs, unread: ['atlas'], seen: {} },
    bots: s.bots.map(b => b.id === 'atlas' ? { ...b, session: 'current' } : b),
    threads: { [key]: { ...emptyThread('atlas'), sid: state === 'superseded' ? 'old' : 'current', storedId: state === 'superseded' ? 'old' : 'current',
      loading: state === 'loading', error: state === 'failed' ? 'Fictional load failed' : undefined,
      cachedAt: state === 'cached' ? Date.now() : undefined } } }))
  readVisibleChats()
  assert.deepEqual(useHQ.getState().prefs.unread, ['atlas'])
})

test('Cancel connection names the setup request that is running', async () => {
  reset()
  const calls: [string, Record<string, string>][] = []
  call = (method, params) => {
    calls.push([method, params])
    return method === 'roster' ? new Promise(() => {}) : Promise.resolve()
  }
  useHQ.setState({ bots: [], status: 'offline' })
  void loadRoster('start')
  await settle()
  void cancelSetup()
  const id = calls.find(([method]) => method === 'cancelSetup')?.[1].id
  assert.ok(id)
  assert.equal(calls.find(([method]) => method === 'roster')?.[1].setupId, id)
})

test('side chat badges follow the account and clear only when the right conversation is visible', async () => {
  reset()
  const { setSideUnread, readVisibleChats } = await import('../src/store')
  const base = thread(await draft())
  const host = { ...state().host!, gatewayId: 'studio' }
  const key = 'atlas::proof'
  useHQ.setState({
    host, active: 'atlas', key, noChat: false, modal: undefined, workspace: undefined,
    threads: { [key]: { ...base, profile: 'atlas', requested: 'proof', sid: 'proof', loading: true } },
  })
  setSideUnread('atlas', 'proof', true)
  setSideUnread('atlas', 'notes', true)
  setSideUnread('default', 'proof', true)
  useHQ.setState({ host: { ...host, gatewayId: 'other' } })
  assert.equal(state().sideUnread.size, 0)
  useHQ.setState({ host: { ...host, readOnly: true } })
  const unread = () => Array.from(state().sideUnread.get('atlas') ?? [])
  assert.deepEqual(unread(), ['proof', 'notes'])
  readVisibleChats()
  assert.deepEqual(unread(), ['proof', 'notes'])
  update(key, { loading: false, error: 'Could not open the chat' })
  readVisibleChats()
  assert.deepEqual(unread(), ['proof', 'notes'])
  update(key, { error: undefined })
  useHQ.setState({ modal: 'search' })
  readVisibleChats()
  assert.deepEqual(unread(), ['proof', 'notes'])
  useHQ.setState({ modal: undefined })
  readVisibleChats()
  assert.deepEqual(unread(), ['notes'])
  markSeen('atlas', Date.now(), true)
  useHQ.setState({ host: { ...host, gatewayId: 'other' } })
  useHQ.setState({ host })
  assert.deepEqual(unread(), [])
  assert.deepEqual([...state().sideUnread.get('default')!], ['proof'])
})

for (const mismatch of ['none', 'account', 'session', 'new reply', 'manual unread'] as const)
test(`a device read receipt fences ${mismatch} and never clears another chat`, async () => {
  reset()
  const { applyDeviceRead, setSideUnread } = await import('../src/store')
  useHQ.setState(s => ({ bots: s.bots.map(b => b.id === 'atlas' ? { ...b, session: 's1', unreadAt: mismatch === 'new reply' ? 6000 : 5000 } : b),
    prefs: { ...s.prefs, unread: ['atlas', 'default'], seen: {}, readChoices: { atlas: mismatch === 'manual unread' ? 9000 : 0 } } }))
  setSideUnread('atlas', 'notes', true)
  applyDeviceRead({ account: mismatch === 'account' ? 'replaced' : 'fixture', profile: 'atlas',
    sid: mismatch === 'session' ? 'old' : 's1', through: 5000, at: 8000 })
  assert.deepEqual(state().prefs.unread, mismatch === 'none' ? ['default'] : ['atlas', 'default'])
  assert.deepEqual([...state().sideUnread.get('atlas') ?? []], ['notes'])
})

test('a side receipt clears only the seen side chat and leaves main and newer side replies unread', async () => {
  reset()
  const { applyDeviceRead, setSideUnread } = await import('../src/store')
  useHQ.setState(s => ({ prefs: { ...s.prefs, unread: ['atlas'], readChoices: {} } }))
  setSideUnread('atlas', 'notes', true)
  setSideUnread('atlas', 'later', true)
  const at = Date.now() + 10
  await applyDeviceRead({ account: 'fixture', profile: 'atlas', sid: 'notes', main: false, through: 5000, at })
  assert.deepEqual([...state().sideUnread.get('atlas') ?? []], ['later'])
  assert.deepEqual(state().prefs.unread, ['atlas'])
  await applyDeviceRead({ account: 'replaced', profile: 'atlas', sid: 'later', main: false, through: 5000, at })
  assert.deepEqual([...state().sideUnread.get('atlas') ?? []], ['later'])
})

test('positive archived, hidden and automatic session metadata retires stale side dots', async () => {
  reset()
  const { setSideUnread } = await import('../src/store')
  const { reconcileSideReads } = await import('../src/sessionActions')
  const { gatewayScope } = await import('../src/sessionReads')
  const host = { ...state().host!, gatewayId: 'garden' }
  useHQ.setState({ host })
  for (const sid of ['archived', 'hidden', 'automatic', 'real']) setSideUnread('ivy', sid, true)
  call = async method => method === 'sessions' ? { sessions: [] } : undefined
  const scope = gatewayScope(host, state().gatewayTabs?.id)
  await reconcileSideReads('ivy', scope, { sessions: [
    { id: 'archived', session_id: 'archived', archived: true },
    { id: 'hidden', session_id: 'hidden', hidden: true },
    { id: 'automatic', session_id: 'automatic', source: 'cron' },
  ] as never }, state())
  assert.deepEqual([...state().sideUnread.get('ivy') ?? []], ['real'])
})

test('gateway read receipts retire matching persisted dots without writing back or clearing later replies', async () => {
  reset()
  const { setSideUnread } = await import('../src/store')
  const { reconcileSideReads } = await import('../src/sessionActions')
  const { gatewayScope } = await import('../src/sessionReads')
  const host = { ...state().host!, gatewayId: 'garden' }
  const base = thread(await draft())
  const side = { ...base, profile: 'ivy', requested: 'old', sid: 'old', running: false, unread: true, rows: [] }
  useHQ.setState({ host, threads: { 'ivy::old': side } })
  const scope = gatewayScope(host, state().gatewayTabs?.id)
  for (const id of ['old', 'missing', 'new']) setSideUnread('ivy', id, true)
  setSideUnread('otto', 'old', true)
  const sent: string[] = []
  call = async method => {
    if (method === "memoTakes") return []
    sent.push(method)
    return { sessions: [], readReceipts: [{ sid: 'old', at: 200 }, { sid: 'new', at: 0 }] }
  }
  await reconcileSideReads('ivy', scope, { sessions: [] }, state())
  assert.deepEqual(sent, ['sessions'])
  assert.equal(thread('ivy::old').unread, false)
  assert.deepEqual([...state().sideUnread.get('ivy')!], ['missing', 'new'])
  assert.equal(state().sideUnread.get('otto')?.has('old'), true)
  setSideUnread('ivy', 'old', true)
  const previous = state()
  update('ivy::old', { unread: true })
  await reconcileSideReads('ivy', scope, { sessions: [] }, previous)
  assert.equal(state().sideUnread.get('ivy')?.has('old'), true)
  await reconcileSideReads('ivy', 'different', { sessions: [] }, state())
  assert.equal(state().sideUnread.get('ivy')?.has('old'), true)
  useHQ.setState({ host: { ...host, gatewayId: 'elsewhere' } })
  useHQ.setState({ host })
  assert.deepEqual([...state().sideUnread.get('ivy')!], ['missing', 'new', 'old'])
})

test('live side replies mark a covered conversation, leave the main chat alone and ignore a silent run', async () => {
  reset()
  const { readVisibleChats } = await import('../src/store')
  const { emptyThread } = await import('../src/shared/messages')
  const key = 'atlas::proof'
  const host = { ...state().host!, gatewayId: 'live' }
  useHQ.setState(s => ({
    host, active: 'atlas', key, noChat: false, modal: 'search', workspace: undefined,
    prefs: { ...s.prefs, notifications: false, unread: [] },
    threads: { [key]: { ...emptyThread('atlas', 'proof'), sid: 'proof' } },
  }))
  function finish(run: string, text: string) {
    update(key, t => ({ ...t, running: true, rows: [...t.rows,
      { id: run, role: 'user', text: 'Review the drawing', time: Date.now(), run }] }))
    const chat = { kind: 'chat' as const, profile: 'atlas', sid: 'proof', run }
    receive({ ...chat, type: 'message.start', payload: {} })
    receive({ ...chat, type: 'message.complete', payload: { text, status: 'completed' } })
  }
  finish('a', 'The drawing is ready')
  assert.equal(state().sideUnread.get('atlas')?.has('proof'), true)
  assert.deepEqual(state().prefs.unread, [])
  assert.equal(thread(key).unread, true)
  useHQ.setState({ modal: undefined })
  readVisibleChats()
  assert.equal(state().sideUnread.size, 0)
  finish('b', 'A visible reply')
  assert.equal(state().sideUnread.size, 0)
  useHQ.setState({ modal: 'search' })
  finish('c', '[SILENT]')
  assert.equal(state().sideUnread.size, 0)
})

test('a reply that arrives with a history read is seen only when its main chat is in front', async () => {
  reset()
  const { hasUnread } = await import('../src/store')
  const { emptyThread } = await import('../src/shared/messages')
  const { keyFor } = await import('../src/shared/identity')
  const key = keyFor('atlas'), now = Date.now()
  const row = (n: number, time: number) => ({ id: 'row:' + n, role: 'assistant', text: 'Fictional samples ' + n, time })
  const focus = page.document.hasFocus
  const arrive = async (front: boolean, unread: string[] = []) => {
    page.document.hasFocus = (() => front) as typeof focus
    const first = row(1, now - 60_000)
    useHQ.setState(s => ({
      active: 'atlas', key, noChat: false, modal: undefined, workspace: undefined,
      bots: [{ id: 'atlas', name: 'Atlas', session: 's1', lastActive: first.time, unreadAt: first.time }] as unknown as State['bots'],
      prefs: { ...s.prefs, seen: { atlas: now - 50_000 }, unread },
      threads: { [key]: { ...emptyThread('atlas'), sid: 's1', loading: false, rows: [first] as never } },
    }))
    call = async method => method === 'open' ? { ...opened, rows: [first, row(2, now - 5000)] } : undefined
    await loadChat(key, true)
    assert.equal(thread(key).rows.length, 2)
    return hasUnread(state().bots[0], state().prefs)
  }
  try {
    assert.equal(await arrive(true), false)
    assert.equal(await arrive(false), true)
    // A refresh is not a visit: a manual mark stays.
    assert.equal(await arrive(true, ['atlas']), true)
  } finally { page.document.hasFocus = focus }
})

for (const mode of ['manual','reply','side'] as const) test(`queue verification is not a visit: ${mode}`, async () => {
  reset()
  const { emptyThread } = await import('../src/shared/messages')
  const { keyFor } = await import('../src/shared/identity')
  const { hasUnread, setSideUnread } = await import('../src/store')
  const side = mode === 'side' ? 'side' : undefined, sid = side ?? 's1'
  const key = keyFor('atlas',side), seen = Date.now()-60000
  useHQ.setState(s => ({
    active:'atlas', key, noChat:false, modal:undefined, workspace:undefined, allGatewayTarget:undefined,
    gatewayTabs: mode === 'manual' ? {presentation:true,id:'studio'} as never : undefined,
    allGatewaySections:[{id:'studio',state:'online'}] as never,
    prefs:{...s.prefs, seen:{atlas:seen}, unread:mode==='manual'?['atlas']:[]},
    bots:[{id:'atlas',name:'Atlas',session:'s1',lastActive:seen}] as State['bots'],
    threads:{[key]:{...emptyThread('atlas',side),sid,loading:true,unread:!!side}},
  }))
  if (side) setSideUnread('atlas',sid,true,true)
  const reply={id:'row:2',role:'assistant',text:'Fictional samples',time:seen+5000}
  call=async method => method==='open' ? {...opened,sid,rows:[reply]} : undefined
  await loadChat(key,true,undefined,false,false,undefined,'queue')
  assert.equal(thread(key).rows.at(-1)?.id,reply.id)
  if(side) {
    assert.equal(state().sideUnread.get('atlas')?.has(sid),true)
    assert.equal(thread(key).unread,true)
  } else {
    assert.equal(state().prefs.seen.atlas,seen)
    assert.equal(hasUnread(state().bots[0],state().prefs),true)
    if(mode==='manual') assert.deepEqual(state().prefs.unread,['atlas'])
  }
  // The actual visit on the same connection can clear the mark.
  await loadChat(key,false,undefined,false,false,undefined,'first')
  if(side) assert.equal(!!state().sideUnread.get('atlas')?.has(sid),false)
  else assert.equal(hasUnread(state().bots[0],state().prefs),false)
})

test('a parked send brings a reply into a covered Bot Chat and raises its dot',async () => {
  reset()
  const { emptyThread } = await import('../src/shared/messages')
  const { keyFor } = await import('../src/shared/identity')
  const { hasUnread, sendQueued } = await import('../src/store')
  const key=keyFor('atlas'), other=keyFor('default'), seen=Date.now()-60000
  useHQ.setState(s=>({active:'default',key:other,noChat:false,modal:undefined,workspace:undefined,
    prefs:{...s.prefs,seen:{atlas:seen},unread:[]},
    bots:[{...s.bots[0],session:'s1',lastActive:seen},s.bots[1]],
    threads:{[key]:{...emptyThread('atlas'),sid:'s1'},[other]:{...emptyThread('default'),sid:'home',draft:'Other draft'}},
  }))
  const sent:string[]=[]
  call=async (method,q:{id:string})=>{
    if(method==='send'){sent.push(q.id);return {sid:'s1',status:'terminal'}}
    if(method==='open') return {...opened,rows:[{id:'row:3',role:'assistant',text:'The ink is dry',time:seen+10000}]}
  }
  assert.equal(hasUnread(state().bots[0],state().prefs),false)
  await sendQueued(key,{id:'parked',text:'Check the ink',profile:'atlas',sid:'s1',outbox:true,files:[]})
  await settle()
  assert.deepEqual(sent,['parked']);assert.equal(thread(key).rows.at(-1)?.id,'row:3')
  assert.equal(state().key,other);assert.equal(thread(other).draft,'Other draft')
  assert.equal(hasUnread(state().bots[0],state().prefs),true)
  assert.equal(state().prefs.seen.atlas,seen)
})
