import { expect, Fixture, jasper } from './fixture'
import { base, installStudio } from './studio'
import type { ElectronApplication, Page } from '@playwright/test'
import { mkdir, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'

// Fictional evidence at scale 2, light and dark: HQ_ALLGW_PAGES_EVIDENCE=1.
export async function capture(page: Page, name: string) {
  if (process.env.HQ_ALLGW_PAGES_EVIDENCE !== '1') return
  const folder = resolve('../../' + (process.env.HQ_ALLGW_PAGES_FOLDER || 'allgw-pages-mac') + '/shots')
  await mkdir(folder, { recursive: true })
  const session = await page.context().newCDPSession(page)
  const size = await page.evaluate(() => ({ width: innerWidth, height: innerHeight }))
  for (const colorScheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
    await expect(page.locator('html')).toHaveAttribute('data-theme', colorScheme)
    await page.mouse.move(4, 4)
    await session.send('Emulation.setDeviceMetricsOverride', { ...size, deviceScaleFactor: 2, mobile: false })
    const { data } = await session.send('Page.captureScreenshot', { format: 'png' })
    await writeFile(resolve(folder, name + '-' + colorScheme + '.png'), Buffer.from(data, 'base64'))
    await session.send('Emulation.clearDeviceMetricsOverride')
  }
  await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
  await session.detach()
}

// One more signed-in fictional gateway, "Archive", with its own window and Bots.
// `prepare` fills its fixture before the window connects; its Bot handles equal This Mac's.
export async function archive(app: ElectronApplication, page: Page, prepare: (fixture: Fixture) => void = () => {}) {
  const fixture = new Fixture()
  prepare(fixture)
  const close = () => {
    for (const socket of fixture.gateway.clients) socket.terminate()
    fixture.gateway.close()
  }
  try {
    await installStudio(app, fixture, false, base)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Archive' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find(window => window !== page)!
    await jasper(remote)
    return { fixture, remote, close, base }
  } catch (error) { close(); throw error }
}
export async function allGateways(page: Page, presentation: boolean) {
  await page.evaluate(async presentation => {
    await window.hq.call('gatewayTabs', { enabled: true })
    await window.hq.call('gatewayTabs', { presentation })
  }, presentation)
}
