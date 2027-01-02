// Combined Tasks and the face editor's Bot color meet on All Gateways: three
// fictional gateways each own a Bot with the same name.
import { test, expect, Fixture, jasper } from './support/fixture'
import { base, installStudio } from './support/studio'
import type { Locator, Page } from '@playwright/test'
import { mkdir, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { HEAD_KEY, defaultHead, storedHead } from '../src/hq/heads/head'

test.skip(process.platform !== 'darwin', 'All Gateways is a desktop Mac stage.')
test.use({ withTasks: 'sample', visualReferences: true })
const origins = [base, 'https://workshop.example.invalid:10000']
const names = ['Studio', 'Workshop']

const photo = (page: Page, fill: string) => page.evaluate(fill => {
  const c = document.createElement('canvas'); c.width = c.height = 256
  const ctx = c.getContext('2d')!
  ctx.fillStyle = fill; ctx.fillRect(0, 0, 256, 256)
  ctx.fillStyle = '#ffffff'; ctx.beginPath(); ctx.arc(128, 100, 46, 0, 7); ctx.fill()
  ctx.beginPath(); ctx.arc(128, 250, 90, 0, 7); ctx.fill()
  return c.toDataURL()
}, fill)
// The picture's own background, read from the rendered <img>.
const corner = (img: Locator) => img.evaluate((node: HTMLImageElement) => {
  const c = document.createElement('canvas'); c.width = c.height = 16
  const ctx = c.getContext('2d')!; ctx.drawImage(node, 0, 0, 16, 16)
  return Array.from(ctx.getImageData(2, 8, 1, 1).data.slice(0, 3))
})
const near = (hex: string) => async (rgb: number[]) =>
  rgb.every((value, i) => Math.abs(value - parseInt(hex.slice(1 + i * 2, 3 + i * 2), 16)) < 12)
const accent = (target: Locator) => target.evaluate(el => getComputedStyle(el).getPropertyValue('--accent'))

test('Bot color and pictures stay with their owner beside read-only combined Tasks', async ({ hq: { app, page, server, resize } }) => {
  test.setTimeout(150000)
  const fixtures: Fixture[] = [], windows: Page[] = []
  const evidence = process.env.HQ_1223C_EVIDENCE
  const shot = async (target: Page, name: string, scheme: 'light' | 'dark' = 'light') => {
    if (!evidence) return
    await mkdir(resolve(evidence), { recursive: true })
    await target.emulateMedia({ colorScheme: scheme, reducedMotion: 'reduce' })
    const session = await target.context().newCDPSession(target)
    const size = await target.evaluate(() => ({ width: innerWidth, height: innerHeight }))
    await session.send('Emulation.setDeviceMetricsOverride', { ...size, deviceScaleFactor: 2, mobile: false })
    await target.mouse.move(4, 4)
    await target.waitForTimeout(600)
    // Playwright's own capture stays at 1x in Electron; ask Chromium directly.
    const { data } = await session.send('Page.captureScreenshot', { format: 'png' })
    await writeFile(resolve(evidence, name + '.png'), Buffer.from(data, 'base64'))
    await session.send('Emulation.clearDeviceMetricsOverride')
    await session.detach()
  }
  try {
    const colors = ['#2a9d8f', '#e76f51']
    const own = server.profiles.find(b => b.name === 'jasper')!
    own.ui_meta[HEAD_KEY] = storedHead({ ...defaultHead('jasper'), color: 'sky' })
    own.ui_meta_revisions[HEAD_KEY] = 2
    own.ui_meta['hermes-bots'].imageKind = 'photo'
    own.has_avatar = true
    const ownPhoto = await photo(page, colors[0])
    server.avatars.set('jasper', ownPhoto)
    const studioPhoto = await photo(page, colors[1])
    for (let i = 0; i < origins.length; i++) {
      const fixture = new Fixture()
      fixtures.push(fixture)
      const row = fixture.profiles.find(b => b.name === 'jasper')!
      row.ui_meta[HEAD_KEY] = storedHead({ ...defaultHead('jasper'), color: i ? 'rose' : 'lilac' })
      row.ui_meta_revisions[HEAD_KEY] = 2
      // Studio has a photo; Workshop's namesake is a drawn face.
      if (!i) {
        row.ui_meta['hermes-bots'].imageKind = 'photo'
        row.has_avatar = true
        fixture.avatars.set('jasper', studioPhoto)
      }
      await installStudio(app, fixture, false, origins[i])
      await app.evaluate((_, { origin, name }) => {
        const global = globalThis as any
        global.studioAttempts = 1
        global.taskWrites ??= []
        const previous = globalThis.fetch
        globalThis.fetch = async (input, init) => {
          const url = new URL(input instanceof Request ? input.url : input)
          const root = '/api/plugins/hermes-hq-push/tasks'
          if (url.origin !== origin || !url.pathname.startsWith(root)) return previous(input, init)
          if ((init?.method ?? 'GET') !== 'GET') { global.taskWrites.push(name + ' ' + init?.method); throw Error('No writes') }
          if (url.pathname === root + '/settings') return Response.json({ enabled: true })
          return Response.json({ rev: 4, settings: { enabled: true }, sections: [{ id: 'launch', name: 'Launch' }], tasks: [
            { id: '2', rev: 1, title: name + ' sample checklist', status: 'needs_you', who: 'together', bot: 'jasper',
              section: 'launch', status_note: 'Pick the first item', priority: 2 },
          ] })
        }
      }, { origin: origins[i], name: names[i] })
      await page.evaluate(({ address, name }) => window.hq.call('gatewayAdd', { address, name }), { address: origins[i], name: names[i] })
      await expect.poll(() => app.windows().length).toBe(i + 2)
      const remote = app.windows().find(w => w !== page && !windows.includes(w))!
      windows.push(remote)
      await jasper(remote)
      await expect.poll(() => remote.evaluate(() => window.hq.call('host', undefined).then(h => h.remoteTasks))).toBe(true)
    }
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    await page.reload()
    await jasper(page)
    await resize(1280, 800)
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    const group = (name: string) => page.locator('#bot-list').getByRole('region', { name, exact: true })
    const rowFor = (name: string) => group(name).getByRole('button', { name: 'Jasper · ' + name, exact: true })
    const embedded = page.locator('.all-gateway-chat .chat')
    const header = page.locator('.all-gateway-chat .chat-title img.face')

    await rowFor('Studio').click()
    await expect.poll(async () => near(colors[1])(await corner(rowFor('Studio').locator('img.face')))).toBe(true)
    await expect.poll(async () => near(colors[1])(await corner(header))).toBe(true)
    await expect.poll(async () => near(colors[0])(await corner(rowFor('This Mac').locator('img.face')))).toBe(true)
    await expect(rowFor('Workshop').locator('img.face')).toHaveCount(0)
    const hostAccent = await accent(page.locator('html'))
    await expect.poll(() => accent(embedded)).not.toBe(hostAccent)
    const lilac = await accent(embedded)
    const drawnBefore = await rowFor('Workshop').screenshot()
    // Studio's color changes in its own editor; no window restarts or reloads.
    // Studio's editor is opened in Studio's own window: without a saved link the
    // embedded header's Edit Bot is refused (already so on the owner's base).
    await windows[0].getByRole('button', { name: 'Edit Bot', exact: true }).click()
    const editor = windows[0].locator('.bot-editor')
    await expect(editor.locator('.face-preview img')).toBeVisible()
    await editor.getByRole('button', { name: 'Teal', exact: true }).click()
    await expect(editor.locator('.face-preview img')).toBeVisible()
    await shot(windows[0], 'face-editor-photo')
    await editor.getByRole('button', { name: 'Save', exact: true }).click()
    await expect(editor).toHaveCount(0)
    const teal = await accent(windows[0].locator('html'))
    expect(teal).not.toBe(lilac)
    await expect.poll(() => accent(embedded)).toBe(teal)
    expect(await accent(page.locator('html'))).toBe(hostAccent)
    await expect.poll(async () => near(colors[1])(await corner(header))).toBe(true)
    // Portraits load lazily, so bring each row on screen before reading it.
    await rowFor('Studio').scrollIntoViewIfNeeded()
    await expect.poll(async () => near(colors[1])(await corner(rowFor('Studio').locator('img.face')))).toBe(true)
    await rowFor('This Mac').scrollIntoViewIfNeeded()
    await expect.poll(async () => near(colors[0])(await corner(rowFor('This Mac').locator('img.face')))).toBe(true)
    await rowFor('Studio').scrollIntoViewIfNeeded()
    await expect(rowFor('Studio').locator('img.face')).toBeVisible()
    await shot(page, 'chat-after-color-change')

    // A drawn namesake redraws in its new color in the host's list, too.
    await windows[1].getByRole('button', { name: 'Edit Bot', exact: true }).click()
    const drawn = windows[1].locator('.bot-editor')
    await drawn.getByRole('button', { name: 'Teal', exact: true }).click()
    await drawn.getByRole('button', { name: 'Save', exact: true }).click()
    await expect(drawn).toHaveCount(0)
    await expect.poll(async () => (await rowFor('Workshop').screenshot()).equals(drawnBefore)).toBe(false)
    await rowFor('Workshop').click()
    await expect.poll(() => accent(embedded)).toBe(await accent(windows[1].locator('html')))
    expect(await accent(page.locator('html'))).toBe(hostAccent)
    // Color saves went to their owners only and left every picture alone.
    expect(server.calls.filter(c => c.method === 'profiles.configure')).toHaveLength(0)
    for (const fixture of [server, ...fixtures]) expect(fixture.calls.filter(c => c.method === 'profiles.set_asset')).toHaveLength(0)
    expect(server.avatars.get('jasper')).toBe(ownPhoto)
    expect(fixtures[0].avatars.get('jasper')).toBe(studioPhoto)

    const writes = () => [server, ...fixtures].flatMap(f => f.calls.map(c => c.method))
      .filter(method => /^(profiles\.(configure|set_asset)|tasks?\.(create|update|delete|complete|change))/.test(method))
    const saved = writes().length
    const rail = page.getByRole('navigation', { name: 'Workspace' })
    await rail.getByRole('button', { name: 'More', exact: true }).click()
    await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Tasks', exact: true }).click()
    const panel = page.getByRole('main', { name: 'Tasks', exact: true })
    const source = (name: string) => panel.getByRole('region', { name: 'Tasks on ' + name, exact: true })
    for (const name of names) await expect(source(name).getByText(name + ' sample checklist', { exact: true })).toBeVisible()
    await expect(source('This Mac').getByText('Choose the finish for the prototype', { exact: true })).toBeVisible()
    await expect(panel.getByRole('status').first()).toHaveText('3 of 3 gateways · Read only')
    // Combined rows name their gateway and draw no portrait, so none can be a namesake's.
    await expect(panel.locator('.combined-tasks .face')).toHaveCount(0)
    await expect(panel.locator('.combined-tasks').getByRole('button', { name: /^(Complete|New|Add|Delete)\b/ })).toHaveCount(0)
    await shot(page, 'combined-tasks-light')
    await shot(page, 'combined-tasks-dark', 'dark')
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    await windows[1].close()
    await expect(source('Workshop').getByRole('status')).toContainText('Offline', { timeout: 5000 })
    await panel.getByRole('button', { name: 'Refresh combined tasks' }).click()
    await expect(source('Workshop').getByRole('status')).toContainText('Offline')
    await expect(source('Studio').getByText('Studio sample checklist', { exact: true })).toBeVisible()
    await expect(panel.getByRole('status').first()).toHaveText('2 of 3 gateways · Read only')
    expect(writes()).toHaveLength(saved)
    expect(await app.evaluate(() => (globalThis as any).taskWrites)).toEqual([])
  } finally {
    for (const fixture of fixtures) {
      for (const socket of fixture.gateway.clients) socket.terminate()
      fixture.gateway.close()
    }
  }
})
