import { test, expect, Fixture } from './support/fixture'
import { base, installStudio } from './support/studio'

test.use({ withAgent: true, visualReferences: true })

test('an older linked draft has a neutral dismissible note, preserves newer words and never submits', async ({ hq: { app, page } }, info) => {
  const studio = new Fixture()
  try {
    await installStudio(app, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    await page.getByRole('button', { name: 'Create chat or group', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Add Bots from gateways', exact: true }).click()
    const picker = page.getByRole('dialog', { name: 'Add Bots from gateways' })
    await picker.getByRole('switch', { name: 'Jasper · @jasper · Studio', exact: true }).click()
    await picker.getByRole('button', { name: 'Done', exact: true }).click()
    const link = page.getByTitle('Jasper · @jasper · Studio', { exact: true })
    await link.click()
    const chat = page.getByRole('dialog', { name: 'Jasper · Main chat' })
    const box = chat.getByRole('textbox')
    await box.fill('Keep the newer studio draft')
    await page.keyboard.press('Escape')
    await expect(chat).toHaveCount(0)
    await page.evaluate(() => {
      const rows = JSON.parse(localStorage.getItem('hq.linkedDrafts.v1') || '[]')
      if (rows.length !== 1) throw Error('Expected exactly one fictional linked draft')
      rows[0][1].unconfirmed = true
      localStorage.setItem('hq.linkedDrafts.v1', JSON.stringify(rows))
    })
    await link.click()
    const note = chat.getByRole('status').filter({ hasText: 'We couldn’t tell whether your message arrived.' })
    await expect(note).toBeVisible()
    await expect(note.getByRole('button')).toHaveCount(1)
    for (const theme of ['light', 'dark']) {
      await page.evaluate(t => { document.documentElement.dataset.theme = t }, theme)
      await note.screenshot({ path: info.outputPath(`older-linked-${theme}.png`), scale: 'css' })
    }
    await note.getByRole('button', { name: 'Dismiss' }).click()
    await expect(note).toHaveCount(0)
    await expect(box).toHaveValue('Keep the newer studio draft')
    expect(studio.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(0)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
