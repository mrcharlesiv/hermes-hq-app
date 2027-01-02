import assert from 'node:assert/strict'
import { once } from 'node:events'
import net from 'node:net'
import { tmpdir } from 'node:os'
import { mock, test, type TestContext } from 'node:test'
import { WebSocketServer, type WebSocket as Peer } from 'ws'
import { clientFor } from '../electron/connection'
import { Files } from '../electron/files'
import { Hermes } from '../electron/gateway'
import { RunningReplies, repliesOf } from '../electron/runningReplies'

const realTimeout = globalThis.setTimeout
// One clock for the whole file. With one per test, the heartbeat stopped ticking after the first test.
mock.timers.enable({ apis: ['setTimeout', 'setInterval', 'Date'], now: 1_000_000 })
const settle = (ms = 4) => new Promise<void>((done) => void realTimeout(done, ms))

/** A made-up gateway behind a proxy. `silence` makes the open links go quiet both ways, as a router that forgot them
 * does. New links work. */
async function gateway(t: TestContext) {
  const server = new WebSocketServer({ port: 0, host: '127.0.0.1' })
  await once(server, 'listening')
  const state = { pings: 0, misses: 0, running: false, peers: new Set<Peer>() }
  const held: string[] = []
  server.on('connection', (peer) => {
    state.peers.add(peer)
    peer.on('close', () => state.peers.delete(peer))
    peer.on('error', () => {})
    event(peer, 'gateway.ready', '', { heartbeat: true, session_authority: false })
    peer.on('message', (data) => {
      const { id, method, params } = JSON.parse(data.toString())
      if (id === undefined || !method) return
      if (method === 'gateway.ping') {
        state.pings++
        if (state.misses > 0) return void state.misses--
      }
      if (method === 'agents.list' || method === 'prompt.submit') return void held.push(method)
      const result =
        method === 'session.resume'
          ? { session_id: 'live-' + params.session_id, stored_session_id: params.session_id, message_count: 0, messages: [], info: {}, running: state.running }
          : {}
      peer.send(JSON.stringify({ jsonrpc: '2.0', id, result }))
    })
  })
  const upstream = (server.address() as net.AddressInfo).port
  const links = new Set<{ dead: boolean }>()
  const sockets = new Set<net.Socket>()
  const proxy = net.createServer((near) => {
    const link = { dead: false }
    links.add(link)
    const far = net.connect(upstream, '127.0.0.1')
    for (const [from, to] of [[near, far], [far, near]]) {
      sockets.add(from)
      from.on('data', (data) => { if (!link.dead) to.write(data) })
      from.on('error', () => {})
      from.on('close', () => to.destroy())
    }
  })
  proxy.listen(0, '127.0.0.1')
  await once(proxy, 'listening')
  const url = `ws://127.0.0.1:${(proxy.address() as net.AddressInfo).port}/`
  t.after(() => {
    for (const socket of sockets) socket.destroy()
    proxy.close()
    for (const peer of state.peers) peer.terminate()
    server.close()
  })
  return Object.assign(state, {
    held,
    silence: () => links.forEach((link) => (link.dead = true)),
    say: (type: string, sid: string, payload = {}) => state.peers.forEach((peer) => event(peer, type, 'live-' + sid, payload)),
    connect: (profile = 'default') =>
      clientFor(profile, false, false, async () => ({
        url, protocols: [], profile_id: profile, instance_id: 'dashboard', dashboardProfile: profile,
      })),
  })
}
const event = (peer: Peer, type: string, session_id: string, payload: object) =>
  peer.send(JSON.stringify({ jsonrpc: '2.0', method: 'event', params: { type, session_id, payload } }))

async function until(check: () => boolean, what: string) {
  for (let i = 0; i < 1000 && !check(); i++) await settle()
  assert.ok(check(), what)
}
type Client = ReturnType<typeof clientFor>
function watch(t: TestContext, client: Client) {
  const seen = { ready: 0, lost: 0 }
  client.on('event', ({ type }: { type: string }) => {
    if (type === 'gateway.ready') seen.ready++
    if (type === 'gateway.reconnecting') seen.lost++
  })
  t.after(() => client.kill())
  return seen
}
async function connected(t: TestContext) {
  const host = await gateway(t)
  const client = host.connect()
  const seen = watch(t, client)
  client.start()
  client.drain()
  await until(() => seen.ready === 1, 'connected')
  await client.request('session.resume', { session_id: 'plan' })
  return { host, client, seen }
}
/** Seconds of the app's clock until `check` holds. */
async function seconds(limit: number, check: () => boolean) {
  for (let at = 0; at < limit; at++) {
    if (check()) return at
    mock.timers.tick(1000)
    await settle()
  }
  return check() ? limit : Infinity
}
const between = (value: number, low: number, high: number) =>
  assert.ok(value >= low && value <= high, `${value} s is not between ${low} and ${high}`)
const begin = async (host: Awaited<ReturnType<typeof gateway>>, client: Client) => {
  host.say('message.start', 'plan')
  await until(() => repliesOf(client)?.size === 1, 'the reply is counted')
}

test('a silent link is replaced at the deadline, without waiting for a goodbye', async (t) => {
  const { host, seen } = await connected(t)
  host.silence()
  between(await seconds(90, () => seen.lost > 0), 44, 47)
  between(await seconds(10, () => seen.ready > 1), 1, 3)
})

test('a waiting request notices a silent link sooner', async (t) => {
  const { host, client, seen } = await connected(t)
  host.silence()
  const waiting = assert.rejects(client.request('agents.list'), /closed/)
  between(await seconds(90, () => seen.lost > 0), 30, 36)
  await waiting
})

test('a silent link is still replaced during a reply, after a second check', async (t) => {
  const { host, client, seen } = await connected(t)
  await begin(host, client)
  host.silence()
  const waiting = assert.rejects(client.request('agents.list'), /closed/)
  between(await seconds(90, () => seen.lost > 0), 38, 44)
  await waiting
})

for (const replying of [true, false])
  test(`one missed check ${replying ? 'during a reply keeps' : 'with no reply drops'} the connection`, async (t) => {
    const { host, client, seen } = await connected(t)
    if (replying) await begin(host, client)
    const waiting = client.request('agents.list', {}, 600_000).catch(() => {})
    await until(() => host.held.length === 1, 'the request arrived')
    host.misses = 1
    client.wake()
    await until(() => host.misses === 0, 'the check was missed')
    assert.equal(await seconds(60, () => seen.lost > 0) === Infinity, replying)
    client.kill()
    await waiting
  })

test('waking on a dead link replaces it after one short check', async (t) => {
  const { host, client, seen } = await connected(t)
  host.silence()
  client.wake()
  between(await seconds(90, () => seen.lost > 0), 5, 6)
  between(await seconds(10, () => seen.ready > 1), 1, 3)
})

test('a heartbeat that comes due just after waking does not discard the check', async (t) => {
  const { host, client, seen } = await connected(t)
  await seconds(14, () => false)
  host.silence()
  client.wake()
  between(await seconds(90, () => seen.lost > 0), 5, 6)
})

test('waking on a dead link during a reply checks twice first', async (t) => {
  const { host, client, seen } = await connected(t)
  await begin(host, client)
  host.silence()
  client.wake()
  between(await seconds(90, () => seen.lost > 0), 13, 14)
})

test('waking on a healthy link asks once and keeps it', async (t) => {
  const { host, client, seen } = await connected(t)
  const before = host.pings
  client.wake()
  client.wake()
  await until(() => host.pings > before, 'the gateway was asked')
  await settle(20)
  assert.equal(host.pings, before + 1)
  assert.equal(await seconds(60, () => seen.lost > 0), Infinity)
  assert.equal(seen.ready, 1)
})

test('waking while a retry waits redials at once', async (t) => {
  const { host, client, seen } = await connected(t)
  for (const peer of host.peers) peer.terminate()
  await until(() => seen.lost === 1, 'dropped')
  client.wake()
  await until(() => seen.ready === 2, 'back without the clock moving')
})

test('a reply on one Bot protects every connection to its gateway', async (t) => {
  const host = await gateway(t)
  const hermes = new Hermes(new Files(tmpdir()), () => {}, host.connect)
  hermes.profiles.rows.set('ivy', {} as never)
  const [otto, ivy] = [hermes.client('default'), hermes.client('ivy')]
  const seen = [watch(t, otto), watch(t, ivy)]
  await until(() => seen.every((s) => s.ready === 1), 'both connected')
  await otto.request('session.resume', { session_id: 'plan' })
  await begin(host, otto)
  assert.equal(repliesOf(ivy)!.size, 0)
  assert.equal(repliesOf(ivy)!.total(), 1)
  host.misses = 2
  hermes.wakeConnections()
  await until(() => host.misses === 0, 'both checks were missed')
  assert.equal(await seconds(60, () => seen.some((s) => s.lost > 0)), Infinity)
})

test('the count follows replies as they start, end and are found running', async () => {
  const replies = new RunningReplies()
  const say = (type: string, session_id = 'plan', payload = {}) => replies.event({ type, session_id, payload })
  const open = (running: boolean, meanwhile = () => {}) =>
    replies.request('session.resume', { session_id: 'plan' }, async () => (meanwhile(), { running }))
  say('message.start')
  say('message.start')
  say('message.start', 'notes')
  assert.equal(replies.size, 2)
  say('message.complete')
  say('error', 'notes')
  assert.equal(replies.size, 0)
  await open(true)
  assert.equal(replies.size, 1)
  say('session.info', 'plan', { title: 'Plan' })
  assert.equal(replies.size, 1)
  say('session.info', 'plan', { running: false })
  assert.equal(replies.size, 0)
  await open(true, () => say('message.complete'))
  assert.equal(replies.size, 0, 'the end came after the answer was written')
  await open(false, () => say('message.start'))
  assert.equal(replies.size, 1, 'so did the start')
  replies.event({ type: 'session.reclaimed', payload: { session_id: 'live-plan', stored_session_id: 'plan' } })
  assert.equal(replies.size, 0)
  say('message.start')
  replies.event({ type: 'gateway.reconnecting' })
  assert.equal(replies.size, 0)
})

test('a message on its way counts until it is answered', async () => {
  const replies = new RunningReplies()
  const submit = (status: string, meanwhile = () => {}) =>
    replies.request('prompt.submit', { session_id: 'plan' }, async () => {
      assert.equal(replies.size, 1)
      meanwhile()
      return { status }
    })
  await submit('queued')
  assert.equal(replies.size, 0)
  await submit('started', () => {
    replies.event({ type: 'message.start', session_id: 'plan' })
    replies.event({ type: 'message.complete', session_id: 'plan' })
  })
  assert.equal(replies.size, 0, 'a short reply can end before the answer')
  await submit('started')
  assert.equal(replies.size, 1)
  await assert.rejects(replies.request('prompt.submit', { session_id: 'notes' }, async () => { throw Error('lost') }))
  assert.equal(replies.size, 1)
})
