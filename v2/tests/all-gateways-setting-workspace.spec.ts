import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test('shared participation offers the view without adding remote Bots to a single gateway', async ({ hq }, info) => {
  const { app, page, resize } = hq
  const studio = new Fixture()
  test.setTimeout(120000)
  const all = page.getByRole('menuitemradio', { name: /^All Gateways/ })
  const state = () => page.evaluate(() => window.hq.call('gatewayTabs', {}))
  try {
    await jasper(page)
    await installStudio(app, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find(p => p !== page)!
    await jasper(remote)
    for (const enabled of [false, true]) {
      await page.evaluate(enabled => window.hq.call('gatewayTabs', { enabled }), enabled)
      await expect.poll(async () => (await state()).enabled).toBe(enabled)
      await expect(page.getByRole('region', { name: 'Studio Bots', exact: true })).toHaveCount(0)
      for (const selector of ['.side-top .page-heading button', '.side-footer .gateway-menu']) {
        await page.locator(selector).click()
        await expect(all).toHaveCount(enabled ? 1 : 0)
        await page.keyboard.press('Escape')
      }
      await page.locator('.compact-toggle').click()
      await page.locator('.rail-gateway').click()
      await expect(all).toHaveCount(enabled ? 1 : 0)
      await page.keyboard.press('Escape')
      await page.locator('.compact-toggle').click()
    }
    await page.locator('.side-footer .gateway-menu').click()
    await all.click()
    await expect.poll(async () => (await state()).presentation).toBe(true)
    expect((await state()).enabled).toBe(true)
    await page.locator('#bot-list').getByRole('region', { name: 'Studio', exact: true }).getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    await expect(page.locator('#linked-composer')).toBeEnabled()
    await page.locator('.side-footer .gateway-menu').click()
    await page.getByRole('menuitemradio', { name: 'This Mac', exact: true }).click()
    await expect.poll(async () => (await state()).presentation).toBe(false)
    expect((await state()).enabled).toBe(true)
    await expect(page.getByRole('region', { name: 'Studio Bots', exact: true })).toHaveCount(0)
    await expect(page.locator('#linked-composer')).toHaveCount(0)
    for (const colorScheme of ['light', 'dark'] as const) {
      await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
      await resize(1440, 900)
      await page.screenshot({ path: info.outputPath('single-gateway-' + colorScheme + '.png') })
    }
    await page.locator('.side-footer .gateway-menu').click()
    await all.click()
    await remote.evaluate(() => window.hq.call('gatewayTabs', { enabled: false }))
    await expect.poll(async () => (await state()).presentation).toBe(false)
    await expect(page.locator('#composer')).toBeVisible()
    await expect(page.getByRole('region', { name: 'Studio Bots', exact: true })).toHaveCount(0)
    const restored = await hq.relaunch()
    await jasper(restored.page)
    expect((await restored.page.evaluate(() => window.hq.call('gatewayTabs', {}))).presentation).toBe(false)
    expect((await restored.page.evaluate(() => window.hq.call('gatewayTabs', {}))).enabled).toBe(false)
    await expect(restored.page.getByRole('region', { name: 'Studio Bots', exact: true })).toHaveCount(0)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
