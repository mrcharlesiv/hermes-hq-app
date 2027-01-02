import type { ElectronApplication, Page } from '@playwright/test'
import { join } from 'node:path'
import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test.skip(process.platform !== 'darwin', 'Window tabs belong to the Mac title bar')
test.use({ withWorkspace: true, visualReferences: true, visualScale: 2 })

const bar = (page: Page) => page.getByRole('tablist', { name: 'Open chats' })
const tabs = (page: Page) => bar(page).getByRole('tab')
const tab = (page: Page, name: string | RegExp) =>
  bar(page).getByRole('tab', typeof name === 'string' ? { name, exact: true } : { name })
const snapshot = (page: Page) => page.evaluate(() => window.hq.call('gatewayTabs', {}))
const shot = async (page: Page, name: string) => {
  const folder = process.env.HQ_WINDOW_TABS_EVIDENCE
  if (!folder) return
  await page.mouse.move(8, 400)
  await page.screenshot({ path: join(folder, name + '.png'), scale: 'device', animations: 'disabled' })
}

// Invented chats. Both gateways use the same Bot handles.
function chat(server: Fixture, sid: string, title: string) {
  server.threads.set(sid, [{ role: 'assistant', text: title + ' notes.', content: title + ' notes.', row_id: 1, timestamp: Date.now() / 1000 }])
  server.titles.set(sid, title)
}

// Every window holds its own socket to the fictional gateway. Deliver one event
// to all of them, with one sequence number.
function emit(server: Fixture, sid: string, type: string, payload: Record<string, unknown>) {
  const seq = server.seq.get(sid) ?? 0
  for (const socket of server.gateway.clients) {
    server.seq.set(sid, seq)
    server.sockets.set('jasper', socket)
    server.send('jasper', sid, type, payload)
  }
}

async function openChat(page: Page, title: string) {
  await page.locator('.chat-tabs-all').click()
  await page.locator('.other-sessions').getByRole('button', { name: new RegExp('^' + title) }).first().click()
  await expect(tab(page, title)).toHaveAttribute('aria-selected', 'true')
}

async function pair(app: ElectronApplication, page: Page, server: Fixture, studio: Fixture) {
  chat(server, 'jasper-side-home', 'Home invoices')
  chat(studio, 'jasper-side-studio', 'Studio proofs')
  await page.reload()
  await installStudio(app, studio)
  await app.evaluate(() => {
    ;(globalThis as typeof globalThis & { studioAttempts: number }).studioAttempts = 1
  })
  await jasper(page)
  await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
  await expect.poll(() => app.windows().length).toBe(2)
  const remote = app.windows().find((w) => w !== page)!
  await jasper(remote)
  await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
  await expect.poll(async () => (await snapshot(remote)).enabled).toBe(true)
  for (const window of [page, remote]) {
    const handle = await app.browserWindow(window)
    await handle.evaluate((w) => w.setSize(1280, 800))
    await handle.dispose()
  }
  return remote
}

test('each gateway window keeps its own tabs, pins and history', async ({ hq: { app, page, server, relaunch } }) => {
  test.setTimeout(150000)
  const studio = new Fixture()
  try {
    const remote = await pair(app, page, server, studio)
    await openChat(page, 'Home invoices')
    await openChat(remote, 'Studio proofs')
    await shot(page, 'two-windows-local')
    await shot(remote, 'two-windows-studio')
    await expect(tabs(page)).toHaveText(['Jasper', 'Home invoices'])
    await expect(tabs(remote)).toHaveText(['Jasper', 'Studio proofs'])
    const { id } = await snapshot(remote)
    const local = await snapshot(page)

    await tab(remote, 'Studio proofs').press('Shift+F10')
    await remote.getByRole('menuitem', { name: 'Pin tab', exact: true }).press('Enter')
    await expect(tab(remote, 'Studio proofs')).toHaveAccessibleDescription(/Pinned/)
    await remote.locator('.place-bar').getByRole('button', { name: 'More' }).click()
    await remote.locator('#workspace-more').getByRole('button', { name: 'Jobs', exact: true }).click()
    await expect(remote.getByRole('main', { name: 'Jobs' })).toBeVisible()
    await remote.getByRole('button', { name: 'Go back', exact: true }).click()
    await expect(tab(remote, 'Studio proofs')).toHaveAttribute('aria-selected', 'true')
    await remote.getByRole('button', { name: 'Go forward', exact: true }).click()
    await expect(remote.getByRole('main', { name: 'Jobs' })).toBeVisible()
    await tab(remote, 'Jasper').press('Delete')
    await expect(tabs(remote)).toHaveText(['Studio proofs'])
    await expect(tabs(page)).toHaveText(['Jasper', 'Home invoices'])
    await expect(tab(page, 'Home invoices')).toHaveAttribute('aria-selected', 'true')
    const after = await snapshot(page)
    expect(after.history).toEqual(local.history)
    expect(after.index).toBe(local.index)
    await page.getByRole('button', { name: 'Go back', exact: true }).click()
    await expect(tab(page, 'Jasper')).toHaveAttribute('aria-selected', 'true')
    await expect(remote.getByRole('main', { name: 'Jobs' })).toBeVisible()

    const restored = await relaunch()
    await restored.page.evaluate(() => window.hq.call('gatewayUse', { id: '' }))
    await restored.page.evaluate((id) => window.hq.call('gatewayUse', { id }), id)
    await expect.poll(() => restored.app.windows().length).toBe(2)
    const found = await Promise.all(restored.app.windows().map(async (p) => ({ p, s: await snapshot(p) })))
    const a = found.find((x) => x.s.id === '')!.p
    const b = found.find((x) => x.s.id === id)!.p
    await expect(tab(a, 'Home invoices')).toBeVisible()
    await expect(tab(a, /Studio proofs/)).toHaveCount(0)
    await expect(tab(b, 'Studio proofs')).toHaveAccessibleDescription(/Pinned/)
    await expect(tab(b, /Home invoices/)).toHaveCount(0)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

test('an All Gateways window holds its own mixed strip with live state', async ({ hq: { app, page, server } }) => {
  test.setTimeout(150000)
  const studio = new Fixture()
  try {
    const remote = await pair(app, page, server, studio)
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: /^All Gateways/ }).click()
    await page.locator('#bot-list').getByRole('region', { name: 'Studio', exact: true })
      .getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    await expect(page.locator('#linked-composer')).toBeEnabled()
    await page.locator('.all-gateway-chat').getByRole('button', { name: 'Chats', exact: true }).click()
    await page.locator('.linked-sessions').getByRole('button', { name: /Studio proofs/ }).click()
    await expect(tab(page, 'Studio proofs')).toBeVisible()
    await expect(tab(page, 'Jasper · Studio')).toBeVisible()
    await expect(tab(remote, /Local Hermes/)).toHaveCount(0)
    await expect(tabs(remote)).toHaveText(['Jasper'])
    await page.locator('#bot-list').getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
    await expect(tab(page, 'Jasper · This Mac')).toHaveAttribute('aria-selected', 'true')

    // Studio's own window learns of work there; only then can another window show it.
    await openChat(remote, 'Studio proofs')
    studio.active.set('jasper-side-studio', 'studio-run')
    emit(studio, 'jasper-side-studio', 'message.start', {})
    await expect(tab(page, 'Studio proofs')).toHaveAccessibleDescription(/Working/)
    emit(studio, 'jasper-side-studio', 'clarify.request', { request_id: 'ask-1', question: 'Which paper?', choices: ['Matte', 'Gloss'] })
    await expect(tab(page, 'Studio proofs')).toHaveAccessibleDescription(/Needs you/)
    await expect(tab(remote, 'Studio proofs')).toHaveAccessibleDescription(/Needs you/)
    studio.titles.set('jasper-side-studio', 'Studio proofs v2')
    emit(studio, 'jasper-side-studio', 'session.title', { title: 'Studio proofs v2' })
    await expect(tab(remote, 'Studio proofs v2')).toBeVisible()
    await expect(tab(page, 'Studio proofs v2')).toBeVisible()
    await shot(page, 'all-gateways-window')
    await shot(remote, 'all-gateways-studio-window')

    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'This Mac', exact: true }).or(page.getByRole('menuitemradio', { name: 'Local Hermes' })).first().click()
    await expect(tabs(page)).toHaveText(['Jasper'])
    await expect(tabs(remote)).toHaveText(['Jasper', 'Studio proofs v2'])
    await shot(page, 'view-off-local')
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: /^All Gateways/ }).click()
    await expect(tab(page, 'Studio proofs v2')).toBeVisible()
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
