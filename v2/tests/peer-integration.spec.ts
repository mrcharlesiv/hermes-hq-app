import { setTimeout as delay } from 'node:timers/promises'
import { test, expect, Fixture, jasper } from './support/fixture'
import { base, installStudio } from './support/studio'

test('integration: retained peer opening is inert until attach and resumes its sole managed send without losing later words', async ({ hq: { app, page, server } }) => {
  test.setTimeout(65000)
  const studio = new Fixture()
  let held = false, release!: () => void, uploads = 0
  const gate = new Promise<void>(resolve => { release = resolve })
  try {
    Object.assign(studio.profiles.find(bot => bot.name === 'atlas')!, { canonical_session: { id: 'atlas-main', preview: '' } })
    const rows = studio.threads.get('atlas-main')!
    rows.push({ role: 'assistant', text: 'The paper notebook is ready.', row_id: 91, timestamp: Date.now() / 1000 })
    await jasper(page)
    await installStudio(app, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio', stayInPicker: true }), base)
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    const row = page.locator('#bot-list').getByRole('button', { name: 'Atlas · Studio', exact: true })
    await row.click()
    await expect(page.locator('.message:visible').filter({ hasText: 'The paper notebook is ready.' })).toBeVisible()
    const answer = studio.answer.bind(studio)
    studio.answer = (profile, method, params) => {
      if (profile === 'atlas' && method === 'image.attach_bytes' && ++uploads === 1) {
        // Leave the transport usable so later draft words can be edited while
        // the attachment's real deadline moves this send into waiting.
        return new Promise(() => {})
      }
      if (held && profile === 'atlas' && method === 'session.resume') return gate.then(() => answer(profile, method, params))
      return answer(profile, method, params)
    }
    const draft = page.locator('#linked-composer')
    const words = 'Inspect the unconfirmed paper sample.'
    await draft.fill(words)
    await draft.evaluate(el => {
      const canvas = document.createElement('canvas'); canvas.width = canvas.height = 2
      const bytes = Uint8Array.from(atob(canvas.toDataURL().split(',')[1]), c => c.charCodeAt(0))
      const data = new DataTransfer(); data.items.add(new File([bytes], 'sample.png', { type: 'image/png' }))
      el.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
    })
    await expect(page.locator('.all-gateway-chat .attachment-tray')).toContainText('sample.png')
    await page.getByRole('button', { name: 'Send message', exact: true }).click()
    await expect(page.locator('[data-peer-delivery]')).toContainText('Waiting for connection', { timeout: 35000 })
    await expect(draft).toHaveValue('')
    await draft.fill('Later words stay here.')
    await page.getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
    held = true
    await row.click()
    await expect(page.locator('.message:visible').filter({ hasText: 'The paper notebook is ready.' })).toBeVisible()
    await expect(draft).toBeEditable()
    await expect(draft).toHaveValue('Later words stay here.')
    await expect(page.getByRole('button', { name: 'Send message', exact: true })).toBeDisabled()
    await expect(page.locator('[data-peer-delivery]')).toHaveCount(0)
    await delay(3500)
    expect(uploads).toBe(1)
    expect(studio.calls.filter(call => call.method === 'prompt.submit')).toHaveLength(0)
    await expect(row.locator('..')).not.toContainText(words)
    held = false; release()
    await expect.poll(() => studio.calls.filter(call => call.method === 'prompt.submit').length, { timeout: 20000 }).toBe(1)
    await expect(page.locator('[data-peer-delivery]')).toHaveCount(0)
    await expect(draft).toHaveValue('Later words stay here.')
    expect(rows.filter(row => row.role === 'user' && row.text === words)).toHaveLength(1)
    expect(server.calls.filter(call => call.method === 'prompt.submit')).toHaveLength(0)
  } finally {
    held = false; release()
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
