import { spawnSync } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { readFile } from 'node:fs/promises'
import type { ElectronApplication, Page } from '@playwright/test'
import { test, expect, jasper, Fixture } from './support/fixture'
import { base, installStudio } from './support/studio'
import { services } from './support/services'

test.use({ withAgent: true })

async function remoteViewing(app: ElectronApplication) {
  await app.evaluate((_, origin) => {
    const fetch = globalThis.fetch
    const calls: { method?: string; body: Record<string, unknown> }[] = []
    ;(globalThis as any).viewingCalls = calls
    globalThis.fetch = async (input, init) => {
      const url = new URL(input instanceof Request ? input.url : input)
      if (url.origin === origin && url.pathname.includes('/viewing/')) {
        calls.push({ method: init?.method, body: JSON.parse(String(init?.body || '{}')) })
        return Response.json({ ok: true, ttl: 45 })
      }
      if (url.hostname === '127.0.0.1') return (globalThis as any).studioLoopback(input, init)
      return fetch(input, init)
    }
  }, base)
  return (profile?: string) => app.evaluate((_, profile) =>
    (globalThis as any).viewingCalls.filter((c: any) => c.method === 'PUT' && (!profile || c.body.profile === profile)).length as number, profile)
}

test('enabling All Gateways in a running window keeps remote and own chat presence', async ({ hq: { app, page, server, resize, dir } }) => {
  test.setTimeout(120000)
  const studio = new Fixture()
  await app.evaluate(({ ipcMain }) => {
    const handlers = (ipcMain as any)._invokeHandlers, call = handlers.get('hq:call')
    ;(globalThis as any).integrationViewingAlerts = 0
    handlers.set('hq:call', (event: unknown, key: string, value: unknown) => {
      if (key === 'notify') (globalThis as any).integrationViewingAlerts++
      return call(event, key, value)
    })
  })
  const fileRow = studio.threads.get('jasper-main')![1]
  fileRow.text = fileRow.content = '[report.txt](/Users/me/report.txt)'
  try {
    await installStudio(app, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find(w => w !== page)!
    await jasper(remote)
    await page.reload()
    await jasper(page)
    await front(app, page, true)
    await resize(1300, 840)
    const own = services(server, ({ path }) => path.includes('/viewing/') ? { ok: true, ttl: 45 } : 404)
    const remotePuts = await remoteViewing(app)
    // Reproduce the reported direction first: the window owns the remote
    // gateway, while the local fixture is its peer.
    await front(app, page, false)
    await front(app, remote, true)
    await remote.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await remote.locator('.side-top .page-heading button').click()
    await remote.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    const ownRemote = remote.locator('#composer')
    await expect(ownRemote).toBeEnabled()
    await ownRemote.fill('Compare the brass samples.')
    await ownRemote.press('Enter')
    await expect(remote.locator('.chat .assistant').last()).toContainText('Received Compare the brass samples.')
    await expect.poll(() => remotePuts(), { timeout: 1000 }).toBeGreaterThan(0)
    // Two own chats, a peer, then return to own: this is the incident's order.
    await remote.locator('#bot-list').getByRole('button', { name: 'Scout · Studio', exact: true }).click()
    await expect(remote.locator('#composer')).toBeEnabled()
    await expect.poll(() => remotePuts('scout')).toBeGreaterThan(0)
    await remote.locator('#bot-list').getByRole('region', { name: 'This Mac', exact: true })
      .getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
    await expect(remote.locator('#linked-composer')).toBeEnabled()
    await expect.poll(() => own.filter(c => c.method === 'PUT').length).toBeGreaterThan(0)
    const beforeReturn = await remotePuts('jasper')
    await remote.locator('#bot-list').getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    await expect(remote.locator('#composer')).toBeEnabled()
    await expect.poll(() => remotePuts('jasper'), { timeout: 1000 }).toBeGreaterThan(beforeReturn)
    // File metadata remains in the store after Escape; only the modal covers
    // the conversation. Closing it must restore the same chat's presence.
    await remote.getByRole('link', { name: 'report.txt', exact: true }).click()
    await expect(remote.locator('.file-dialog')).toBeVisible()
    const afterPreview = await remotePuts('jasper')
    await remote.keyboard.press('Escape')
    await expect(remote.locator('.file-dialog')).toHaveCount(0)
    await expect.poll(() => remotePuts('jasper'), { timeout: 1000 }).toBeGreaterThan(afterPreview)
    const alertsBeforeReply = await app.evaluate(() => (globalThis as any).integrationViewingAlerts as number)
    await ownRemote.fill('Check the finish again.')
    await ownRemote.press('Enter')
    await expect(remote.locator('.chat .assistant').last()).toContainText('Received Check the finish again.')
    await expect(remote.locator('.chat').getByRole('button', { name: 'Stop reply', exact: true })).toHaveCount(0)
    const ownRow = remote.locator('#bot-list .bot-entry').filter({ has: remote.getByRole('button', { name: 'Jasper · Studio', exact: true }) })
    await expect(ownRow).not.toHaveClass(/\bunread\b/)
    await expect(ownRow.locator('.all-gateway-unread')).toHaveCount(0)
    await expect.poll(() => remote.evaluate(() => JSON.parse(localStorage.getItem('hq.settings') || '{}').unread || [])).not.toContain('jasper')
    await expect.poll(() => remotePuts('jasper'), { timeout: 1000 }).toBeGreaterThan(afterPreview)
    expect(await app.evaluate(() => (globalThis as any).integrationViewingAlerts as number)).toBe(alertsBeforeReply)
    const peerBefore = own.filter(c => c.method === 'PUT').length
    await remote.locator('#bot-list').getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
    await expect(remote.locator('#linked-composer')).toBeEnabled()
    await expect.poll(() => own.filter(c => c.method === 'PUT').length, { timeout: 1000 }).toBeGreaterThan(peerBefore)
    const scoutBefore = await remotePuts('scout')
    await remote.getByRole('tablist', { name: 'Open chats' }).getByRole('tab', { name: /^Scout/ }).click()
    await expect.poll(() => remotePuts('scout'), { timeout: 1000 }).toBeGreaterThan(scoutBefore)
    const jasperBefore = await remotePuts('jasper')
    await remote.getByRole('tablist', { name: 'Open chats' }).getByRole('tab', { name: /^Jasper.*Studio/ }).click()
    await expect.poll(() => remotePuts('jasper'), { timeout: 1000 }).toBeGreaterThan(jasperBefore)
    let offline = true
    const reject = (socket: import('ws').WebSocket) => { if (offline) socket.terminate() }
    studio.gateway.on('connection', reject)
    for (const socket of studio.gateway.clients) socket.terminate()
    await expect.poll(() => remote.locator('#composer:enabled').count()).toBe(0)
    const duringOffline = await remotePuts()
    await remote.waitForTimeout(500)
    expect(await remotePuts()).toBe(duringOffline)
    offline = false
    await expect(remote.locator('#composer')).toBeEnabled({ timeout: 20000 })
    await expect.poll(() => remotePuts(), { timeout: 1000 }).toBeGreaterThan(duringOffline)
    studio.gateway.off('connection', reject)
    await front(app, remote, false)
    await front(app, page, true)
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    await page.locator('#bot-list').getByRole('region', { name: 'Studio', exact: true })
      .getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    const composer = page.locator('#linked-composer')
    await expect(composer).toBeEnabled()
    await composer.fill('Compare the brass samples.')
    await composer.press('Enter')
    await expect(page.locator('.all-gateway-chat .assistant').last()).toContainText('Received Compare the brass samples.')
    await expect.poll(() => remotePuts()).toBeGreaterThan(0)
    await page.locator('#bot-list').getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
    await expect(page.locator('#composer')).toBeEnabled()
    await expect.poll(() => own.filter(c => c.method === 'PUT').length).toBeGreaterThan(0)
    const lines = (await readFile(join(dir, 'logs/app.log'), 'utf8')).split('\n').filter(line => line.includes('[viewing]'))
    expect(lines.some(line => line.endsWith('reporting start: visible'))).toBe(true)
    expect(lines.some(line => line.endsWith('reporting stop: covered'))).toBe(true)
    expect(lines.some(line => line.endsWith('reporting stop: no focus'))).toBe(true)
    expect(lines.every(line => /\[viewing\] reporting (?:start|stop): (?:visible|covered|no focus|not online|no owner|not ready|locked|idle|stopped)$/.test(line))).toBe(true)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
// Control fixture focus without taking focus from the Mac's actual foreground
// app. Native visibility still uses the real window; production guards are intact.
async function front(app: ElectronApplication, page: Page, active: boolean, signal = true) {
  await page.evaluate(active => { document.hasFocus = () => active }, active)
  const window = await app.browserWindow(page)
  await window.evaluate((window, { active, signal }) => {
    window.isFocused = () => active
    if (signal) window.emit(active ? 'focus' : 'blur')
  }, { active, signal })
}

test.beforeEach(async ({ hq: { app, page } }) => {
  await front(app, page, true, false)
  await app.evaluate(({ powerMonitor }) => { powerMonitor.getSystemIdleState = () => 'active'; powerMonitor.emit('user-did-become-active') })
})
test('relaunched All Gateways windows renew their own local and remote chats; idle withdraws', async ({ hq }) => {
  test.setTimeout(120000)
  const studio = new Fixture()
  try {
    await installStudio(hq.app, studio)
    await hq.app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await hq.page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => hq.app.windows().length).toBe(2)
    const remote = hq.app.windows().find(p => p !== hq.page)!
    await jasper(remote)
    const id = (await remote.evaluate(() => window.hq.call('gatewayTabs', {}))).id
    await hq.page.reload()
    await jasper(hq.page)
    await hq.page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    for (const page of [hq.page, remote]) {
      await page.locator('.side-top .page-heading button').click()
      await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
      await expect(page.locator('#composer')).toBeEnabled()
    }
    await front(hq.app, hq.page, true)
    const next = await hq.relaunch()
    await installStudio(next.app, studio)
    // The restored client already has its fictional identity; the HTTP stand-in
    // must recognize that identity before issuing its first replacement ticket.
    await next.app.evaluate(async (_, origin) => { await fetch(origin + '/api/auth/me', { headers: { authorization: 'Bearer fixture-access' } }) }, base)
    const remotePuts = await remoteViewing(next.app)
    const calls = services(next.server, ({ path }) => path.includes('/viewing/') ? { ok: true, ttl: 45 } : 404)
    await next.app.evaluate(({ powerMonitor }) => { powerMonitor.getSystemIdleState = () => 'active'; powerMonitor.emit('user-did-become-active') })
    await next.page.evaluate(() => window.hq.call('gatewayUse', { id: '' }))
    await next.page.evaluate(id => window.hq.call('gatewayUse', { id }), id)
    await expect.poll(() => next.app.windows().length).toBe(2)
    const windows = await Promise.all(next.app.windows().map(async page => ({ page, id: (await page.evaluate(() => window.hq.call('gatewayTabs', {}))).id })))
    const local = windows.find(w => w.id === '')!.page
    const restored = windows.find(w => w.id === id)!.page
    await expect(local.locator('#composer')).toBeEnabled()
    expect((await local.evaluate(() => window.hq.call('gatewayTabs', {}))).presentation).toBe(true)
    await front(next.app, local, true)
    await expect.poll(() => calls.filter(c => c.method === 'PUT').length, { timeout: 1000 }).toBeGreaterThan(0)
    // Restored remote sockets may have attempted DNS before the fictional
    // HTTPS adapter was installed in this new process.
    const reconnect = restored.getByRole('button', { name: 'Reconnect', exact: true })
    if (await reconnect.isVisible()) await reconnect.click()
    await expect(restored.locator('#composer')).toBeEnabled({ timeout: 20000 })
    expect((await restored.evaluate(() => window.hq.call('gatewayTabs', {}))).presentation).toBe(true)
    await front(next.app, local, false)
    await front(next.app, restored, true)
    await expect.poll(() => remotePuts('jasper'), { timeout: 1000 }).toBeGreaterThan(0)
    const before = await remotePuts()
    await restored.waitForTimeout(16000)
    expect(await remotePuts()).toBeGreaterThan(before)
    await next.app.evaluate(({ powerMonitor }) => { powerMonitor.getSystemIdleState = () => 'idle' })
    await restored.evaluate(() => window.hq.call('gatewayViewing', [{ profile: 'jasper', session: 'jasper-main' }]))
    const idle = await remotePuts()
    await restored.evaluate(() => window.hq.call('gatewayViewing', [{ profile: 'jasper', session: 'jasper-main' }]))
    expect(await remotePuts()).toBe(idle)
    expect(await next.app.evaluate(() => (globalThis as any).viewingCalls.at(-1).method)).toBe('DELETE')
    await next.app.evaluate(({ powerMonitor }) => { powerMonitor.getSystemIdleState = () => 'active'; powerMonitor.emit('user-did-become-active') })
    await expect.poll(() => remotePuts(), { timeout: 1000 }).toBeGreaterThan(idle)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

test('only a visible focused chat reports cross-device read presence, without push opt-in', async ({ hq: { app, page, server, resize } }) => {
  await resize(1300, 840)
  const calls = services(server, ({ path }) => path.includes('/viewing/') ? { ok: true, ttl: 45 } : 404)
  await jasper(page)
  await expect.poll(() => calls.some(c => c.method === 'PUT' && c.body.session === 'jasper-main')).toBe(true)
  const put = calls.find(c => c.method === 'PUT' && c.body.session === 'jasper-main')!
  expect(put.profile).toBe('default')
  expect(put.body).toEqual({ session: 'jasper-main', profile: 'jasper', ttl: 45 })
  expect(calls.some(c => c.path.includes('/devices/'))).toBe(false)
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  await front(app, page, false)
  await expect.poll(() => calls.some(c => c.method === 'DELETE' && c.path === put.path)).toBe(true)
  const covered = calls.length
  await page.waitForTimeout(500)
  expect(calls.slice(covered).filter(c => c.method === 'PUT')).toHaveLength(0)
  await page.keyboard.press('Escape')
  await front(app, page, true)
  await expect.poll(() => calls.filter(c => c.method === 'PUT' && c.body.session === 'jasper-main').length).toBeGreaterThan(1)
})

test('native hide and screen lock withdraw presence and reject stale renderer reads', async ({ hq: { app, page, server, resize } }) => {
  await resize(1300, 840)
  const calls = services(server, ({ path }) => path.includes('/viewing/') ? { ok: true } : 404)
  await jasper(page)
  await expect.poll(() => calls.filter(c => c.method === 'PUT').length).toBeGreaterThan(0)
  await front(app, page, false, false)
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].hide())
  await expect.poll(() => calls.filter(c => c.method === 'DELETE').length).toBeGreaterThan(0)
  const hidden = calls.length
  await page.evaluate(() => window.hq.call('gatewayViewing', [{ profile: 'jasper', session: 'jasper-main' }]))
  expect(calls.slice(hidden).some(c => c.method === 'PUT')).toBe(false)
  const puts = calls.filter(c => c.method === 'PUT').length
  await app.evaluate(({ BrowserWindow }) => { BrowserWindow.getAllWindows()[0].show() })
  await page.waitForFunction(() => !document.documentElement.hasAttribute('data-window-hidden'))
  // Retained Chromium focus need not generate a DOM focus event on restore.
  // Drain a rejected admission before delivering only the native focus event.
  await page.evaluate(() => window.hq.call('gatewayViewing', [{ profile: 'jasper', session: 'jasper-main' }]))
  await front(app, page, true)
  await expect.poll(() => calls.filter(c => c.method === 'PUT').length).toBeGreaterThan(puts)
  const deletes = calls.filter(c => c.method === 'DELETE').length
  await app.evaluate(({ powerMonitor }) => { powerMonitor.emit('lock-screen') })
  await expect.poll(() => calls.filter(c => c.method === 'DELETE').length).toBeGreaterThan(deletes)
  const locked = calls.length
  await page.evaluate(() => window.hq.call('gatewayViewing', [{ profile: 'jasper', session: 'jasper-main' }]))
  expect(calls.slice(locked).some(c => c.method === 'PUT')).toBe(false)
  const beforeUnlock = calls.filter(c => c.method === 'PUT').length
  await app.evaluate(({ powerMonitor }) => { powerMonitor.emit('unlock-screen') })
  await expect.poll(() => calls.filter(c => c.method === 'PUT').length).toBeGreaterThan(beforeUnlock)
})

test('desktop reads reach the real push add-on and send only a silent chat-specific read to the phone', async ({ hq: { app, page, server, resize } }) => {
  test.skip(!process.env.HQ_PUSH_FIXTURE_SOURCE, 'Optional installed push add-on contract fixture')
  const root = mkdtempSync(join(tmpdir(), 'hq-read-addon-'))
  type Sent = { device: string; payload: { aps: object; dispatch: { kind: string; session: string; profile: string } } }
  const sent: Sent[] = []
  const request = (q: object) => {
    const child = spawnSync(process.env.HQ_PYTHON || 'python3', ['tests/support/push-addon.py', root, JSON.stringify(q)], {
      encoding: 'utf8', env: { ...process.env, HOME: root, HERMES_HOME: root, HERMES_HQ_PUSH_DATA_DIR: root },
    })
    expect(child.status, child.stderr).toBe(0)
    const data = JSON.parse(child.stdout)
    sent.push(...data.sent)
    return data.result
  }
  try {
    request({ method: 'seed' })
    expect(sent.filter(s => s.payload.dispatch.kind === 'turnDone')).toHaveLength(2)
    const calls = services(server, ({ path, method, body }) => path.includes('/viewing/')
      ? request({ method, body, device: path.split('/').at(-1) }) : 404)
    await resize(1300, 840)
    await jasper(page)
    await expect.poll(() => sent.filter(s => s.payload.dispatch.kind === 'read').length).toBe(1)
    const read = sent.find(s => s.payload.dispatch.kind === 'read')!
    expect(read.device).toBe('fixture-phone')
    expect(read.payload.aps).toEqual({ 'content-available': 1 })
    expect(read.payload.dispatch).toMatchObject({ kind: 'read', session: 'jasper-main', profile: 'jasper' })
    expect(calls.some(c => c.path.includes('/devices/'))).toBe(false)
    await page.getByRole('button', { name: 'Settings', exact: true }).click()
    await front(app, page, false)
    await expect.poll(() => calls.some(c => c.method === 'DELETE')).toBe(true)
  } finally { rmSync(root, { recursive: true, force: true }) }
})

test('docking a saved reply reports both panes and an overlay withdraws only the covered chat', async ({ hq: { app, page, server, resize } }) => {
  const leases = new Map<string, string>()
  services(server, ({ path, method, body }) => {
    if (!path.includes('/viewing/')) return 404
    if (method === 'PUT') leases.set(path, String(body.session))
    if (method === 'DELETE') leases.delete(path)
    return { ok: true }
  })
  await resize(1300, 840)
  await jasper(page)
  const sessions = () => [...leases.values()].sort()
  await expect.poll(sessions).toEqual(['jasper-main'])
  await page.locator('.chat .assistant .bubble').last().click({ button: 'right' })
  await page.getByRole('menuitem', { name: 'Reply in a thread' }).click()
  const reply = page.getByRole('textbox', { name: 'Reply in thread' })
  await reply.fill('Which lighting should we use?')
  await reply.press('Enter')
  await expect.poll(sessions).toEqual([expect.stringMatching(/^jasper-fork-/), 'jasper-main'])
  const side = sessions()[0]
  await resize(900, 700)
  await expect.poll(sessions).toEqual([side])
  await resize(1300, 840)
  await expect.poll(sessions).toEqual([side, 'jasper-main'])
  await app.evaluate(({ powerMonitor }) => {
    powerMonitor.emit('lock-screen')
    powerMonitor.emit('suspend')
    powerMonitor.emit('resume')
  })
  await expect.poll(sessions).toEqual([])
  await page.evaluate(() => window.hq.call('gatewayViewing', [{ profile: 'jasper', session: 'jasper-main' }]))
  expect(sessions()).toEqual([])
  await app.evaluate(({ powerMonitor }) => powerMonitor.emit('unlock-screen'))
  await expect.poll(sessions).toEqual([side, 'jasper-main'])
})
