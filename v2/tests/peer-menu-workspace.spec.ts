import { mkdir } from 'node:fs/promises'
import { resolve } from 'node:path'
import { test, expect, Fixture, jasper } from './support/fixture'
import type { ElectronApplication } from '@playwright/test'
import { base, installStudio } from './support/studio'

async function native(app: ElectronApplication, label: string) {
  return app.evaluate(({ Menu }, label) => {
    const item = Menu.getApplicationMenu()!.items.flatMap(item => item.submenu?.items ?? []).find(item => item.label === label)
    if (!item?.enabled) throw Error('Expected enabled native command: ' + label)
    item.click()
    return item.accelerator
  }, label)
}

test.skip(process.platform !== 'darwin', 'Mac All Gateways menu parity')
test.use({ visualReferences: true, visualScale: 2 })

test('own and peer Chat menus share supported quick actions, labels and hints in both appearances', async ({ hq: { app, page } }) => {
  const studio = new Fixture()
  await installStudio(app, studio, false)
  await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
  await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
  await expect.poll(() => app.windows().length).toBe(2)
  try {
    await jasper(page)
    await jasper(app.windows().find(window => window !== page)!)
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    const folder = process.env.HQ_PEER_MENU_EVIDENCE
    if (folder) await mkdir(resolve(folder), { recursive: true })
    for (const colorScheme of ['light', 'dark'] as const) {
      await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
      await expect(page.locator('html')).toHaveAttribute('data-theme', colorScheme)
      for (const [gateway, selector, name] of [['This Mac', 'main.chat', 'own'], ['Studio', '.all-gateway-chat .chat', 'peer']]) {
        await page.locator('#bot-list').getByRole('button', { name: 'Jasper · ' + gateway, exact: true }).click()
        const pane = page.locator(selector).filter({ visible: true })
        await expect(pane.locator('.chat-header')).toBeVisible()
        await pane.getByRole('button', { name: 'Chat actions', exact: true }).click()
        const menu = page.getByRole('menu').last()
        await expect(menu).toBeVisible()
        await page.mouse.move(1100, 800)
        if (folder) await page.screenshot({ path: resolve(folder, name + '-' + colorScheme + '.png') })
        const labels = await menu.locator('[role^="menuitem"]').evaluateAll(nodes => nodes.map(node => node.getAttribute('aria-label') || node.textContent?.trim()))
        console.log('CHAT_MENU', name, colorScheme, JSON.stringify(labels))
        expect.soft(labels.slice(0, 3)).toEqual(['Share', 'Find in chat⌘ F', 'Bot Info'])
        if (name === 'peer') {
          await expect.soft(menu.getByRole('menuitem', { name: 'New chat', exact: false })).toBeVisible()
          await expect.soft(menu.getByRole('menuitem', { name: 'Bot actions', exact: true })).toBeVisible()
        }
        await page.keyboard.press('Escape')
      }
    }
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

test('peer Chat Bot actions pin only the owning duplicate profile and New chat keeps the peer route', async ({ hq: { app, page, server } }) => {
  const studio = new Fixture()
  await installStudio(app, studio, false)
  await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
  await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
  await expect.poll(() => app.windows().length).toBe(2)
  try {
    await jasper(page)
    await jasper(app.windows().find(window => window !== page)!)
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    await page.locator('#bot-list').getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    const pane = page.locator('.all-gateway-chat .chat')
    await expect(pane.locator('#linked-composer')).toBeEnabled()
    const hostAt = server.calls.length, peerAt = studio.calls.length
    await pane.getByRole('button', { name: 'Chat actions', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Bot actions', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Pin Bot', exact: true }).click()
    await expect.poll(() => studio.calls.slice(peerAt).some(call => call.method === 'profiles.configure' && call.params.name === 'jasper')).toBe(true)
    expect(server.calls.slice(hostAt).filter(call => call.method === 'profiles.configure')).toEqual([])
    await pane.getByRole('button', { name: 'Chat actions', exact: true }).click()
    await page.getByRole('menuitem', { name: 'New chat', exact: false }).first().click()
    await expect(pane.locator('.chat-name')).toHaveText('New chat · Studio')
    await expect(pane.locator('#linked-composer')).toBeEnabled()
    await expect(page.locator('main.chat:visible')).toHaveCount(0)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

test('peer Chat native shortcuts and first-message paging stay on the selected owner', async ({ hq: { app, page, server } }) => {
  const studio = new Fixture()
  const stamp = Date.now() / 1000 - 1000
  studio.threads.set('jasper-main', Array.from({ length: 90 }, (_, i) => ({
    row_id: i + 1, role: i % 2 ? 'assistant' : 'user', timestamp: stamp + i,
    text: i === 0 ? 'Peer first sample' : 'Peer sample ' + i,
    content: i === 0 ? 'Peer first sample' : 'Peer sample ' + i,
  })))
  await installStudio(app, studio, false)
  await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
  await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
  await expect.poll(() => app.windows().length).toBe(2)
  try {
    await jasper(page)
    const remote = app.windows().find(window => window !== page)!
    await remote.locator('.sidebar').getByTitle('Jasper', { exact: true }).click()
    await expect(remote.locator('#composer')).toBeEnabled()
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    await page.locator('#bot-list').getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    const pane = page.locator('.all-gateway-chat .chat')
    await expect(pane.locator('#linked-composer')).toBeEnabled()
    const hostAt = server.calls.length
    await pane.getByRole('button', { name: 'Chat actions', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Go to first message', exact: false }).click()
    await expect(pane.getByText('Peer first sample', { exact: true })).toBeInViewport()
    await pane.locator('.transcript').evaluate(node => { node.scrollTop = node.scrollHeight })
    await pane.locator('#linked-composer').press('Meta+Home')
    await expect(pane.getByText('Peer first sample', { exact: true })).toBeInViewport()
    expect(server.calls.slice(hostAt).filter(call => call.profile === 'jasper' && call.method === 'session.transcript')).toEqual([])
    const owner = await app.browserWindow(page)
    // Quiet fixtures do not gain native focus when clicked. Select only this
    // fictional window as the native menu owner, without activating the Mac.
    await owner.evaluate(window => window.emit('focus'))
    expect(await native(app, 'Find in chat…')).toBe('CmdOrCtrl+F')
    await expect(pane.locator('.find-bar input').first()).toBeVisible()
    await expect(page.locator('main.chat .find-bar')).toHaveCount(0)
    await pane.locator('.find-bar input').first().press('Escape')
    expect(await native(app, 'New Chat Here')).toBe('CmdOrCtrl+Alt+N')
    await expect(pane.locator('.chat-name')).toHaveText('New chat · Studio')
    await expect(pane.locator('#linked-composer')).toBeEnabled()
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
