import { test, expect, Fixture, jasper } from './support/fixture'
import { installStudio } from './support/studio'
import { services } from './support/services'
import type { ElectronApplication, Page } from '@playwright/test'
import { resolve } from 'node:path'

const origin = 'https://studio.example.com:10000'
test.use({ withAgent: true })
async function front(app: ElectronApplication, page: Page, active: boolean) {
  await page.evaluate(active => { document.hasFocus = () => active }, active)
  const window = await app.browserWindow(page)
  await window.evaluate((window, active) => {
    window.isFocused = () => active
    window.emit(active ? 'focus' : 'blur')
  }, active)
}
function canonical(f: Fixture) {
  for (const profile of f.profiles) {
    const latest = f.threads.get(profile.name + '-main')!.at(-1)!
    profile.canonical_session = { id: profile.name + '-main', last_active: latest.timestamp, preview: latest.text }
  }
}
async function readServices(app: ElectronApplication, local: Fixture, remote: Fixture) {
  const marks = new Map<string, number>()
  const own = services(local, ({ profile, path, method, body }) => {
    if (path.includes('/viewing/')) return { ok: true, ttl: 45 }
    if (!path.startsWith('/api/sessions/')) return 404
    const sid = decodeURIComponent(path.slice('/api/sessions/'.length)), activity = local.threads.get(sid)?.at(-1)?.timestamp ?? 0
    if (method === 'PATCH') { marks.set(sid, body.unread ? 0 : activity); return { ok: true, session_id: sid } }
    return { id: sid, profile, last_read_at: marks.get(sid) ?? activity, last_active: activity, runtime_revision: 4, runtime_generation: 1 }
  })
  await app.evaluate((_, { origin, activities }) => {
    const fetch = globalThis.fetch, marks = new Map<string, number>(), calls: any[] = []
    ;(globalThis as any).unreadCalls = calls
    ;(globalThis as any).unreadActivities = activities
    globalThis.fetch = async (input, init) => {
      const url = new URL(input instanceof Request ? input.url : input)
      if (url.hostname === '127.0.0.1') return (globalThis as any).studioLoopback(input, init)
      if (url.origin === origin && url.pathname.includes('/viewing/')) return Response.json({ ok: true, ttl: 45 })
      if (url.origin === origin && url.pathname.startsWith('/api/sessions/')) {
        const sid = decodeURIComponent(url.pathname.slice('/api/sessions/'.length)), profile = url.searchParams.get('profile') || 'default'
        const method = init?.method || 'GET', body = JSON.parse(String(init?.body || '{}'))
        calls.push({ profile, sid, method, body })
        const activity = activities[sid] || 0
        if (method === 'PATCH') {
          if (body.expected_revision !== 4 || body.expected_generation !== 1) throw Error('Missing fixture revision fence')
          marks.set(sid, body.unread ? 0 : activity)
          return Response.json({ ok: true, session_id: sid })
        }
        return Response.json({ id: sid, profile, last_read_at: marks.get(sid) ?? activity, last_active: activity, runtime_revision: 4, runtime_generation: 1 })
      }
      return fetch(input, init)
    }
  }, { origin, activities: Object.fromEntries([...remote.threads].map(([sid, rows]) => [sid, rows.at(-1)?.timestamp ?? 0])) })
  return async () => ({ local: own.filter(c => c.method === 'PATCH').map(c => ({ profile: c.profile, sid: c.path.slice('/api/sessions/'.length), body: c.body })),
    remote: await app.evaluate(() => (globalThis as any).unreadCalls.filter((c: any) => c.method === 'PATCH') as { profile: string; sid: string; body: Record<string, unknown> }[]) })
}
async function enableSync(page: Page) {
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  const panel = page.getByRole('dialog', { name: 'Settings', exact: true })
  await panel.getByRole('button', { name: 'Backup & recovery' }).click()
  await panel.getByRole('switch', { name: /Session order/ }).click()
  await panel.getByRole('button', { name: 'Enable sync' }).click()
  await page.keyboard.press('Escape')
}
async function markUnread(page: Page) {
  await page.getByTitle('Jasper', { exact: true }).click({ button: 'right' })
  const unread = page.getByRole('menuitem', { name: 'Mark as unread', exact: true })
  if (!await unread.count()) {
    await page.getByRole('menuitem', { name: 'Mark as read', exact: true }).click()
    await page.getByTitle('Jasper', { exact: true }).click({ button: 'right' })
  }
  await unread.click()
}
const entry = (page: Page, gateway: string) => page.locator('#bot-list').getByRole('button', { name: 'Jasper · ' + gateway, exact: true })
const dot = (bot: ReturnType<typeof entry>) => bot.locator('xpath=ancestor::*[contains(concat(" ",normalize-space(@class)," ")," bot-entry ")][1]').locator('.all-gateway-unread')

for (const host of ['This Mac', 'Studio'] as const) for (const closed of [false, true]) for (const sync of [false, true])
test(`All Gateways read: host=${host}, source=${closed ? 'closed' : 'open'}, sync=${sync}`, async ({ hq: { app, page, server, resize, relaunch } }) => {
  test.setTimeout(120000)
  const studio = new Fixture()
  try {
    canonical(server); canonical(studio)
    const sockets = new Map<Fixture, Set<import('ws').WebSocket>>()
    for (const f of [server, studio]) {
      const joined = new Set<import('ws').WebSocket>(); sockets.set(f, joined)
      f.gateway.on('connection', (ws, request) => { if (request.url === '/jasper') joined.add(ws) })
    }
    await installStudio(app, studio, false, origin)
    const writes = await readServices(app, server, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), origin)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find(w => w !== page)!
    await jasper(remote)
    await page.reload(); await jasper(page); await resize(1280, 840)
    const viewer = host === 'This Mac' ? page : remote, source = host === 'This Mac' ? remote : page
    const fixture = host === 'This Mac' ? studio : server, sourceName = host === 'This Mac' ? 'Studio' : 'This Mac'
    await front(app, source, false)
    await front(app, viewer, true)
    await app.evaluate(({ powerMonitor }) => { powerMonitor.getSystemIdleState = () => 'active'; powerMonitor.emit('user-did-become-active') })
    if (sync) await enableSync(source)
    await markUnread(source)
    if (sync) await expect.poll(async () => {
      const calls = await writes(), sourceWrites = host === 'This Mac' ? calls.remote : calls.local
      return sourceWrites.filter(c => c.profile === 'jasper' && c.body.unread === true).length
    }).toBeGreaterThan(0)
    const before = await writes()
    const previousReads = (host === 'This Mac' ? before.remote : before.local).filter(c => c.profile === 'jasper' && c.body.unread === false).length
    await source.getByTitle('Scout', { exact: true }).click()
    const latest = fixture.threads.get('jasper-main')!.at(-1)!
    latest.text = latest.content = 'The cobalt sample is ready.'
    await viewer.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    if (closed) await source.close()
    await viewer.locator('.side-top .page-heading button').click()
    await viewer.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    const bot = entry(viewer, sourceName)
    await expect(dot(bot)).toHaveCount(1)
    await front(app, viewer, false)
    await bot.click()
    await expect(viewer.locator('#linked-composer')).toBeEnabled()
    await expect(viewer.locator('.all-gateway-chat .assistant').last()).toContainText('The cobalt sample is ready.')
    await viewer.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
    await expect(dot(bot)).toHaveCount(1)
    await viewer.getByRole('button', { name: 'Settings', exact: true }).click()
    await front(app, viewer, true)
    await expect(viewer.getByRole('dialog', { name: 'Settings', exact: true })).toBeVisible()
    await expect(dot(bot)).toHaveCount(1)
    await viewer.keyboard.press('Escape')
    await bot.scrollIntoViewIfNeeded()
    if (process.env.HQ_UNREAD_CAPTURE === 'before' && host === 'This Mac' && !closed && !sync)
      await viewer.screenshot({ path: resolve(process.env.HQ_UNREAD_EVIDENCE!, 'before.png') })
    await expect(dot(bot)).toHaveCount(0, { timeout: 1000 })
    await expect(bot.locator('.all-gateway-copy small')).toContainText('The cobalt sample is ready.', { timeout: 1000 })
    if (process.env.HQ_UNREAD_CAPTURE === 'after' && host === 'This Mac' && !closed && !sync)
      await viewer.screenshot({ path: resolve(process.env.HQ_UNREAD_EVIDENCE!, 'after.png') })
    if (!closed) await expect.poll(() => source.evaluate(() => JSON.parse(localStorage.getItem('hq.settings') || '{}').unread || [])).not.toContain('jasper')
    if (sync) {
      await expect.poll(async () => {
        const calls = await writes(), sourceWrites = host === 'This Mac' ? calls.remote : calls.local
        return sourceWrites.filter(c => c.profile === 'jasper' && c.sid === 'jasper-main' && c.body.unread === false).length
      }).toBeGreaterThan(previousReads)
    } else {
      const calls = await writes()
      expect(calls.local).toHaveLength(0); expect(calls.remote).toHaveLength(0)
    }
    // A reply after the read must count again even with the source window closed.
    await front(app, viewer, false)
    const rows = fixture.threads.get('jasper-main')!, prior = rows.at(-1)!
    rows.push({ ...prior, row_id: rows.length + 1, timestamp: prior.timestamp + 90,
      text: 'The amber sample is ready too.', content: 'The amber sample is ready too.' })
    canonical(fixture)
    if (host === 'This Mac') await app.evaluate((_, activity) => { (globalThis as any).unreadActivities['jasper-main'] = activity }, rows.at(-1)!.timestamp)
    fixture.active.set('jasper-main', 'next-reply')
    for (const [type, payload] of [['message.start', {}], ['message.complete', { text: 'The amber sample is ready too.', status: 'completed' }]] as const) {
      const seq = (fixture.seq.get('jasper-main') ?? 0) + 1; fixture.seq.set('jasper-main', seq)
      const frame = JSON.stringify({ jsonrpc: '2.0', method: 'event', params: { type, payload, session_id: 'jasper-main',
        seq, replay_epoch: 'epoch', execution_generation: 1, admission_id: 'next-reply' } })
      for (const ws of sockets.get(fixture)!) if (ws.readyState === 1) ws.send(frame)
    }
    fixture.active.delete('jasper-main')
    await expect(viewer.locator('.all-gateway-chat .assistant').last()).toContainText('The amber sample is ready too.')
    await expect(dot(bot)).toHaveCount(1, { timeout: 1000 })
    await front(app, viewer, true)
    await expect(dot(bot)).toHaveCount(0, { timeout: 1000 })
    await viewer.reload()
    await expect(dot(entry(viewer, sourceName))).toHaveCount(0)
    if (host === 'This Mac' && closed && !sync) {
      const restored = await relaunch()
      await installStudio(restored.app, studio, false, origin, true)
      await readServices(restored.app, restored.server, studio)
      for (const window of restored.app.windows()) await front(restored.app, window, false)
      await restored.page.evaluate(() => window.hq.call('gatewayUse', { id: '' }))
      await expect.poll(async () => Promise.all(restored.app.windows().map(async page => (await page.evaluate(() => window.hq.call('gatewayTabs', {}))).id))).toContain('')
      const windows = await Promise.all(restored.app.windows().map(async page => ({ page, id: (await page.evaluate(() => window.hq.call('gatewayTabs', {}))).id })))
      const local = windows.find(w => w.id === '')!.page
      for (const other of windows) if (other.page !== local) await other.page.close()
      await front(restored.app, local, true)
      const tabs = await local.evaluate(() => window.hq.call('gatewayTabs', {}))
      if (!tabs.presentation) {
        await local.locator('.side-top .page-heading button').click()
        await local.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
      }
      await expect(entry(local, sourceName)).toBeVisible({ timeout: 20000 })
      await expect(dot(entry(local, sourceName))).toHaveCount(0)
    }
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

async function reply(app: ElectronApplication, fixture: Fixture, sockets: Map<Fixture, Set<import('ws').WebSocket>>,
  host: string, admission: string, text: string, at?: number) {
  const rows = fixture.threads.get('jasper-main')!, prior = rows.at(-1)!
  rows.push({ ...prior, row_id: rows.length + 1, timestamp: at ?? prior.timestamp + 90,
    text, content: text })
  canonical(fixture)
  if (host === 'This Mac') await app.evaluate((_, activity) => { (globalThis as any).unreadActivities['jasper-main'] = activity }, rows.at(-1)!.timestamp)
  fixture.active.set('jasper-main', admission)
  for (const [type, payload] of [['message.start', {}], ['message.complete', { text, status: 'completed' }]] as const) {
    const seq = (fixture.seq.get('jasper-main') ?? 0) + 1; fixture.seq.set('jasper-main', seq)
    const frame = JSON.stringify({ jsonrpc: '2.0', method: 'event', params: { type, payload, session_id: 'jasper-main',
      seq, replay_epoch: 'epoch', execution_generation: 1, admission_id: admission } })
    for (const ws of sockets.get(fixture)!) if (ws.readyState === 1) ws.send(frame)
  }
  fixture.active.delete('jasper-main')
}

for (const host of ['This Mac', 'Studio'] as const)
test(`a later read in the Bot's own window supersedes a peer receipt in ${host}`, async ({ hq: { app, page, server } }) => {
  const studio = new Fixture()
  try {
    canonical(server); canonical(studio)
    const sockets = new Map<Fixture, Set<import('ws').WebSocket>>()
    for (const f of [server, studio]) {
      const joined = new Set<import('ws').WebSocket>(); sockets.set(f, joined)
      // Startup already opened the local owner's socket before the test began.
      const existing = f.sockets.get('jasper')
      if (existing) joined.add(existing)
      f.gateway.on('connection', (ws, request) => { if (request.url === '/jasper') joined.add(ws) })
    }
    await installStudio(app, studio, false, origin)
    await readServices(app, server, studio)
    await app.evaluate(({ powerMonitor }) => {
      ;(globalThis as any).studioAttempts = 1
      powerMonitor.getSystemIdleState = () => 'active'
      powerMonitor.emit('user-did-become-active')
    })
    const opened = app.waitForEvent('window')
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), origin)
    const remote = await opened
    await jasper(remote)
    await page.reload(); await jasper(page)
    const viewer = host === 'This Mac' ? page : remote, source = host === 'This Mac' ? remote : page
    const fixture = host === 'This Mac' ? studio : server, name = host === 'This Mac' ? 'Studio' : 'This Mac'
    await front(app, source, false)
    await front(app, viewer, true)
    await markUnread(source)
    await source.getByTitle('Scout', { exact: true }).click()
    await viewer.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    for (const window of [source, viewer]) {
      await window.locator('.side-top .page-heading button').click()
      await window.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    }
    const both = async (count: number) => {
      for (const window of [source, viewer]) {
        await expect(entry(window, name)).toBeVisible()
        await expect(dot(entry(window, name))).toHaveCount(count)
        await expect(dot(entry(window, host))).toHaveCount(0)
      }
    }
    await both(1)
    await entry(viewer, name).click()
    await expect(viewer.locator('#linked-composer')).toBeEnabled()
    await both(0)
    // Leave the linked chat inactive so the next receipt can only be the owner's.
    await front(app, viewer, false)
    const second = 'The second swatch is ready.'
    await reply(app, fixture, sockets, host, 'second-swatch', second, Date.now() / 1000)
    await expect(viewer.locator('.all-gateway-chat .assistant').last()).toContainText(second)
    await both(1)
    await front(app, source, true)
    await entry(source, name).click()
    await expect(source.locator('.chat .assistant').last()).toContainText(second)
    await both(0)
    await front(app, source, false)
    const third = 'The final swatch is ready.'
    await reply(app, fixture, sockets, host, 'third-swatch', third, Date.now() / 1000)
    await expect(viewer.locator('.all-gateway-chat .assistant').last()).toContainText(third)
    await both(1)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
