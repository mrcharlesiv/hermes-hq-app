import type { ElectronApplication, Page } from '@playwright/test'
import { test, expect, Fixture, jasper } from './support/fixture'
import { base, installStudio } from './support/studio'
import { fakeInput } from './support/fake-input'

async function appearance(app: ElectronApplication, page: Page, memo: boolean, dictate: boolean) {
  const changes = await page.evaluate(({ memo, dictate }) => {
    const prefs = JSON.parse(localStorage.getItem('hq.settings') || '{}')
    return { appearance: { ...prefs.appearance, 'hq.voice.micButtonMode': memo ? 'memo' : 'dictation' }, toolbar: { ...prefs.toolbar, dictate } }
  }, { memo, dictate })
  const window = await app.browserWindow(page)
  await window.evaluate((window, changes) => window.webContents.send('hq:event', { kind: 'utilityOwner', intent: { type: 'preferences', changes } }), changes)
  await window.dispose()
}

for (const mode of ['dictation', 'memo', 'hidden', 'unavailable'] as const) test(`peer microphone matches own toolbar and menu: ${mode}`, async ({ hq: { app, page } }, info) => {
  const studio = new Fixture()
  try {
    await jasper(page)
    await installStudio(app, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find(window => window !== page)!
    await jasper(remote)
    for (const window of [page, remote]) {
      await window.evaluate(available => {
        const prefs = JSON.parse(localStorage.getItem('hq.settings') || '{}')
        localStorage.setItem('hq.settings', JSON.stringify({ ...prefs, recognition: 'clip', gatewayTranscription: available, last: 'jasper' }))
      }, mode !== 'unavailable')
      await window.reload()
      await expect(window.locator('#composer')).toBeEnabled()
    }
    await appearance(app, page, mode === 'memo', mode !== 'hidden')
    await appearance(app, remote, mode === 'memo', mode !== 'hidden')
    const mics = (window: Page, field: string) => window.locator(`.composer:has(${field})`).getByRole('button', { name: /^(Start voice input|Record voice memo)$/ })
    const count = mode === 'hidden' || mode === 'unavailable' ? 0 : 1
    // A local owner can still use its batch transcription. The remote owner's
    // absent speech choice is the like-for-like control for an unavailable peer.
    await expect(mics(page, '#composer')).toHaveCount(mode === 'unavailable' ? 1 : count)
    await expect(mics(remote, '#composer')).toHaveCount(count)
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    await page.getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    await expect(page.locator('#linked-composer')).toBeEnabled()
    await expect(mics(page, '#linked-composer')).toHaveCount(count)
    if (count) await expect(mics(page, '#linked-composer')).toHaveAccessibleName(mode === 'memo' ? 'Record voice memo' : 'Start voice input')
    await page.locator('.all-gateway-chat').getByRole('button', { name: 'Composer actions', exact: true }).click()
    await expect(page.getByRole('menuitem', { name: 'Voice memo', exact: true })).toBeEnabled()
    await expect(page.getByRole('menuitem', { name: 'Start voice input', exact: true })).toHaveCount(mode === 'memo' || mode === 'hidden' ? 1 : 0)
    await page.getByRole('menuitem', { name: 'Voice memo', exact: true }).click()
    await expect(page.getByRole('dialog', { name: 'Voice memo', exact: true })).toBeVisible()
    if (mode === 'dictation') {
      await fakeInput(page)
      const sheet = page.getByRole('dialog', { name: 'Voice memo', exact: true })
      await sheet.getByRole('button', { name: 'Record voice memo', exact: true }).click()
      await expect(sheet.getByRole('button', { name: 'Stop recording', exact: true })).toBeVisible()
      await appearance(app, page, true, false)
      await expect(sheet.getByRole('button', { name: 'Stop recording', exact: true })).toBeVisible()
      await expect(page.locator('html')).toHaveAttribute('data-live', '1')
      await sheet.getByRole('button', { name: 'Discard', exact: true }).click()
      await appearance(app, page, false, true)
    }
    await page.getByRole('dialog', { name: 'Voice memo', exact: true }).getByRole('button', { name: 'Cancel', exact: true }).click()
    if (mode === 'dictation') for (const colorScheme of ['light', 'dark'] as const) {
      await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
      await remote.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
      await remote.locator('.composer:has(#composer)').screenshot({ path: info.outputPath(`own-${colorScheme}.png`) })
      await page.locator('.composer:has(#linked-composer)').screenshot({ path: info.outputPath(`peer-${colorScheme}.png`) })
    }
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

export { appearance }
