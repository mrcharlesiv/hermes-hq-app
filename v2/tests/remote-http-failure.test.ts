import assert from 'node:assert/strict'
import { once } from 'node:events'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { AppDiagnostics } from '../electron/diagnostics'
import { createServer } from 'node:http'
import test from 'node:test'
import { createRemoteSession } from '../electron/remoteAuth'
import * as http from '../electron/gatewayHttp'
import { httpFailure } from '../electron/httpFailure'
import { reachability } from '../electron/gatewayReachability'

const now = Date.now() / 1000
const auth = { base: 'https://studio.example.com', accessToken: 'fictional', refreshToken: 'fictional', userId: '42', obtainedAt: now - 300, expiresAt: now + 3600 }
const data = { path: '/api/sessions/atlas', profile: 'atlas' }
function reader(overrides = {}, signal?: AbortSignal) {
  const session = createRemoteSession({ ...auth, ...overrides }, async () => {}, signal)
  const client = {}
  reachability(client).socket(true)
  return http.gatewayHttp({ peekClient: () => client } as never, session.authenticatedFetch)
}
function label(error: unknown) {
  assert.ok(error instanceof http.GatewayHttpError)
  assert.doesNotMatch(JSON.stringify(error) + error.message, /example\.com|private|fictional|atlas|socket/i)
  return httpFailure(error)
}

test('authenticated list bursts do not require a retry; an interrupted socket identifies neither URL nor content', async t => {
  const sockets = new Set<object>()
  let hits = 0, reused = 0, cuts = 0, writes = 0, reset = false
  const rig = createServer((req, res) => {
    if (req.headers.authorization !== 'Bearer fictional') return res.writeHead(403).end()
    if (sockets.has(req.socket)) reused++
    sockets.add(req.socket)
    hits++
    if (req.method === 'PATCH') writes++
    if (reset && (hits % 4 === 0 || req.method === 'PATCH')) {
      cuts++
      req.socket.destroy()
    } else res.end('{}')
  })
  rig.listen(0, '127.0.0.1')
  await once(rig, 'listening')
  t.after(() => { rig.close(); rig.closeAllConnections() })
  const address = rig.address()
  assert.ok(address && typeof address !== 'string')
  const read = reader({ base: `http://127.0.0.1:${address.port}` })
  for (const [width, rounds, interrupt] of [[16, 12, false], [2, 12, false], [16, 1, true], [2, 2, true]] as const) {
    reset = interrupt
    const elapsed: number[] = [], labels: string[] = []
    const before = { hits, reused, cuts }
    for (let i = 0; i < rounds; i++) {
      await Promise.all(Array.from({ length: width }, async (_, j) => {
        const start = performance.now()
        try { await read(j % 4 ? { ...data, path: '/api/sessions' } : data) }
        catch (error) {
          elapsed.push(Math.round(performance.now() - start))
          labels.push(label(error))
        }
      }))
    }
    console.log('fixture HTTP', { width, rounds, hits: hits - before.hits, reused: reused - before.reused,
      closed: cuts - before.cuts, failed: labels.length, ms: elapsed, kinds: [...new Set(labels)] })
    assert.equal(hits - before.hits, width * rounds)
    assert.equal(labels.length, cuts - before.cuts)
  }
  await assert.rejects(read({ ...data, method: 'PATCH', body: {} }), error => {
    assert.match(label(error), /^stage=fetch class=TypeError code=(UND_ERR_SOCKET|ECONNRESET|EPIPE)$/)
    return true
  })
  assert.equal(writes, 1)
})

test('a remote connection cap can refuse a subset of simultaneous authenticated reads before HTTP', async t => {
  let hits = 0, drops = 0
  const rig = createServer((_req, res) => { hits++; res.end('{}') })
  rig.maxConnections = 2
  rig.on('drop', () => { drops++ })
  rig.listen(0, '127.0.0.1')
  await once(rig, 'listening')
  t.after(() => { rig.close(); rig.closeAllConnections() })
  const address = rig.address()
  assert.ok(address && typeof address !== 'string')
  const read = reader({ base: `http://127.0.0.1:${address.port}` })
  const start = performance.now()
  const results = await Promise.allSettled(Array.from({ length: 8 }, () => read(data)))
  const failures = results.flatMap(r => r.status === 'rejected' ? [label(r.reason)] : [])
  console.log('fixture cap', { hits, drops, failed: failures.length, kinds: [...new Set(failures)], ms: Math.round(performance.now() - start) })
  assert.equal(hits + failures.length, 8)
  assert.ok(drops > 0 && hits > 0 && failures.length > 0)
  assert.match(failures[0], /^stage=fetch class=TypeError code=(UND_ERR_SOCKET|ECONNRESET|EPIPE)$/)
})

test('detailed local timing keeps the origin of a failed fetch without sharing the exception', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'hq-timing-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const log = new AppDiagnostics(dir, '2.0', Date.now(), Date.now)
  const shared: string[] = []
  log.onLine = (category, text) => { if (category === 'http') shared.push(text) }
  log.start()
  t.mock.method(globalThis, 'fetch', async () => { throw new TypeError('private studio.example.com', { cause: { code: 'ECONNRESET' } }) })
  const line = 'GET /api/sessions failed in 8 ms'
  await assert.rejects(reader()(data), error => {
    log.trace('http', () => line, 'studio.example.com', undefined, error)
    return true
  })
  log.closed()
  const text = readFileSync(log.log, 'utf8')
  assert.match(text, /failed in 8 ms gateway=remote stage=fetch class=TypeError code=ECONNRESET/)
  assert.doesNotMatch(text, /studio|example|private|atlas/)
  assert.deepEqual(shared, [line])
})

test('a transient early token refresh can reject concurrent waiters without sending their API requests', async t => {
  let refreshes = 0, calls = 0
  t.mock.method(globalThis, 'fetch', async (url: string) => {
    if (url.endsWith('/auth/native/refresh')) {
      refreshes++
      return Response.json({}, { status: 500 })
    }
    calls++
    return Response.json({})
  })
  const read = reader({ expiresAt: Date.now() / 1000 + 30 })
  const results = await Promise.allSettled(Array.from({ length: 8 }, () => read(data)))
  const failed = results.flatMap(r => r.status === 'rejected' ? [label(r.reason)] : [])
  console.log('fixture renewal', { refreshes, calls, failed: failed.length, kinds: [...new Set(failed)] })
  assert.deepEqual([refreshes, calls, failed.length], [1, 1, 7])
  assert.equal(failed[0], 'stage=refresh class=Error code=HTTP_500')
})

test('the diagnostic class and code come only from allowlists, including body and admission failures', async t => {
  let calls = 0
  t.mock.method(globalThis, 'fetch', async (_url: string, init: RequestInit) => {
    switch (++calls) {
      case 1: throw Object.assign(new Error('private https://studio.example.com'), { name: 'Atlas', code: 'PRIVATE_TOKEN' })
      case 2: throw new TypeError('private', { cause: Object.assign(new Error('private'), { code: 'ECONNRESET' }) })
      case 3: return new Response(new ReadableStream({ start(c) { c.error(new TypeError('private', { cause: { code: 'UND_ERR_SOCKET' } })) } }))
      case 4: return new Response('private')
      case 5: return new Promise((_, reject) => init.signal!.addEventListener('abort', () => reject(init.signal!.reason)))
      default: assert.fail('unexpected dispatch')
    }
  })
  const lifetime = new AbortController()
  const read = reader({}, lifetime.signal)
  const observed: string[] = []
  const probe = async (q = {}): Promise<void> => {
    await assert.rejects(read({ ...data, ...q }), e => { observed.push(label(e)); return true })
  }
  let current = 0
  await probe({ current: () => ++current === 1 })
  for (let i = 0; i < 4; i++) await probe()
  const pending = probe()
  lifetime.abort()
  await pending
  console.log('fixture failures', observed)
  assert.deepEqual(observed, [
    'stage=admission class=Error code=STALE', 'stage=fetch class=Error code=UNKNOWN',
    'stage=fetch class=TypeError code=ECONNRESET', 'stage=body class=TypeError code=UND_ERR_SOCKET',
    'stage=body class=GatewayHttpError code=INVALID_JSON', 'stage=fetch class=AbortError code=ABORTED',
  ])
})
