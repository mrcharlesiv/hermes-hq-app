import type { ElectronApplication, Page } from '@playwright/test'

/** Deliver the same visual preferences update as the owning Settings window. */
export async function microphoneAppearance(app: ElectronApplication, page: Page, memo: boolean, dictate: boolean) {
  const changes = await page.evaluate(({ memo, dictate }) => {
    const prefs = JSON.parse(localStorage.getItem('hq.settings') || '{}')
    return { appearance: { ...prefs.appearance, 'hq.voice.micButtonMode': memo ? 'memo' : 'dictation' }, toolbar: { ...prefs.toolbar, dictate } }
  }, { memo, dictate })
  const window = await app.browserWindow(page)
  await window.evaluate((window, changes) => window.webContents.send('hq:event', { kind: 'utilityOwner', intent: { type: 'preferences', changes } }), changes)
  await window.dispose()
}
