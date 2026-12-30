import { setTimeout as delay } from 'node:timers/promises'
import { test, expect, Fixture, jasper } from './support/fixture'
import { base, installStudio } from './support/studio'

test.skip(process.platform !== 'darwin', 'Mac All Gateways')
test('a profile-scoped global notice does not fan out into every Bot’s pins and preview', async ({ hq: { page, app } }) => {
  const long = !!process.env.HQ_OPEN_IDLE
  test.setTimeout(long ? 180000 : 45000)
  const studio = new Fixture()
  try {
    await jasper(page)
    await installStudio(app, studio)
    await app.evaluate(({ ipcMain }, { base, slow }) => {
      const g = globalThis as any
      g.studioAttempts = 1
      const inner = globalThis.fetch
      const calls: { at: number; op: string; profile: string; win?: number }[] = g.idleCalls = []
      const handlers = (ipcMain as any)._invokeHandlers, invoke = handlers.get('hq:call')
      handlers.set('hq:call', async (event: any, op: string, q: any) => {
        if (!['sessions','preview','readMark','roster','open'].includes(op)) return invoke(event, op, q)
        const request = { at: Date.now(), op: op === 'sessions' ? `sessions.${q.scope}` : op, profile: q?.profile, win: event.sender.id }
        calls.push(request)
        try { return await invoke(event, op, q) } catch (e) {
          calls.push({ ...request, op: op + (String(e).includes('could not confirm the request') ? '.unconfirmed' : '.error') })
          throw e
        }
      })
      globalThis.fetch = async (input, init) => {
        const url = new URL(input instanceof Request ? input.url : input)
        if (url.origin !== base) return inner(input, init)
        const profile = url.searchParams.get('profile') || 'default'
        const list = url.pathname === '/api/sessions'
        if (url.pathname === '/api/profiles/sessions') return new Response(null, { status: 404 })
        if (!list && !/^\/api\/sessions\/[^/]+$/.test(url.pathname)) return inner(input, init)
        calls.push({ at: Date.now(), op: list ? 'GET list' : 'GET detail', profile })
        if (slow) await new Promise(resolve => setTimeout(resolve, 210))
        if (!list) {
          if (['jasper','tulip','orbit','milo'].includes(profile)) throw Error('Fixture unreachable')
          return Response.json({ id: url.pathname.split('/').pop(), profile, last_read_at: null, last_active: 100 })
        }
        const offset = Number(url.searchParams.get('offset'))
        const total = ['default','scout','tulip','orbit'].includes(profile) ? 5 : 125
        const sessions = Array.from({ length: Math.min(100, total - offset) }, (_, i) => ({
          id: `${profile}-history-${offset + i}`, profile, message_count: 2, pinned: false, unread: false, title: 'Notebook', last_active: 100,
        }))
        return Response.json({ total, offset, sessions })
      }
    }, { base, slow: long })
    const opened = app.waitForEvent('window')
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    const remote = await opened
    await jasper(remote)
    await remote.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await remote.locator('.side-top .page-heading button').click()
    await remote.getByRole('menuitemradio', { name: /^All Gateways/ }).click()
    await expect(remote.getByRole('button', { name: 'Atlas · This Mac', exact: true })).toBeVisible()
    await remote.bringToFront()
    const owner = await (await app.browserWindow(remote)).evaluate(w => w.webContents.id)
    const log = () => app.evaluate(() => (globalThis as any).idleCalls as { at: number; op: string; profile: string; win?: number }[])
    await expect.poll(async () => (await log()).filter(x => x.op === 'GET list').length, { timeout: 15000 }).toBeGreaterThanOrEqual(18)
    await expect.poll(() => studio.sockets.has('atlas') && studio.sockets.has('jasper')).toBe(true)
    const summary = async (start: number, stop: number) => {
      const requests = (await log()).filter(x => x.at >= start && x.at < stop && (x.win == null || x.win === owner))
      const counts: Record<string,number> = {}
      for (const x of requests) counts[x.op] = (counts[x.op] ?? 0) + 1
      const pins = requests.filter(x => x.op === 'sessions.pinned').map(x => x.profile)
      const previews = requests.filter(x => x.op === 'preview').map(x => x.profile)
      console.log('IDLE', { ms: stop - start, counts, profiles: new Set(pins).size, previewProfiles: new Set(previews).size })
      return { counts, pins, previews }
    }
    if (long) {
      // Fixed observation windows only. No UI input, focus or artificial retries.
      await delay(8000)
      const start = Date.now()
      await delay(60000)
      const still = await summary(start, start + 60000)
      expect.soft(still.counts['readMark.unconfirmed'] ?? 0).toBeGreaterThan(0)
      expect.soft(still.counts['GET list'] ?? 0).toBe(0)
      expect.soft(still.counts.readMark ?? 0).toBeLessThanOrEqual(studio.profiles.length)
      expect.soft(still.counts.preview ?? 0).toBeLessThanOrEqual(studio.profiles.length)
    }
    const start = Date.now()
    for (let seq = 1; seq <= (long ? 12 : 1); ++seq) {
      // Hermes broadcasts the same session-less frame to all live transports.
      const payload = { profiles: ['atlas'], changes: [{ profile: 'atlas', seq, session_ids: ['atlas-main'] }], broadcast_id: `epoch:${seq}` }
      for (const socket of studio.gateway.clients) if (socket.readyState === 1)
        socket.send(JSON.stringify({ jsonrpc: '2.0', method: 'event', params: { type: 'sessions.changed', session_id: '', payload } }))
      if (long) await delay(Math.max(0, start + 5000 * seq - Date.now()))
    }
    if (!long) await expect.poll(async () => (await log()).some(x => x.at >= start && x.win === owner && x.op === 'preview' && x.profile === 'atlas')).toBe(true)
    const busy = await summary(start, long ? start + 60000 : Date.now() + 1)
    expect.soft(busy.pins).toEqual(Array(long ? 12 : 1).fill('atlas'))
    const scopedPreviews = busy.previews.filter(x => x === 'atlas')
    if (long) {
      // Main coalesces renderer previews on a six-second cadence. Twelve
      // five-second notices still invalidate pins, but need not read text twelve times.
      expect.soft(scopedPreviews.length).toBeGreaterThanOrEqual(9)
      expect.soft(scopedPreviews.length).toBeLessThanOrEqual(11)
      expect.soft(busy.previews.every(profile => profile === 'atlas')).toBe(true)
    } else {
      expect.soft(scopedPreviews).toHaveLength(1)
      expect(busy.previews).toEqual(['atlas'])
    }
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
