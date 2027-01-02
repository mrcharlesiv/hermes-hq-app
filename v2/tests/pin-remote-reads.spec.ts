// What the chats under Bots cost on a signed-in remote gateway: ten Bots, one
// of them with 250 chats. Pinned lists come from GET /api/sessions there.
import { test, expect, Fixture, jasper, otherChats } from './support/fixture'
import { base, installStudio } from './support/studio'

const measureOnly = !!process.env.HQ_MEASURE_ONLY

test('a signed-in remote gateway reads pins from its session list, 100 chats at a time', async ({ hq }) => {
  test.setTimeout(150000)
  const { app, page } = hq
  const studio = new Fixture()
  studio.profiles.splice(10)
  const rows: Record<string, unknown>[] = []
  for (const bot of studio.profiles) {
    const count = bot.name === 'atlas' ? 250 : 3
    for (let i = 0; i < count; i++) {
      const id = bot.name + '-' + String(i).padStart(3, '0')
      const title = bot.name + ' sample ' + i
      studio.threads.set(id, [{ row_id: 1, role: 'assistant', text: title }])
      studio.titles.set(id, title)
      // Newest first. Chat 230 of the long list is far past the first pages.
      rows.push({ id, title, profile: bot.name, message_count: 1, started_at: 1_800_000_000 - i, last_active: 1_800_000_000 - i })
    }
  }
  studio.pinnedSessions.add('atlas-230')
  try {
    await installStudio(app, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await app.evaluate((_electron, data) => {
      const g = globalThis as any, inner = globalThis.fetch
      g.rows = data.rows
      g.pins = ['atlas-230']
      g.http = []
      globalThis.fetch = async (input: any, init?: any) => {
        const url = new URL(input instanceof Request ? input.url : input)
        const all = url.pathname === '/api/profiles/sessions'
        if (url.origin !== data.base || !all && url.pathname !== '/api/sessions') return inner(input, init)
        const profile = url.searchParams.get('profile') ?? 'default'
        const offset = Number(url.searchParams.get('offset') ?? 0), limit = Number(url.searchParams.get('limit') ?? 20)
        g.http.push({ path: url.pathname, profile, offset })
        const owned = g.rows.filter((row: any) => all && profile === 'all' || row.profile === profile)
        return Response.json({ total: owned.length, offset,
          sessions: owned.slice(offset, offset + limit).map((row: any) => ({ ...row, pinned: g.pins.includes(row.id) })) })
      }
    }, { base, rows })
    await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find((w) => w !== page)!
    await jasper(remote)
    await remote.waitForTimeout(3000)

    type Read = { path: string; profile: string; offset: number }
    const mark = async () => ({
      http: (await app.evaluate(() => (globalThis as any).http as Read[])).length,
      list: studio.calls.filter((c) => c.method === 'session.list' && !c.params.title).length,
    })
    const since = async (from: { http: number; list: number }) => {
      const http = (await app.evaluate(() => (globalThis as any).http as Read[])).slice(from.http)
      const list = studio.calls.filter((c) => c.method === 'session.list' && !c.params.title).slice(from.list)
      const one = http.filter((r) => r.path === '/api/sessions')
      return { sessions: one.length, atlas: one.filter((r) => r.profile === 'atlas').length,
        profiles: http.length - one.length, list: list.length, bots: new Set(one.map((r) => r.profile)).size }
    }

    let from = await mark()
    await app.evaluate(() => { (globalThis as any).http.length = 0 })
    from.http = 0
    await remote.reload()
    await jasper(remote)
    await remote.waitForTimeout(6000)
    const load = await since(from)

    // Pin one of the long Bot's chats from its own Sessions list.
    await remote.locator('.bot-button[data-profile="atlas"]').click()
    await expect(remote.locator('.chat-title')).toContainText('Atlas')
    await remote.getByRole('button', { name: 'Other chats with Atlas' }).click()
    await otherChats(remote).getByRole('button', { name: /atlas sample 1\b/ }).first().click({ button: 'right' })
    await remote.waitForTimeout(3000)
    from = await mark()
    await app.evaluate(() => { (globalThis as any).pins.push('atlas-001') })
    await remote.getByRole('menuitem', { name: 'Pin chat', exact: true }).click()
    await expect.poll(() => studio.pinnedSessions.has('atlas-001')).toBe(true)
    await remote.waitForTimeout(5000)
    const pin = await since(from)

    // The long Bot replies while another chat is open.
    await jasper(remote)
    await remote.waitForTimeout(3000)
    from = await mark()
    studio.send('atlas', 'atlas-main', 'message.complete', { text: 'Done.', status: 'completed' }, 'sample-run')
    studio.send('atlas', 'atlas-main', 'sessions.changed', {})
    await remote.waitForTimeout(5000)
    const turn = await since(from)
    from = await mark()
    await remote.waitForTimeout(5000)
    const idle = await since(from)

    console.log('REMOTE_READS ' + JSON.stringify({ load, pin, turn, idle }))
    if (measureOnly) return
    const under = remote.getByRole('group', { name: 'Chats under Atlas' })
    await expect(under).toContainText('atlas sample 230')
    // One read for each short Bot shown as a row, three for the 250 chats.
    expect(load.sessions).toBeLessThanOrEqual(load.bots + 2 * 2)
    expect(load.atlas).toBeGreaterThanOrEqual(3)
    expect(turn.sessions).toBe(turn.atlas)
    expect(turn.atlas).toBeLessThanOrEqual(6)
    expect(idle).toMatchObject({ sessions: 0, profiles: 0, list: 0 })
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
