import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { hermesAlerts } from '../electron/alertSources'
import { BackgroundGateways } from '../electron/backgroundGateways'
import { ScreenShots } from '../electron/screenShots'
import { TogetherRoster } from '../electron/togetherRoster'
import { SealedFile } from '../electron/continuity'
import { Delivery } from '../electron/delivery'
import { gatewayConfig } from '../electron/gatewayConfig'
import { remoteTasks } from '../electron/remoteTasks'
import { GatewayHttpError, type GatewayHttp } from '../electron/gatewayHttp'
import { PrivateRecord } from '../electron/privateRecord'
import { remoteKanban } from '../electron/remoteKanban'
import { cancelSearches, searchMessages } from '../electron/sessionSearch'
import { fetchShared, gatewayScope, invalidateSessionCache, readCached } from '../src/sessionReads'
import type { HostInfo } from '../src/shared/types'
import type { GatewayClient } from '../vendor/hermes/node/gateway-client'

const profile = 'jasper',
  sid = 'same-chat'
const now = 1_800_000_000_000
const tick = () => new Promise<void>((resolve) => setImmediate(resolve))
for (const [front, back] of [
  ['north', 'south'],
  ['south', 'north'],
]) {
  test(`${front} in front: a retired Tasks read cannot disable the next account or change its peer`, async () => {
    const source = (gateway: string) => {
      let account = 'one'
      let reject!: (err: Error) => void
      const availability: boolean[] = []
      const revisions: (string | undefined)[] = []
      const api = remoteTasks(async ({ query }) => {
        revisions.push(query?.since)
        if (gateway === front && revisions.length === 2)
          return new Promise<never>((_, fail) => { reject = fail })
        if (query?.since) return { rev: 5, unchanged: true }
        return { rev: 5, tasks: [{ id: sid, bot: profile, rev: 1, title: gateway + account, who: 'bot', status: 'open' }] }
      }, { known: () => true }, () => JSON.stringify([gateway, account]), undefined, value => availability.push(value))
      return { read: () => api.readSnapshot().then(list => list.tasks[0]?.title), availability, revisions,
        lock: () => api.invalidate(), deny: () => reject(new GatewayHttpError(401)), switch: () => { account = 'two' } }
    }
    const shown = source(front), other = source(back)
    for (const [view, name] of [[shown, front], [other, back]] as const) {
      assert.deepEqual(await Promise.all([view.read(), view.read()]), [name + 'one', name + 'one'])
      assert.deepEqual(view.revisions, [undefined])
    }
    const late = assert.rejects(shown.read())
    shown.lock()
    assert.equal(await shown.read(), front + 'one')
    shown.deny()
    await late
    assert.deepEqual(shown.availability, [true, true])
    shown.switch()
    assert.equal(await shown.read(), front + 'two')
    assert.equal(await other.read(), back + 'one')
    assert.deepEqual(shown.revisions, [undefined, '5', undefined, undefined])
    assert.deepEqual(other.revisions, [undefined, '5'])
  })

  test(`${front} in front: an older title batch cannot evict this account or the peer`, async () => {
    const roster = new TogetherRoster<string>({
      wanted: () => [front, back],
      dropped: () => false,
      retain: () => () => {},
      read: async () => ({ state: 'online', bots: [] }),
      changed() {},
    })
    roster.sync()
    const old = JSON.stringify([1, profile, sid]),
      next = JSON.stringify([2, profile, sid])
    let release!: (value: string) => void
    const late = roster.batch(
      front,
      old,
      () =>
        new Promise<string>((resolve) => {
          release = resolve
        }),
    )
    const unexpected = async () => {
      throw Error('repeated batch')
    }
    const joined = roster.batch(front, old, unexpected)
    assert.equal(await roster.batch(back, old, async () => back), back)
    assert.equal(await roster.batch(front, next, async () => front), front)
    release('old account')
    await Promise.all([late, joined])
    assert.equal(await roster.batch(front, next, unexpected), front)
    roster.report(front, { state: 'offline', bots: [] })
    assert.equal(await roster.batch(front, next, async () => 'fresh'), 'fresh')
    assert.equal(await roster.batch(back, old, unexpected), back)
  })

  test(`${front} in front: opening a window drops only its own closed roster flight and unread count`, async (t) => {
    const finish = new Map<string, () => void>()
    const watches = new BackgroundGateways(
      () => {
        throw Error('unused')
      },
      () => {},
      (id) => ({
        close() {},
        read: () =>
          new Promise((resolve) => {
            assert.ok(!finish.has(id))
            finish.set(id, () =>
              resolve({
                state: 'online',
                bots: [
                  {
                    profile,
                    name: 'Jasper',
                    working: false,
                    unread: id === front ? 2 : 1,
                    unreadChats: [sid],
                  },
                ],
              }),
            )
          }),
      }),
    )
    t.after(() => watches.quit())
    for (const id of [front, back]) {
      watches.option(id, true)
      watches.closed(id, [])
    }
    const a = watches.refresh(front)!,
      b = watches.refresh(back)!
    assert.equal(watches.refresh(front), a)
    assert.notEqual(a, b)
    watches.opened(front)
    for (const resolve of finish.values()) resolve()
    await Promise.all([a, b])
    assert.equal(watches.last(front), undefined)
    assert.equal(watches.last(back)?.bots[0]?.unread, 1)
    assert.equal(watches.unread, 1)
    watches.opened(back)
    assert.equal(watches.unread, 0)
  })

  test(`${front} in front: a forgotten screenshot index cannot start a second request or retain its result`, async () => {
    const make = (id: string) => {
      let resume!: () => void,
        reads = 0,
        pages = 0
      const gate = new Promise<void>((resolve) => {
        resume = resolve
      })
      const shots = new ScreenShots(
        async (q) => {
          if (q.path.endsWith('/sessions')) {
            if (++reads === 1) await gate
            return { sessions: [{ id: sid, profile, last_active: 10, message_count: 1 }] }
          }
          pages++
          return { session_id: sid, messages: [] }
        },
        async () => Buffer.alloc(0),
        () => id + ':one',
      )
      return {
        shots,
        resume,
        list: () => shots.command({ action: 'list', profile }),
        cost: () => [reads, pages],
      }
    }
    const a = make(front),
      b = make(back)
    const pending = Promise.all([a.list(), b.list(), a.list(), b.list()])
    a.shots.forget(profile, sid)
    b.resume()
    a.resume()
    await pending
    assert.deepEqual(a.cost(), [1, 0])
    assert.deepEqual(b.cost(), [1, 1])
    await Promise.all([a.list(), b.list()])
    assert.deepEqual(a.cost(), [2, 1])
    assert.deepEqual(b.cost(), [2, 1])
  })

  test(`${front} in front: project and session invalidation leaves the peer's forced read alone`, async () => {
    const scope = (gatewayId: string, pluginAccountScope: string) =>
      gatewayScope({ gatewayId, pluginAccountScope } as HostInfo)
    const a = scope(front, 'one'),
      b = scope(back, 'one'),
      c = scope(front, 'two')
    const key = JSON.stringify([profile, sid])
    for (const domain of ['projects', 'sessions'] as const) {
      invalidateSessionCache()
      const opts = { profile, domain, force: true }
      let calls = 0
      const read = (owner: string) =>
        fetchShared(
          owner,
          key,
          async () => {
            calls++
            await tick()
            return owner
          },
          opts,
        )
      const old = read(a),
        peer = read(b)
      invalidateSessionCache({ scope: a })
      assert.deepEqual(await Promise.all([old, peer, read(c), read(b)]), [a, b, c, b])
      assert.equal(calls, 3)
      assert.equal(readCached(a, key), undefined)
      assert.equal(readCached(b, key)?.value, b)
      assert.equal(readCached(c, key)?.value, c)
    }
  })

  test(`${front} in front: search cancellation, schema, defaults and Kanban flights are owner-local`, async () => {
    const make = (gateway: string) => {
      const resets: Array<() => void> = []
      let account = 'one',
        searches = 0,
        schemas = 0,
        defaults = 0,
        cards = 0
      const label = () => gateway + ':' + account
      const http: GatewayHttp = async (request) => {
        const source = label()
        const path = request.path
        if (path === '/api/sessions/search') {
          searches++
          await tick()
          return { results: [{ session_id: sid }] }
        }
        if (path.startsWith('/api/sessions/'))
          return { profile, session_id: sid, messages: [{ role: 'assistant', content: 'hello ' + source }] }
        if (path === '/api/config/schema') {
          schemas++
          await tick()
          return { fields: { 'agent.max_turns': { type: 'number' } } }
        }
        if (path === '/api/config/defaults') {
          defaults++
          return { agent: { max_turns: 8 } }
        }
        if (path === '/api/config/issues') return { issues: [] }
        if (path === '/api/config') return { agent: { max_turns: 8 } }
        if (path.endsWith('/boards')) {
          cards++
          await tick()
          return { current: 'default', boards: [{ slug: 'default', name: 'Default' }] }
        }
        if (path.endsWith('/board'))
          return {
            latest_event_id: 1,
            columns: [
              {
                name: 'ready',
                tasks: [
                  {
                    id: 'card',
                    title: source,
                    status: 'ready',
                    priority: 1,
                    assignee: profile,
                    session_id: sid,
                    created_at: 10,
                  },
                ],
              },
            ],
          }
        throw Error(path)
      }
      const register = (fn: () => void) => {
        resets.push(fn)
      }
      const cfg = gatewayConfig(http, label, undefined, undefined, register)
      const board = remoteKanban(
        http,
        async () => Buffer.alloc(0),
        async () => ({ ok: true }),
        { known: () => true },
        label,
        undefined,
        register,
      )
      const list = async () => ({
        scope: 'stored' as const,
        sessions: [
          {
            id: sid,
            session_id: sid,
            title: 'Chat',
            source: 'gui',
            started_at: 1,
            message_count: 1,
            running: false,
          },
        ],
      })
      const search = () => searchMessages(http, list, { profile, query: 'hello' })
      const read = async () => {
        const [, rows, hits] = await Promise.all([
          cfg.agentConfig({ profile }),
          board.agentChatCards({ profile }),
          search(),
        ])
        assert.equal(rows[0]?.title, label())
        assert.ok(JSON.stringify(hits).includes(label()), JSON.stringify(hits))
      }
      return {
        read,
        search,
        counts: () => [schemas, defaults, cards, searches],
        reset() {
          cancelSearches(http)
          for (const fn of resets) fn()
          account = 'two'
        },
      }
    }
    const a = make(front),
      b = make(back)
    await Promise.all([a.read(), b.read(), a.read(), b.read()])
    assert.deepEqual(a.counts(), [1, 1, 1, 1])
    assert.deepEqual(b.counts(), [1, 1, 1, 1])
    const old = assert.rejects(a.search(), { name: 'AbortError' }),
      live = b.read()
    a.reset()
    await Promise.all([old, live, a.read()])
    assert.deepEqual(a.counts(), [2, 2, 2, 3])
    assert.deepEqual(b.counts(), [1, 1, 1, 2])
  })

  test(`${front} in front: closed gateway verification pools only its own transport`, async () => {
    const make = (gateway: string) => {
      let spawns = 0
      class Wire extends EventEmitter {
        start() {}
        drain() {}
        kill() {}
        async request() {
          await tick()
          return {
            session_id: sid,
            rows: [
              { role: 'user', text: 'Question', row_id: 1 },
              { role: 'assistant', text: gateway, row_id: 2 },
            ],
          }
        }
      }
      const wire = () => new Wire() as unknown as GatewayClient
      const source = hermesAlerts(wire(), { changed() {}, asked() {}, settled() {} }, () => {
        spawns++
        return wire()
      })
      return {
        close: source.close,
        count: () => spawns,
        verify: async () =>
          (await source.verify!({ sid, profile, main: false, busy: false, at: now, preview: 'Same' }))?.text,
      }
    }
    const a = make(front),
      b = make(back)
    try {
      assert.deepEqual(await Promise.all([a.verify(), b.verify(), b.verify(), a.verify()]), [
        front,
        back,
        back,
        front,
      ])
      assert.deepEqual([a.count(), b.count()], [1, 1])
    } finally {
      a.close()
      b.close()
    }
  })

  test(`${front} in front: exact evidence wins at the five-second boundary, never equal words`, async () => {
    const entry = {
      id: 'same-input',
      profile,
      sid,
      text: 'same words',
      time: now,
      after: 1,
      afterAt: now,
      files: [],
      admission: 'admission',
    }
    const check = async (gateway: string, receipt = false) => {
      let pages = 0
      const client = {
        request: async (method: string) => {
          if (method === 'prompt.receipt')
            return {
              admission_id: receipt ? entry.admission : 'other',
              ref: { session_id: sid, profile_id: profile },
              status: 'queued',
            }
          pages++
          return {
            session_id: sid,
            next_cursor: pages === 1 ? 'older' : null,
            rows: [
              {
                row_id: 10 - pages,
                role: 'user',
                text: entry.text,
                timestamp: (now - 5000) / 1000,
                input_id: pages === 2 && gateway === front ? entry.id : undefined,
              },
            ],
          }
        },
      } as unknown as GatewayClient
      const ids = await Delivery.confirm({ client: () => client }, profile, sid, [entry])
      return [pages, ids.has(entry.id)]
    }
    assert.deepEqual(await Promise.all([check(front), check(back), check(front, true)]), [
      [2, true],
      [2, false],
      [0, true],
    ])
  })

  test(`${front} in front: lock forgets plaintext and late writes cannot repopulate it`, async (t) => {
    const base = mkdtempSync(join(tmpdir(), 'hq-test-'))
    t.after(() => rmSync(base, { recursive: true, force: true }))
    let decrypts = 0
    const cipher = {
      isEncryptionAvailable: () => true,
      encryptString: (s: string) => Buffer.from(s),
      decryptString: (b: Buffer) => {
        decrypts++
        return b.toString()
      },
    }
    const make = (gateway: string) => {
      const path = join(base, gateway)
      const file = new SealedFile<string[]>(path, cipher, 'journal')
      const record = new PrivateRecord(
        join(path, 'settings.bin'),
        cipher,
        (v): v is string => typeof v === 'string',
      )
      file.save([gateway, profile, sid])
      record.write(gateway)
      return { file, record }
    }
    const a = make(front),
      b = make(back)
    const pending = a.file.saveAsync([front, profile, sid, 'latest'])
    SealedFile.forgetCache(join(base, front))
    PrivateRecord.forgetCache(join(base, front))
    await pending
    const before = decrypts
    assert.equal(b.file.peek()?.[0], back)
    assert.equal(decrypts, before)
    assert.deepEqual(a.file.peek(), [front, profile, sid, 'latest'])
    assert.equal(a.record.peek(), front)
    assert.equal(b.record.peek(), back)
    assert.equal(decrypts, before + 2)
    PrivateRecord.forgetCache()
    assert.equal(b.record.peek(), back)
    assert.equal(decrypts, before + 3)
  })
}
