// The line under each All Gateways Bot. Three fictional gateways own Bots with
// the same handles; one of the other two is closed.
import { test, expect, Fixture, jasper } from './support/fixture'
import { base, installStudio } from './support/studio'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import type { ElectronApplication, Page } from '@playwright/test'

test.skip(process.platform !== 'darwin', 'All Gateways is a desktop Mac stage.')

const origins = [base, 'https://workshop.example.invalid:10000']
const names = ['Studio', 'Workshop']
// Rewrite the latest row, so the usual chat fixtures keep their length.
const say = (fixture: Fixture, profile: string, text: string) => {
  const rows = fixture.threads.get(profile + '-main')!
  rows.splice(-1, 1, { ...rows.at(-1)!, role: 'assistant', text, content: text })
}
const shot = async (target: Page, name: string) => {
  const folder = process.env.HQ_PREVIEWS_EVIDENCE
  if (!folder) return
  await mkdir(resolve(folder), { recursive: true })
  await target.waitForTimeout(700)
  const cdp = await target.context().newCDPSession(target)
  const size = await target.evaluate(() => ({ width: innerWidth, height: innerHeight }))
  await cdp.send('Emulation.setDeviceMetricsOverride', { ...size, deviceScaleFactor: 2, mobile: false })
  const { data } = await cdp.send('Page.captureScreenshot', { format: 'png' })
  await writeFile(resolve(folder, name + '.png'), Buffer.from(data, 'base64'))
  await cdp.send('Emulation.clearDeviceMetricsOverride')
  await cdp.detach()
}
// Every event main sends to a window, to see where message text goes.
const listen = (app: ElectronApplication) => app.evaluate(({ BrowserWindow }) => {
  const g = globalThis as any
  g.sent = []
  for (const win of BrowserWindow.getAllWindows()) {
    const target = win.webContents as any
    const send = target.hqSend ??= win.webContents.send.bind(win.webContents), id = win.webContents.id
    target.send = (channel: string, ...args: any[]) => {
      g.sent.push({ id, text: JSON.stringify(args) })
      return send(channel, ...args)
    }
  }
})
const sent = (app: ElectronApplication) => app.evaluate(() => (globalThis as any).sent as { id: number; text: string }[])
async function onDisk(folder: string, needle: string): Promise<string[]> {
  const found: string[] = []
  for (const entry of await readdir(folder, { withFileTypes: true, recursive: true })) {
    if (!entry.isFile()) continue
    const path = join(entry.parentPath, entry.name)
    const data = await readFile(path).catch(() => Buffer.alloc(0))
    if (data.includes(needle) || data.includes(Buffer.from(needle, 'utf16le'))) found.push(path)
  }
  return found
}

test('every All Gateways row shows its own Bot’s last message and nothing else', async ({ hq }) => {
  test.setTimeout(240000)
  const { app, page, server, resize } = hq
  const studio = new Fixture(), workshop = new Fixture(), fixtures = [studio, workshop], windows: Page[] = [], ids: string[] = []
  say(server, 'jasper', 'The samples arrive on **Friday**.')
  say(studio, 'jasper', 'The proofs are ready to review.')
  say(studio, 'tulip', 'Seedlings are moved to the bench.')
  say(workshop, 'jasper', 'Saw blades were ordered.')
  for (const fixture of [server, ...fixtures]) fixture.profiles.find(b => b.name === 'jasper')!.ui_meta['hermes-bots'].pinned = true
  try {
    for (let i = 0; i < origins.length; i++) {
      await installStudio(app, fixtures[i], false, origins[i])
      await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
      await page.evaluate(({ address, name }) => window.hq.call('gatewayAdd', { address, name }), { address: origins[i], name: names[i] })
      await expect.poll(() => app.windows().length).toBe(i + 2)
      const remote = app.windows().find(w => w !== page && !windows.includes(w))!
      windows.push(remote)
      await jasper(remote)
      ids.push(await remote.evaluate(() => window.hq.call('host', undefined).then(h => (h as any).gatewayId as string)))
    }
    await page.reload()
    await jasper(page)
    await resize(1280, 860)
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    // Workshop has no window: only the Bot list it already reads remains.
    await windows[1].close()
    const listed = (profile: string, preview: string) => {
      const bot = workshop.profiles.find(b => b.name === profile)!
      bot.canonical_session = { id: profile + '-main', last_active: Date.now() - 60000, preview }
    }
    listed('jasper', 'The saw is **sharpened** and ready.')
    listed('tulip', "Message from agent 'atlas': between the Bots only")
    listed('atlas', 'Nothing to report — this run was silent')
    for (const [profile, text] of [['orbit', 'The hinge sketch is attached.'], ['cove', 'Delivery is booked for Tuesday.'],
      ['sage', 'The varnish has dried.'], ['toast', 'I counted the clamps: twelve.'], ['frank', 'Shall I order more sandpaper?']])
      listed(profile, text)
    await page.waitForTimeout(1500)
    await listen(app)
    const before = fixtures.map(f => f.calls.length)

    const all = async () => {
      await page.locator('.side-top .page-heading button').click()
      await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    }
    await all()
    const list = page.locator('#bot-list')
    const pinned = list.getByRole('region', { name: 'Pinned Bots', exact: true })
    const row = (gateway: string, bot: string) => list.getByRole('button', { name: bot + ' · ' + gateway, exact: true })
    const line = (gateway: string, bot: string) => row(gateway, bot).locator('.all-gateway-copy small')
    await expect(line('Studio', 'Tulip')).toHaveText('Seedlings are moved to the bench.')
    await expect(line('Workshop', 'Tulip')).toHaveText('@tulip')
    await expect(line('Workshop', 'Atlas')).toHaveText('@atlas')
    await page.waitForTimeout(3000)
    const requests = fixtures.map((f, i) => f.calls.slice(before[i]).map(c => c.method))
    console.log('PREVIEW_REQUESTS open=' + JSON.stringify(requests[0]) + ' closed=' + JSON.stringify(requests[1]))
    // The connection handshake, then the one Bot list the directory always read.
    expect(requests[1].filter(m => !['client.capabilities', 'runtime.describe'].includes(m))).toEqual(['profiles.list', 'groups.list', 'session.active_list'])

    // Tiles keep the gateway under the name; the message is read out with it.
    await expect(row('Workshop', 'Jasper')).toContainText('The saw is sharpened and ready.')
    // Chosen in the menu: with the setting on, the shared Bots view choices are authoritative.
    await page.getByRole('button', { name: 'Filter and sort Bots', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Pinned Bots', exact: true }).press('ArrowRight')
    await page.getByRole('menuitemradio', { name: 'Rows', exact: true }).click()
    // The window restores its All Gateways view.
    await page.reload()
    await expect(line('This Mac', 'Jasper')).toHaveText('This Mac · The samples arrive on Friday.')
    await expect(line('Studio', 'Jasper')).toHaveText('Studio · The proofs are ready to review.')
    await expect(line('Workshop', 'Jasper')).toHaveText('Workshop · The saw is sharpened and ready.')
    for (const scheme of ['light', 'dark'] as const) {
      await page.emulateMedia({ colorScheme: scheme, reducedMotion: 'reduce' })
      await page.mouse.move(900, 500)
      await shot(page, 'previews-' + scheme)
      for (const gateway of ['Studio', 'Workshop']) {
        await list.getByRole('region', { name: gateway, exact: true }).evaluate(el => el.scrollIntoView())
        await shot(page, 'previews-section-' + gateway.toLowerCase() + '-' + scheme)
      }
      await list.evaluate(el => { for (let node: Element | null = el; node; node = node.parentElement) node.scrollTop = 0 })
    }
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })

    // Live from the owner's window; a quiet reply keeps the earlier message.
    studio.complete('jasper', 'The kiln is booked for Monday.')
    await expect(line('Studio', 'Jasper')).toHaveText('Studio · The kiln is booked for Monday.')
    studio.complete('jasper', '[SILENT]')
    await page.waitForTimeout(1500)
    await expect(line('Studio', 'Jasper')).toHaveText('Studio · The kiln is booked for Monday.')
    studio.send('jasper', 'jasper-main', 'message.start', {})
    await expect(line('Studio', 'Jasper')).toHaveText('Studio · Working…')
    studio.send('jasper', 'jasper-main', 'approval.request', { prompt_id: 'p1', description: 'Read the sample notes?', choices: ['once', 'deny'] })
    await expect(line('Studio', 'Jasper')).toHaveText('Studio · Needs you')

    // A draft typed here wins, then leaves.
    await row('Workshop', 'Jasper').click()
    const composer = page.locator('#linked-composer')
    await composer.fill('Ask about the clamps')
    await expect(line('Workshop', 'Jasper')).toHaveText('Workshop · Draft: Ask about the clamps')
    await composer.fill('')

    // Flat list, and a renamed gateway keeps its own text.
    await list.getByRole('button', { name: 'Filter and sort Bots', exact: true }).click()
    await page.getByRole('menuitem', { name: /Group by/ }).click()
    await page.getByRole('menuitemradio', { name: 'None', exact: true }).click()
    await expect(line('Studio', 'Tulip')).toHaveText('Seedlings are moved to the bench.')
    await page.evaluate(id => window.hq.call('gatewayRename', { id, name: 'Printing' }), ids[0])
    await expect(line('Printing', 'Tulip')).toHaveText('Seedlings are moved to the bench.')

    // Where the text went: this window only, and no file for the closed one.
    const events = await sent(app)
    const got = [...new Set(events.filter(e => e.text.includes('The saw is sharpened')).map(e => e.id))]
    expect(got).toHaveLength(1)
    expect(events.filter(e => e.id !== got[0] && /samples arrive/.test(e.text))).toEqual([])
    expect(await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().length)).toBeGreaterThan(1)
    expect(await onDisk(await app.evaluate(({ app }) => app.getPath('userData')), 'The saw is')).toEqual([])
    expect(await page.evaluate(() => JSON.stringify(localStorage))).not.toMatch(/saw is|kiln|Seedlings/)

    // Disconnect, then sign-out, then All Gateways off.
    workshop.offline = true
    for (const socket of workshop.gateway.clients) socket.terminate()
    await expect(list).not.toContainText('The saw is')
    // Closing the owner drops what its window showed; then sign-out.
    await windows[0].close()
    await expect(list).not.toContainText('kiln')
    await page.evaluate(id => window.hq.call('gatewayRemove', { id }), ids[0])
    await expect(list).not.toContainText('Seedlings')
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: false }))
    await expect(pinned).toHaveCount(0)
    await listen(app)
    server.complete('jasper', 'Only for this Mac.')
    await page.waitForTimeout(1500)
    expect((await sent(app)).filter(e => e.text.includes('gatewayDirectoryChanged'))).toEqual([])
  } finally {
    for (const fixture of fixtures) {
      for (const socket of fixture.gateway.clients) socket.terminate()
      fixture.gateway.close()
    }
  }
})
