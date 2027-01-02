import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import test from 'node:test'
import { DirectoryReader } from '../electron/gatewayDirectory'
import { setImmediate } from 'node:timers/promises'

import { storedTurn } from './support/opening-turn'

for (const length of [60, 150, 400]) for (const internal of [false, true]) {
  test(`peer working turn ${length} rows, ${internal ? 'Bot' : 'person'} audience`, async t => {
    let stamp = 1
    const limits: unknown[] = []
    const client = Object.assign(new EventEmitter(), {
      start() { client.emit('event', { type: 'gateway.ready' }) }, drain() {}, kill() {},
      async request(method: string, p: Record<string, unknown>) {
        if (method === 'profiles.list') return { profiles: [{ name: 'default', path: '', canonical_session: {
          id: 'main', resolved_id: 'main', last_active: stamp, message_count: stamp, preview: 'Roster line' } }] }
        if (method === 'groups.list') return { groups: [] }
        if (method === 'session.active_list') return { sessions: [] }
        assert.equal(method, 'session.transcript')
        limits.push(p.limit)
        return stamp === 2 ? { session_id: 'main', rows: [{ role: 'assistant', text: 'Earlier answer', row_id: 2 }] }
          : storedTurn(length, internal)('main', p)
      },
    })
    const d = new DirectoryReader(() => client as never, undefined, undefined, () => false, undefined, undefined,
      { on: () => true, places: () => new Map(), canRead: () => true })
    t.after(() => d.close())
    await d.read(true)
    stamp++
    await d.read(true)
    await setImmediate()
    assert.equal(d.preview('default'), 'Earlier answer')
    limits.length = 0
    stamp++
    await d.read(true)
    await setImmediate()
    console.log('PEER', length, internal, limits)
    const expected = internal || length === 400 ? 'Earlier answer' : 'Final answer'
    assert.equal(d.preview('default'), expected)
    assert.equal(d.openingFor('default', 'main')?.rows.at(-1)?.text, expected)
    assert.equal(limits.length, length === 60 ? 2 : 3)
  })
}

test('an empty verdict cannot veto a newer roster line when the 400-row turn is cut off', async t => {
  let stamp = 1
  const client = Object.assign(new EventEmitter(), {
    start() { client.emit('event', { type: 'gateway.ready' }) }, drain() {}, kill() {},
    async request(method: string, p: Record<string, unknown>) {
      if (method === 'profiles.list') return { profiles: [{ name: 'default', path: '', canonical_session: {
        id: 'main', resolved_id: 'main', last_active: stamp, message_count: stamp,
        preview: stamp < 4 ? 'Private answer' : 'New roster line' } }] }
      if (method === 'groups.list') return { groups: [] }
      if (method === 'session.active_list') return { sessions: [] }
      assert.equal(method, 'session.transcript')
      return stamp === 2 ? { session_id: 'main', rows: [{ role: 'assistant', text: 'Private answer', row_id: 2,
        display_metadata: { bot_reply_withheld: true } }] } : storedTurn(400, false)('main', p)
    },
  })
  const d = new DirectoryReader(() => client as never, undefined, undefined, () => false, undefined, undefined,
    { on: () => true, places: () => new Map(), canRead: () => true })
  t.after(() => d.close())
  await d.read(true)
  for (stamp of [2, 3, 4]) {
    await d.read(true)
    await setImmediate()
    assert.equal(d.preview('default'), stamp < 4 ? undefined : 'New roster line')
    assert.equal(d.openingFor('default', 'main')?.rows.length ?? 0, 0)
  }
})

test('an interrupted peer read cannot publish across lock; wake reads that changed stamp once', async t => {
  const f = fixture()
  t.after(() => f.directory.close())
  await f.read()
  f.advance()
  await f.read()
  assert.equal(f.calls.length, 1)
  f.directory.pausePreviews()
  assert.ok(f.directory.needsCatchup())
  f.resolve()
  await setImmediate()
  assert.equal(f.directory.openingFor('default', 'main'), undefined)
  await f.read()
  await f.read()
  await setImmediate()
  assert.equal(f.directory.needsCatchup(), false)
  assert.equal(f.calls.length, 2)
  assert.equal(f.directory.preview('default'), 'For the person')
})

test('screen pause retains peer text and catches one changed stamp on wake', async t => {
  let paused = false
  const f = fixture(() => paused)
  t.after(() => f.directory.close())
  f.resolve()
  await f.read()
  f.advance()
  await f.read()
  await setImmediate()
  paused = true
  f.advance()
  await f.read()
  assert.equal(f.calls.length, 1)
  assert.equal(f.directory.openingFor('default', 'main')?.rows.at(-1)?.text, 'For the person')
  paused = false
  await f.read()
  await f.read()
  assert.equal(f.calls.length, 2)
})

test('a permanently muted peer still gets its ordinary roster line without a transcript read', async t => {
  const f = fixture(undefined, 'Ordinary roster line')
  t.after(() => f.directory.close())
  await f.read()
  f.mute()
  f.advance()
  await f.read()
  assert.equal(f.directory.preview('default'), 'Ordinary roster line')
  assert.deepEqual(f.calls, [])
})

function fixture(paused = () => false, preview = '[SILENT]') {
  let at = 1, muted = false, hidden = false, enabled = true, sid = 'main'
  let resolve!: () => void
  const hold = new Promise<void>(done => { resolve = done })
  const calls: string[] = []
  let through = 0, unread = true
  const client = Object.assign(new EventEmitter(), {
    start() { client.emit('event', { type: 'gateway.ready' }) }, drain() {}, kill() {},
    async request(method: string) {
      if (method === 'profiles.list') return { profiles: [{ name: 'default', path: '',
        ui_meta: { 'hermes-bots': { hidden } }, canonical_session: { id: sid, resolved_id: sid,
          message_count: at, last_active: at * 10, preview } }] }
      if (method === 'groups.list') return { groups: [] }
      if (method === 'session.active_list') return { sessions: [] }
      calls.push(method)
      await hold
      return { session_id: 'main', rows: [
        { row_id: 1, role: 'user', text: 'Question', timestamp: 10 },
        { row_id: 2, role: 'assistant', text: 'For the person', timestamp: 20 },
        { row_id: 3, role: 'user', text: "Message from agent 'ivy': internal", display_kind: 'internal_notification', timestamp: 30 },
        { row_id: 4, role: 'assistant', text: 'For Ivy', timestamp: 40, display_metadata: { bot_reply_withheld: true } },
      ] }
    },
  })
  const directory = new DirectoryReader(() => client as never, undefined, undefined, () => false,
    { offline() {}, reconnected() {} }, undefined, { on: () => true, places: () => new Map(),
      marks: () => new Map([['default', { profile: 'default', unread, through,
        mutedUntil: muted ? Number.MAX_SAFE_INTEGER : 0 }]]),
      canRead: () => enabled, paused })
  return { directory, calls, client, resolve, read: () => directory.read(true),
    seen() { through = 10000; unread = false },
    advance() { at++ }, mute() { muted = true }, hide() { hidden = true },
    replace() { sid = 'replacement' }, revoke() { enabled = false } }
}

test('changed quiet roster: one exact read repairs the handle and opening, not unread or viewing', async t => {
  const f = fixture()
  t.after(() => f.directory.close())
  f.resolve()
  await f.read()
  assert.deepEqual(f.calls, [])
  f.advance()
  const result = await f.read()
  await setImmediate()
  assert.equal(result.bots[0].unread, 1)
  assert.equal(f.directory.preview('default'), 'For the person')
  assert.equal(f.directory.openingFor('default', 'main')?.rows.at(-1)?.text, 'For the person')
  assert.doesNotMatch(JSON.stringify(f.directory.openingFor('default', 'main')), /For Ivy/)
  await f.read()
  f.client.emit('exit')
  assert.equal(f.directory.openingFor('default', 'main'), undefined)
  f.client.emit('event', { type: 'gateway.ready' })
  await f.read()
  assert.deepEqual(f.calls, ['session.transcript'])
  f.advance()
  await f.read()
  await setImmediate()
  assert.deepEqual(f.calls, ['session.transcript', 'session.transcript'])
})

test('reconnect discards the page, not the verified unread time; no read until the next changed stamp', async t => {
  const f = fixture()
  t.after(() => f.directory.close())
  f.resolve()
  f.seen()
  await f.read()
  f.advance()
  await f.read()
  assert.equal(f.calls.length, 1)
  f.client.emit('exit')
  f.client.emit('event', { type: 'gateway.ready' })
  await f.read()
  assert.equal(f.directory.openingFor('default', 'main'), undefined)
  assert.equal(f.calls.length, 1)
  f.advance()
  await f.read()
  assert.equal(f.calls.length, 2)
  assert.equal(f.directory.openingFor('default', 'main')?.rows.at(-1)?.text, 'For the person')
})

test('ten changed remote chats share two slots, no startup burst, retries, extra sockets or idle rejoin', async t => {
  let stamp = 10, peak = 0, active = 0
  const calls: string[] = [], sockets: string[] = []
  const client = Object.assign(new EventEmitter(), {
    start() { client.emit('event', { type: 'gateway.ready' }) }, drain() {}, kill() {},
    async request(method: string) {
      if (method === 'profiles.list') return { profiles: Array.from({ length: 10 }, (_, i) => ({
        name: 'chat' + i, path: '', canonical_session: { id: 'same', resolved_id: 'same',
          message_count: stamp, last_active: stamp, preview: '' },
      })) }
      if (method === 'groups.list') return { groups: [] }
      if (method === 'session.active_list') return { sessions: [] }
      calls.push(method)
      throw Error(method)
    },
  })
  const d = new DirectoryReader(id => { sockets.push(id); return client as never }, undefined, undefined,
    () => false, undefined, undefined, { on: () => true, places: () => new Map(), canRead: () => true,
      marks: () => new Map([['chat9', { profile: 'chat9', unread: true, through: 0, mutedUntil: 0 }]]),
      dashboard: () => async ({ profile }) => {
        calls.push(profile)
        peak = Math.max(peak, ++active)
        await setImmediate()
        active--
        return { session_id: 'same', profile, messages: [{ role: 'assistant', id: 1, text: profile }],
          pagination: { has_more: false, returned: 1, order: 'latest' } }
      },
    })
  t.after(() => d.close())
  await d.read(true)
  assert.deepEqual(calls, [])
  stamp++
  await d.read(true)
  await d.read(true)
  for (let i = 0; i < 6; i++) await setImmediate()
  assert.equal(peak, 2)
  assert.equal(calls[0], 'chat9')
  assert.equal(new Set(calls).size, 10)
  for (const id of calls) assert.equal(d.preview(id), id)
  client.emit('exit')
  client.emit('event', { type: 'gateway.ready' })
  await d.read(true)
  assert.equal(calls.length, 10)
  assert.deepEqual(sockets, ['default'])
})

for (const why of ['sign out', 'lock', 'replaced', 'hidden', 'muted']) {
  test('directory page refused or withdrawn: ' + why, async t => {
    const f = fixture()
    t.after(() => f.directory.close())
    await f.read()
    if (why === 'hidden') f.hide()
    if (why === 'muted') f.mute()
    f.advance()
    await f.read()
    await setImmediate()
    if (why === 'replaced') { f.replace(); await f.read() }
    if (why === 'sign out') f.directory.close()
    if (why === 'lock') f.revoke()
    f.resolve()
    await setImmediate()
    assert.equal(f.calls.length, why === 'hidden' || why === 'muted' ? 0 : 1)
    assert.equal(f.directory.openingFor('default', 'main'), undefined)
    assert.equal(f.directory.preview('default'), undefined)
  })
}
