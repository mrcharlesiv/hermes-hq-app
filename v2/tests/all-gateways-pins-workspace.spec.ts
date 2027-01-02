// Bot menu, main Bot pin and the shared pinned area in All Gateways. Three
// fictional gateways own Bots with the same handles.
import { test, expect, Fixture, jasper } from './support/fixture'
import { base, installStudio } from './support/studio'
import { mkdir, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import type { ElectronApplication, Locator, Page } from '@playwright/test'

test.skip(process.platform !== 'darwin', 'All Gateways is a desktop Mac stage.')

const origins = [base, 'https://workshop.example.invalid:10000']
const names = ['Studio', 'Workshop']
type HQ = { app: ElectronApplication; page: Page; server: Fixture; resize: (w: number, h: number) => Promise<unknown> }
const meta = (fixture: Fixture, profile: string) => fixture.profiles.find(b => b.name === profile)!.ui_meta['hermes-bots']
const writes = (fixture: Fixture) => fixture.calls.filter(c => c.method === 'profiles.configure')

async function setup(hq: HQ, prepare?: (fixtures: Fixture[]) => void) {
  const { app, page, resize } = hq
  const fixtures = [new Fixture(), new Fixture()], windows: Page[] = [], ids: string[] = []
  prepare?.(fixtures)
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
  const all = async () => {
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
  }
  const list = page.locator('#bot-list')
  const pinned = list.getByRole('region', { name: 'Pinned Bots', exact: true })
  const section = (gateway: string) => list.getByRole('region', { name: gateway, exact: true })
  const row = (gateway: string, bot: string) => list.getByRole('button', { name: bot + ' · ' + gateway, exact: true })
  const close = () => {
    for (const fixture of fixtures) {
      for (const socket of fixture.gateway.clients) socket.terminate()
      fixture.gateway.close()
    }
  }
  return { fixtures, windows, ids, all, list, pinned, section, row, close }
}
const labels = (page: Page) => page.getByRole('menu').first().locator('[role^="menuitem"]')
  .evaluateAll(items => items.map(item => item.querySelector('span:not([aria-hidden])')?.textContent?.trim() || item.textContent!.trim()))
const menuitem = (page: Page, name: string) => page.locator('[role^="menuitem"]').filter({ hasText: name }).first()
const context = async (target: Locator) => { await target.click({ button: 'right' }) }
const shot = async (target: Page, name: string) => {
  const folder = process.env.HQ_PINS_EVIDENCE
  if (!folder) return
  await mkdir(resolve(folder!), { recursive: true })
  await target.waitForTimeout(700)
  const cdp = await target.context().newCDPSession(target)
  const size = await target.evaluate(() => ({ width: innerWidth, height: innerHeight }))
  await cdp.send('Emulation.setDeviceMetricsOverride', { ...size, deviceScaleFactor: 2, mobile: false })
  // Playwright's own capture stays at 1x in Electron; ask Chromium directly.
  const { data } = await cdp.send('Page.captureScreenshot', { format: 'png' })
  await writeFile(resolve(folder!, name + '.png'), Buffer.from(data, 'base64'))
  await cdp.send('Emulation.clearDeviceMetricsOverride')
  await cdp.detach()
}

test('an All Gateways row has the Bot menu, and each action reaches only its owner', async ({ hq }) => {
  test.setTimeout(150000)
  const { page, server, app } = hq
  await jasper(page)
  await context(page.locator('#bot-list .bot-button[data-profile="jasper"]'))
  // These work only on the window's own Bots; another gateway's menu does not offer them.
  const ownOnly = ['Talk', 'Memo', 'Watch browser', 'View screen', 'Move up', 'Move down', 'Add to Group Chat…', 'Add to Favorites', 'Duplicate Bot', 'Delete Bot…']
  const single = (await labels(page)).filter(label => !ownOnly.includes(label))
  await page.keyboard.press('Escape')
  const s = await setup(hq)
  try {
    const [studio, workshop] = s.fixtures
    await s.all()
    const jasperRow = s.row('Studio', 'Jasper')
    await context(jasperRow)
    expect(await labels(page)).toEqual(single)
    await page.keyboard.press('Escape')
    await expect(page.getByRole('menu')).toHaveCount(0)
    await jasperRow.focus()
    await page.keyboard.press('Shift+F10')
    expect(await labels(page)).toEqual(single)
    await page.keyboard.press('Escape')
    await s.section('Studio').getByRole('button', { name: 'Actions for Jasper · Studio', exact: true }).click()
    expect(await labels(page)).toEqual(single)

    // A quiet action runs in the owner's window without opening anything else.
    await menuitem(page, 'Pin Bot').click()
    await expect.poll(() => meta(studio, 'jasper').pinned).toBe(true)
    await expect(s.pinned.getByRole('button', { name: 'Jasper · Studio', exact: true })).toBeVisible()
    await expect(s.section('Studio').getByRole('button', { name: 'Jasper · Studio', exact: true })).toHaveCount(0)
    expect(writes(server)).toHaveLength(0)
    expect(writes(workshop)).toHaveLength(0)

    await context(s.row('Workshop', 'Jasper'))
    await menuitem(page, 'Mark as unread').click()
    await expect(s.list.locator('.bot-entry.unread')).toHaveCount(1)
    await context(s.row('Workshop', 'Jasper'))
    await menuitem(page, 'Mark as read').click()
    await expect(s.list.locator('.bot-entry.unread')).toHaveCount(0)

    // An editor opens in the owner's window only.
    await context(s.row('Workshop', 'Jasper'))
    await menuitem(page, 'Edit Face').click()
    await expect(s.windows[1].getByRole('dialog')).toBeVisible()
    await expect(page.getByRole('dialog')).toHaveCount(0)
    await expect(s.windows[0].getByRole('dialog')).toHaveCount(0)
    await s.windows[1].keyboard.press('Escape')

    // New chat and Chat history stay in this window, on the owner's Bot.
    await context(s.row('Workshop', 'Jasper'))
    await menuitem(page, 'New chat').click()
    await expect(page.locator('.all-gateway-chat .chat-name')).toContainText('Workshop')
    await context(s.row('Studio', 'Jasper'))
    await menuitem(page, 'Chat history').click()
    const history = page.getByRole('region', { name: 'Chats with Jasper', exact: true })
    await expect(history).toContainText('Studio · @jasper')
    await history.getByRole('button', { name: 'Main chat', exact: true }).click()
    await expect(page.locator('.all-gateway-chat .chat-name')).toContainText('Studio')

    // This Mac's own row acts on this Mac.
    await context(s.row('This Mac', 'Jasper'))
    await menuitem(page, 'Pin Bot').click()
    await expect.poll(() => meta(server, 'jasper').pinned).toBe(true)
    expect(writes(workshop)).toHaveLength(0)

    // Forged and stale requests are refused.
    const refused = await page.evaluate(() => window.hq.call('gatewayBrowse', { action: 'command', view: 'forged', row: 'forged', command: { kind: 'pin', pinned: true } } as any).then(() => 'ran', String))
    expect(refused).not.toBe('ran')

    // The menu goes when its Bot or gateway does.
    await context(s.row('Workshop', 'Tulip'))
    await expect(page.getByRole('menu')).toBeVisible()
    await s.windows[1].close()
    workshop.offline = true
    for (const socket of workshop.gateway.clients) socket.terminate()
    await expect(page.getByRole('menu')).toHaveCount(0)
    expect(app.windows().length).toBeGreaterThan(0)
  } finally { s.close() }
})

test('the main Bot can be unpinned and pinned again, and the choice survives a restart', async ({ hq }) => {
  test.setTimeout(120000)
  const { page, server } = hq
  await jasper(page)
  const list = page.locator('#bot-list')
  const main = list.locator('.bot-button[data-profile="default"]')
  const pins = list.locator('.pin-grid .bot-button, .pin-rows .bot-button')
  // An ordinary pinned Bot already offers Unpin.
  await context(list.locator('.bot-button[data-profile="scout"]'))
  await expect(menuitem(page, 'Unpin Bot')).toBeVisible()
  await page.keyboard.press('Escape')
  await context(main)
  await menuitem(page, 'Unpin Bot').click()
  await expect(pins).toHaveCount(1)
  await expect(list.locator('.bot-group .bot-button[data-profile="default"]')).toBeVisible()
  await expect(list.locator('.bot-group .bot-entry:has([data-profile="default"]) .main-star, .bot-group .bot-entry:has([data-profile="default"]) .badge')).toHaveCount(1)
  expect(meta(server, 'default').pinned).toBe(false)
  await page.reload()
  await jasper(page)
  await expect(list.locator('.bot-group .bot-button[data-profile="default"]')).toBeVisible()
  await context(main)
  await expect(menuitem(page, 'Main Bot')).toBeVisible()
  await menuitem(page, 'Pin Bot').click()
  await expect(pins).toHaveCount(2)
  await expect(pins.first()).toHaveAttribute('data-profile', 'default')
  expect(meta(server, 'default').pinned).toBe(true)
})

test('All Gateways shows every pinned Bot together at the top', async ({ hq }) => {
  test.setTimeout(180000)
  const { page, server } = hq
  const s = await setup(hq, fixtures => {
    for (const profile of ['jasper', 'atlas']) meta(fixtures[0], profile).pinned = true
    meta(fixtures[1], 'tulip').pinned = true
  })
  try {
    const [studio, workshop] = s.fixtures
    await s.all()
    const pinsOf: Record<string, string[]> = { 'This Mac': ['Hermes', 'Scout'], Studio: ['Hermes', 'Scout', 'Jasper', 'Atlas'],
      Workshop: ['Hermes', 'Scout', 'Tulip'] }
    // Gateway order is the order of the sections below.
    await expect(s.list.locator('section.bot-group')).toHaveCount(3)
    const order = await s.list.locator('section.bot-group').evaluateAll(all => all.map(s => s.getAttribute('aria-label')!))
    const expected = order.flatMap(gateway => pinsOf[gateway].map(bot => bot + ' · ' + gateway))
    const shown = () => s.pinned.locator('.bot-button').evaluateAll(all => all.map(b => b.getAttribute('aria-label')))
    await expect.poll(shown).toEqual(expected)
    await expect(s.list.locator('section').first()).toHaveAttribute('aria-label', 'Pinned Bots')
    for (const name of expected) await expect(s.list.getByRole('button', { name, exact: true })).toHaveCount(1)
    for (const gateway of ['This Mac', ...names]) {
      const count = await s.section(gateway).locator('.bot-entry').count()
      await expect(s.section(gateway).locator('.group-title:not(.all-gateway-subheading)')).toContainText(gateway + ' · ' + count)
    }
    await expect(s.pinned).toContainText('Workshop')

    // Flat and recent keep the shared area.
    for (const choice of ['Recent activity', 'None']) {
      await s.list.getByRole('button', { name: 'Filter and sort Bots', exact: true }).click()
      const group = page.getByRole('menuitem', { name: choice === 'None' ? /Group by/ : /Sort by/ })
      await group.click()
      await page.getByRole('menuitemradio', { name: choice, exact: true }).click()
      await expect.poll(async () => (await shown()).length).toBe(9)
    }

    // Open, selected, draft and unpin.
    await s.row('Workshop', 'Tulip').click()
    await expect(page.locator('.all-gateway-chat .chat-name')).toContainText('Workshop')
    await expect(s.pinned.locator('.bot-entry.selected')).toHaveCount(1)
    await context(s.row('Studio', 'Jasper'))
    await menuitem(page, 'Unpin Bot').click()
    await expect.poll(shown).toEqual(expected.filter(n => n !== 'Jasper · Studio'))
    await expect(s.section('Studio').getByRole('button', { name: 'Jasper · Studio', exact: true })).toBeVisible()
    expect(meta(studio, 'jasper').pinned).toBe(false)
    expect(writes(server)).toHaveLength(0)
    expect(writes(workshop)).toHaveLength(0)
    await context(s.row('Studio', 'Hermes'))
    await menuitem(page, 'Unpin Bot').click()
    await expect.poll(shown).toEqual(expected.filter(n => n !== 'Jasper · Studio' && n !== 'Hermes · Studio'))
    expect(meta(studio, 'default').pinned).toBe(false)

    // A disconnected gateway's pins leave with its Bots and are not lost.
    await s.windows[1].close()
    workshop.offline = true
    for (const socket of workshop.gateway.clients) socket.terminate()
    await expect.poll(async () => (await shown()).filter(n => n!.endsWith('Workshop'))).toEqual([])
    expect(meta(workshop, 'tulip').pinned).toBe(true)
  } finally { s.close() }
})

test('chats under Bots come from each owner, open in this window, and leave with it', async ({ hq }) => {
  test.setTimeout(180000)
  const { page, server, app } = hq
  const extra = ['ash', 'birch', 'cedar', 'dune', 'elm', 'fern']
  const grow = (fixture: Fixture) => {
    for (const name of extra) if (fixture.profiles.length < 10) fixture.profiles.push({ ...structuredClone(fixture.profiles.find(b => b.name === 'atlas')!), name })
  }
  const side = (gateway: string, pinned: string) => ({ recents: { sessions: [
    { profile: 'jasper', id: 'desk', title: gateway + ' desk notes', pinned: true, unread: true },
    { profile: 'jasper', id: 'trip', title: gateway + ' trip plan' },
    { profile: 'tulip', id: 'seed', title: pinned, pinned: true },
  ] } })
  grow(server)
  // A pinned chat on This Mac, listed by the ordinary list's own menu.
  server.threads.set('jasper-poster', [{ row_id: 1, role: 'assistant', text: 'Ready.' }])
  server.titles.set('jasper-poster', 'Poster review')
  server.pinnedSessions.add('jasper-poster')
  const s = await setup(hq, fixtures => fixtures.forEach(grow))
  try {
    const [, workshop] = s.fixtures
    // Count and answer the one batched read per gateway.
    await app.evaluate((_electron, data) => {
      const g = globalThis as any, loopback = globalThis.fetch
      g.sidebarReads = []
      globalThis.fetch = async (input: any, init?: any) => {
        const url = new URL(input instanceof Request ? input.url : input)
        const body = data[url.origin]
        if (body && url.pathname === '/api/profiles/sessions/sidebar') {
          g.sidebarReads.push(url.origin)
          return Response.json(body)
        }
        return loopback(input, init)
      }
    }, { [origins[0]]: side('Studio', 'Studio seedlings'), [origins[1]]: side('Workshop', 'Workshop seedlings') })
    const reads = () => app.evaluate(() => (globalThis as any).sidebarReads as string[])
    await page.evaluate(() => {
      const prefs = JSON.parse(localStorage.getItem('hq.settings') || '{}')
      // A stored Off from an older version reads as Pinned only.
      localStorage.setItem('hq.settings', JSON.stringify({ ...prefs, chatsUnder: 'off' }))
    })
    await page.reload()
    await jasper(page)
    // Workshop has no window: its account answers the same one read.
    await s.windows[1].close()
    const listed = () => server.calls.filter(c => c.method === 'session.list').length
    await page.waitForTimeout(1500)
    const ordinary = listed()
    await s.all()
    const under = (gateway: string, bot = 'Jasper') => s.list.getByRole('group', { name: 'Chats under ' + bot + ' · ' + gateway, exact: true })
    for (const gateway of names) await expect(under(gateway)).toContainText(gateway + ' desk notes')
    await expect(under('Studio')).not.toContainText(/Workshop|trip plan/)
    await expect(under('Studio').locator('button.unread')).toHaveAttribute('title', 'Studio desk notes')
    await page.waitForTimeout(1500)
    const settled = await reads()
    console.log('SIDEBAR_READS three gateways, ten Bots each: ' + JSON.stringify(settled) + ' this Mac session.list: ' +
      ordinary + ' in its ordinary list, +' + (listed() - ordinary) + ' after switching')
    await expect(under('Studio')).toContainText('Studio desk notes')
    await expect(under('Workshop', 'Tulip')).toContainText('Workshop seedlings')
    await page.waitForTimeout(3000)
    expect(await reads()).toEqual(settled)
    expect(new Set(settled).size).toBe(2)
    // This Mac's pinned chat: the same list and menu, with no Show under.
    await s.list.getByRole('group', { name: 'Chats under Jasper', exact: true }).getByRole('button', { name: 'Poster review' }).click({ button: 'right' })
    await expect(page.getByRole('menuitem', { name: 'Unpin chat', exact: true })).toBeVisible()
    await expect(page.getByRole('menuitem', { name: /Show under|from under/ })).toHaveCount(0)
    await page.keyboard.press('Escape')
    expect(settled.length).toBeLessThanOrEqual(4)

    for (const scheme of ['light', 'dark'] as const) {
      await page.emulateMedia({ colorScheme: scheme, reducedMotion: 'reduce' })
      await page.mouse.move(900, 500)
      await under('Studio').scrollIntoViewIfNeeded()
      await shot(page, 'chats-under-bots-' + scheme)
    }
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })

    // The owner's own choice wins over this window's.
    await context(s.row('Studio', 'Jasper'))
    await menuitem(page, 'Chats under Jasper').click()
    await expect(page.locator('[role^="menuitem"]').filter({ hasText: /^Off$/ })).toHaveCount(0)
    await page.locator('[role^="menuitem"]').filter({ hasText: /^Pinned \+ 1 recent$/ }).click()
    await expect(under('Studio')).toContainText('Studio trip plan')
    await expect(under('Workshop')).not.toContainText('trip plan')

    // A child opens in this window, on its own gateway.
    const trip = under('Workshop').getByRole('button', { name: /Workshop desk notes/ })
    await trip.click()
    await expect(page.locator('.all-gateway-chat .chat-name')).toContainText('Workshop')
    await expect(trip).toHaveAttribute('aria-current', 'true')

    // Tiles show no chats; rows do.
    await expect(under('Workshop', 'Tulip')).toBeVisible()
    await context(s.row('Workshop', 'Tulip'))
    await menuitem(page, 'Pin Bot').click()
    await expect(s.pinned.getByRole('button', { name: 'Tulip · Workshop', exact: true })).toBeVisible()
    await expect(under('Workshop', 'Tulip')).toHaveCount(0)

    // Nothing from a disconnected gateway stays.
    for (const window of s.windows) if (!window.isClosed()) await window.close()
    workshop.offline = true
    for (const socket of workshop.gateway.clients) socket.terminate()
    await expect(s.list).not.toContainText('Workshop desk notes')
  } finally { s.close() }
})

test('shared pins and menus in light and dark', async ({ hq }) => {
  const folder = process.env.HQ_PINS_EVIDENCE
  test.skip(!folder, 'Screenshots are taken on request.')
  test.setTimeout(180000)
  const { page } = hq
  const s = await setup(hq, fixtures => {
    meta(fixtures[0], 'jasper').pinned = true
    meta(fixtures[1], 'tulip').pinned = true
  })
  try {
    await s.all()
    for (const look of ['faces', 'rows']) {
      if (look === 'rows') {
        // The same saved choice as Settings → Appearance → Pinned Bots.
        await page.evaluate(() => {
          const prefs = JSON.parse(localStorage.getItem('hq.settings') || '{}')
          localStorage.setItem('hq.settings', JSON.stringify({ ...prefs, pinnedLook: 'rows' }))
        })
        await page.reload()
        await expect(s.pinned.locator('.pin-rows .bot-button')).toHaveCount(8)
      }
      for (const scheme of ['light', 'dark'] as const) {
        await page.emulateMedia({ colorScheme: scheme, reducedMotion: 'reduce' })
        await page.mouse.move(900, 500)
        await expect(s.pinned.locator('.bot-button')).toHaveCount(8)
        await shot(page, `shared-pins-${look === 'faces' ? 'tiles' : 'rows'}-${scheme}`)
      }
    }
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    await context(s.row('Workshop', 'Jasper'))
    await shot(page, 'menu-all-gateways-workshop-jasper')
    await page.keyboard.press('Escape')
    await context(s.row('Studio', 'Hermes'))
    await shot(page, 'menu-main-bot-unpin')
    await page.keyboard.press('Escape')
    const studio = s.windows[0]
    await studio.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    await context(studio.locator('#bot-list .bot-button[data-profile="default"]'))
    await shot(studio, 'menu-main-bot-single-list')
    // Restoring the window size can close the menu; reopen it.
    await studio.keyboard.press('Escape')
    await context(studio.locator('#bot-list .bot-button[data-profile="default"]'))
    await menuitem(studio, 'Unpin Bot').click()
    await expect(studio.locator('#bot-list .bot-group .bot-button[data-profile="default"]')).toBeVisible()
    await studio.mouse.move(900, 500)
    await shot(studio, 'single-list-main-bot-unpinned')
  } finally { s.close() }
})

// Answers the batched chats read, failing it first for any origin in `failing`.
const sidebars = (app: ElectronApplication, failing: string[] = []) => app.evaluate((_electron, data) => {
  const g = globalThis as any, loopback = globalThis.fetch
  g.failing = data.failing
  g.title = undefined
  g.sidebarReads = []
  globalThis.fetch = async (input: any, init?: any) => {
    const url = new URL(input instanceof Request ? input.url : input)
    if (data.origins.includes(url.origin) && url.pathname === '/api/profiles/sessions/sidebar') {
      g.sidebarReads.push(url.origin)
      if (g.failing.includes(url.origin)) return new Response('broken', { status: 500 })
      return Response.json({ recents: { sessions: [{ profile: 'jasper', id: 'desk', title: g.title ?? 'Desk notes', pinned: true }] } })
    }
    return loopback(input, init)
  }
}, { origins, failing })
const chatsOf = (list: Locator, gateway: string) => list.getByRole('group', { name: 'Chats under Jasper · ' + gateway, exact: true })

test('Chat history on a This Mac Bot leaves another gateway’s chat', async ({ hq }) => {
  test.setTimeout(150000)
  const { page } = hq
  await jasper(page)
  const s = await setup(hq)
  try {
    await s.all()
    await s.row('Studio', 'Jasper').click()
    await expect(page.locator('.all-gateway-chat')).toBeVisible()
    await context(s.row('This Mac', 'Jasper'))
    await menuitem(page, 'Chat history').click()
    await expect(page.locator('.all-gateway-chat')).toHaveCount(0)
    await expect(s.row('Studio', 'Jasper')).not.toHaveAttribute('aria-current', 'true')
    await expect(s.row('This Mac', 'Jasper')).toHaveAttribute('aria-current', 'true')
  } finally { s.close() }
})

test('a failed chats read is asked again on focus and Refresh Bots, never by itself', async ({ hq }) => {
  test.setTimeout(150000)
  const { page, app } = hq
  await jasper(page)
  const s = await setup(hq)
  try {
    await sidebars(app, origins)
    await page.evaluate(() => {
      const prefs = JSON.parse(localStorage.getItem('hq.settings') || '{}')
      localStorage.setItem('hq.settings', JSON.stringify({ ...prefs, chatsUnder: 'pinned', pinnedLook: 'rows' }))
    })
    await page.reload()
    await jasper(page)
    await s.all()
    const reads = () => app.evaluate(() => (globalThis as any).sidebarReads as string[])
    await expect.poll(async () => new Set(await reads()).size).toBe(2)
    await page.waitForTimeout(1500)
    const failed = (await reads()).length
    await page.waitForTimeout(3000)
    expect((await reads()).length).toBe(failed)
    const heal = (origin: string) => app.evaluate((_electron, ok) => {
      const g = globalThis as any
      g.failing = g.failing.filter((o: string) => o !== ok)
    }, origin)
    await heal(origins[0])
    await page.evaluate(() => window.dispatchEvent(new Event('focus')))
    await expect(chatsOf(s.list, 'Studio')).toContainText('Desk notes')
    await heal(origins[1])
    await s.list.getByRole('button', { name: 'Filter and sort Bots', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Refresh Bots', exact: true }).click()
    await expect(chatsOf(s.list, 'Workshop')).toContainText('Desk notes')
  } finally { s.close() }
})

test('a closed gateway’s menu claims no Main Bot', async ({ hq }) => {
  test.setTimeout(150000)
  const { page } = hq
  await jasper(page)
  const s = await setup(hq)
  try {
    await s.windows[1].close()
    await s.all()
    await context(s.row('Studio', 'Jasper'))
    await expect(menuitem(page, 'Main Bot')).toBeVisible()
    await page.keyboard.press('Escape')
    for (const bot of ['Jasper', 'Tulip']) {
      await context(s.row('Workshop', bot))
      await expect(menuitem(page, 'Chat history')).toBeVisible()
      await expect(page.locator('[role^="menuitem"]').filter({ hasText: /Main Bot/ })).toHaveCount(0)
      await page.keyboard.press('Escape')
    }
  } finally { s.close() }
})

test('Chats under on another gateway’s pinned tile shows the chats here', async ({ hq }) => {
  test.setTimeout(150000)
  const { page, app } = hq
  await jasper(page)
  const s = await setup(hq, fixtures => fixtures.forEach(f => { meta(f, 'jasper').pinned = true }))
  try {
    await sidebars(app)
    await s.all()
    await expect(chatsOf(s.list, 'Studio')).toHaveCount(0)
    await context(s.pinned.getByRole('button', { name: 'Jasper · Studio', exact: true }))
    await menuitem(page, 'Chats under Jasper').click()
    await page.locator('[role^="menuitem"]').filter({ hasText: /^Pinned only$/ }).click()
    await expect(chatsOf(s.list, 'Studio')).toContainText('Desk notes')
    // A pin made in that gateway's own window shows once this one is used again.
    await app.evaluate(() => { (globalThis as any).title = 'New pin' })
    await page.evaluate(() => window.dispatchEvent(new Event('focus')))
    await expect(chatsOf(s.list, 'Studio')).toContainText('New pin')
  } finally { s.close() }
})
