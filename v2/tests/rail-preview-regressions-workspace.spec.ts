import { test, expect, jasper, Fixture } from './support/fixture'
import { base, installStudio } from './support/studio'
import { mkdir, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import type { Page } from '@playwright/test'

test.skip(process.platform !== 'darwin', 'These regressions exercise the Mac All Gateways rail.')

test.beforeEach(async ({ hq: { app, page } }) => {
  const studio = new Fixture()
  await installStudio(app, studio, false)
  await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
  await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
  await expect.poll(() => app.windows().length).toBe(2)
  await jasper(app.windows().find(w => w !== page)!)
  await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
  ;(page as any).railStudio = studio
})
test.afterEach(async ({ hq: { page } }) => {
  const studio = (page as any).railStudio as Fixture | undefined
  for (const socket of studio?.gateway.clients ?? []) socket.terminate()
  studio?.gateway.close()
})

async function shot(page: Page, name: string) {
  const folder = process.env.HQ_RAIL_EVIDENCE
  if (!folder) return
  await mkdir(resolve(folder), { recursive: true })
  const cdp = await page.context().newCDPSession(page)
  const size = await page.evaluate(() => ({ width: innerWidth, height: innerHeight }))
  await cdp.send('Emulation.setDeviceMetricsOverride', { ...size, deviceScaleFactor: 2, mobile: false })
  const { data } = await cdp.send('Page.captureScreenshot', { format: 'png' })
  await writeFile(resolve(folder, name + '.png'), Buffer.from(data, 'base64'))
  await cdp.send('Emulation.clearDeviceMetricsOverride')
  await cdp.detach()
}

test('rail badges and Command hints have independent, unclipped rectangles', async ({ hq: { page, resize } }) => {
  await jasper(page)
  await page.locator('.side-top .page-heading button').click()
  await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
  const chat = page.locator('.place-bar .icon-button').first()
  for (const height of [860, 500]) {
    await resize(1280, height)
    for (const colorScheme of ['light', 'dark'] as const) {
      await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
      for (const kind of ['count', 'waiting', 'dot', 'hint', 'hint-count', 'hint-waiting', 'hint-dot']) {
        await chat.evaluate((node, kind) => {
          node.removeAttribute('data-updates'); node.removeAttribute('data-waiting'); node.removeAttribute('data-place-key')
          node.classList.remove('unread-chats')
          if (kind.includes('count') || kind.includes('waiting')) node.setAttribute('data-updates', '2')
          if (kind.includes('waiting')) node.setAttribute('data-waiting', '')
          if (kind.includes('dot')) node.classList.add('unread-chats')
          if (kind.includes('hint')) node.setAttribute('data-place-key', '1')
        }, kind)
        const box = await chat.evaluate(node => {
          const s = getComputedStyle(node, '::after'), r = node.getBoundingClientRect()
          const width = parseFloat(s.width) + parseFloat(s.paddingLeft) + parseFloat(s.paddingRight) + parseFloat(s.borderLeftWidth) + parseFloat(s.borderRightWidth)
          const height = parseFloat(s.height) + parseFloat(s.paddingTop) + parseFloat(s.paddingBottom) + parseFloat(s.borderTopWidth) + parseFloat(s.borderBottomWidth)
          const top = s.top === 'auto' ? r.bottom - parseFloat(s.bottom) - height : r.top + parseFloat(s.top)
          const left = s.left === 'auto' ? r.right - parseFloat(s.right) - width : r.left + parseFloat(s.left)
          const ring = s.boxShadow === 'none' ? 0 : 2
          const clips: { top: number; left: number; right: number; bottom: number }[] = []
          for (let p = node.parentElement; p; p = p.parentElement) {
            if (/(auto|hidden|scroll)/.test(getComputedStyle(p).overflowY)) clips.push(p.getBoundingClientRect().toJSON())
          }
          return { width, height, top, left, ring, content: s.content, clips }
        })
        console.log('RAIL_RECT', JSON.stringify({ height, colorScheme, kind, box }))
        if (kind === 'count' || kind === 'waiting' || kind === 'hint-waiting') await shot(page, `rail-${height}-${colorScheme}-${kind}`)
        expect.soft(box.height, kind).toBeLessThanOrEqual(18)
        expect.soft(box.width, kind).toBeLessThanOrEqual(26)
        if (kind.startsWith('hint')) {
          expect.soft(box.height, kind + ' hint height').toBe(15)
          expect.soft(box.width, kind + ' hint width').toBe(15)
          expect.soft(box.content, kind).toBe('"1"')
        }
        for (const clip of box.clips) {
          expect.soft(box.top - box.ring, kind + ' top').toBeGreaterThanOrEqual(clip.top)
          expect.soft(box.left - box.ring, kind + ' left').toBeGreaterThanOrEqual(clip.left)
          expect.soft(box.left + box.width + box.ring, kind + ' right').toBeLessThanOrEqual(clip.right)
        }
      }
    }
  }
})

test('a count without Command stays inside the first scrolling pin', async ({ hq: { page, resize } }) => {
  await jasper(page)
  await resize(1280, 500)
  // Select the existing scroll-pins variant explicitly; the empty-usage fixture
  // otherwise uses display:contents here. No production layout is overridden.
  const pin = page.locator('.rail-pins .icon-button').first()
  await pin.evaluate(node => {
    node.parentElement!.classList.add('scroll-pins')
    node.removeAttribute('data-place-key')
    node.classList.remove('unread-chats')
    node.setAttribute('data-updates', '2')
  })
  const measured = await pin.evaluate(node => {
    const r = node.getBoundingClientRect(), s = getComputedStyle(node, '::after')
    const parent = node.parentElement!, p = parent.getBoundingClientRect()
    return { top: r.top + parseFloat(s.top) - 2, clip: p.top, overflow: getComputedStyle(parent).overflowY }
  })
  console.log('SCROLL_PIN_RECT', JSON.stringify(measured))
  await shot(page, 'rail-scroll-count')
  expect(measured.overflow).toBe('auto')
  expect(measured.top).toBeGreaterThanOrEqual(measured.clip)
})

test('own All Gateways rows use roster text only until a verified preview, including empty', async ({ hq: { page, app, server, resize } }) => {
  await jasper(page)
  for (const [profile, title, preview] of [['proof', 'Proof', 'The proofs are **ready**.'], ['quiet', 'Quiet', "Message from agent 'orbit': quiet exchange"], ['silent', 'Silent', '[SILENT]'], ['scheduled', 'Scheduled', '[Scheduled wake: daily-check]\nCheck lights.']]) {
    const bot = structuredClone(server.profiles.find(b => b.name === 'tulip')!)
    bot.name = profile
    bot.ui_meta['hermes-bots'].title = title
    bot.canonical_session = { id: profile + '-main', preview, last_active: Date.now() / 1000 }
    server.profiles.push(bot)
    server.threads.set(profile + '-main', [])
  }
  await app.evaluate(({ ipcMain }) => {
    const handlers = (ipcMain as any)._invokeHandlers
    const original = handlers.get('hq:call')
    const gate: { release?: () => void; reads: string[] } = { reads: [] }
    ;(globalThis as any).railPreviewGate = gate
    const held = new Promise<void>(resolve => { gate.release = resolve })
    handlers.set('hq:call', async (event: unknown, key: string, payload: any) => {
      if (key === 'preview' && ['proof', 'quiet', 'silent', 'scheduled'].includes(payload.profile)) {
        gate.reads.push(payload.profile)
        await held
        return { session: payload.profile + '-main', preview: '', lastActive: Date.now() }
      }
      return original(event, key, payload)
    })
  })
  await page.reload()
  await jasper(page)
  await resize(1280, 860)
  await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
  await page.locator('.side-top .page-heading button').click()
  await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
  const row = (name: string) => page.locator('#bot-list').getByRole('button', { name: name + ' · This Mac', exact: true })
  await expect(row('Proof')).toBeVisible()
  await expect.poll(() => app.evaluate(() => (globalThis as any).railPreviewGate.reads.includes('proof'))).toBe(true)
  for (const colorScheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
    await shot(page, 'list-delayed-' + colorScheme)
  }
  await expect.soft(row('Proof').locator('small')).toHaveText('The proofs are ready.')
  await expect(row('Quiet').locator('small')).toHaveText('@quiet')
  await expect(row('Silent').locator('small')).toHaveText('@silent')
  await expect(row('Scheduled').locator('small')).toHaveText('@scheduled')
  await app.evaluate(() => (globalThis as any).railPreviewGate.release())
  await expect(row('Proof').locator('small')).toHaveText('@proof')
  await row('Proof').click()
  await page.locator('#composer').fill('Review the samples')
  await expect(row('Proof').locator('small')).toHaveText('Draft: Review the samples')
  await shot(page, 'list-draft')
})
