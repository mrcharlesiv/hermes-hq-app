// The Bots menus are the same, and open the same way, in one gateway and in
// All Gateways. Three fictional gateways own Bots with the same handles.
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
// Jasper talked a minute ago; everyone else long ago.
const age = (fixture: Fixture) => fixture.profiles.forEach(p => {
  const last = p.name === 'jasper' ? Math.floor(Date.now() / 1000) - 60 : 100
  p.canonical_session = { id: p.name + '-main', last_active: last }
  for (const row of fixture.threads.get(p.name + '-main') ?? []) row.timestamp = last
})

async function setup(hq: HQ, prepare?: (fixtures: Fixture[]) => void) {
  const { app, page, resize } = hq
  const fixtures = [new Fixture(), new Fixture()], windows: Page[] = []
  prepare?.(fixtures)
  for (let i = 0; i < origins.length; i++) {
    await installStudio(app, fixtures[i], false, origins[i])
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(({ address, name }) => window.hq.call('gatewayAdd', { address, name }), { address: origins[i], name: names[i] })
    await expect.poll(() => app.windows().length).toBe(i + 2)
    const remote = app.windows().find(w => w !== page && !windows.includes(w))!
    windows.push(remote)
    await jasper(remote)
  }
  await page.reload()
  await jasper(page)
  await resize(1280, 860)
  await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
  const mode = async (name: string) => {
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name, exact: true }).click()
  }
  const list = page.locator('#bot-list')
  const all = () => mode('All Gateways')
  const pinned = list.getByRole('region', { name: 'Pinned Bots', exact: true })
  const section = (gateway: string) => list.getByRole('region', { name: gateway, exact: true })
  const row = (gateway: string, bot: string) => list.getByRole('button', { name: bot + ' · ' + gateway, exact: true })
  const close = () => {
    for (const fixture of fixtures) {
      for (const socket of fixture.gateway.clients) socket.terminate()
      fixture.gateway.close()
    }
  }
  return { fixtures, windows, all, mode, list, pinned, section, row, close }
}

test('a recreated handle cannot resurrect a saved side tab from a closed peer', async ({hq}) => {
  const s = await setup(hq), {page}=hq
  try {
    await s.all()
    const studio=s.fixtures[0], row=s.row('Studio','Atlas')
    const book=()=>page.evaluate(()=>window.hq.call('gatewayTabs',{}))
    await expect(row).toBeVisible()
    await s.windows[0].close()
    await page.evaluate(()=>window.hq.call('gatewayDirectory',{refresh:true}))
    await expect(row).toBeVisible()
    const before=await book(), gateway=before.gateways.find(g=>g.name==='Studio')!.id
    const pin={gateway,profile:'atlas',sid:'atlas-side',title:'Previous Atlas notes',pinned:true}
    const saved=await page.evaluate(({before,pin})=>window.hq.call('gatewayTabs',{
      revision:before.revision,tabs:[...before.tabs,pin],history:[pin],index:0,
    }),{before,pin})
    expect(saved.tabs.some(t=>t.sid===pin.sid && t.pinned)).toBe(true)
    const old=studio.profiles.find(p=>p.name==='atlas')!
    studio.profiles=studio.profiles.filter(p=>p!==old)
    await page.evaluate(()=>window.hq.call('gatewayDirectory',{refresh:true}))
    await expect(row).toHaveCount(0)
    studio.profiles.push({...old,canonical_session:{id:'another-main',last_active:100}})
    await page.evaluate(()=>window.hq.call('gatewayDirectory',{refresh:true}))
    await expect(row).toBeVisible()
    expect((await book()).tabs.filter(t=>t.sid===pin.sid)).toEqual([])
  } finally {s.close()}
})

const trigger = (page: Page) => page.getByRole('button', { name: 'Filter and sort Bots', exact: true })
const labels = (page: Page) => page.getByRole('menu').first().locator('[role^="menuitem"]:not([data-back])')
  .evaluateAll(items => items.map(item => item.querySelector('.menu-label')!.textContent!.trim()))
const item = (page: Page, name: string) => page.locator('[role^="menuitem"]').filter({ has: page.locator('.menu-label', { hasText: new RegExp('^' + name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '$') }) })
/** Every label, submenus included. The menu must be open and is closed after. */
async function tree(page: Page) {
  const result: Record<string, string[]> = {}
  for (const name of await labels(page)) {
    result[name] = []
    const entry = item(page, name)
    if (await entry.getAttribute('aria-haspopup') !== 'menu') continue
    await entry.press('ArrowRight')
    result[name] = await labels(page)
    await page.keyboard.press('ArrowLeft')
  }
  await page.keyboard.press('Escape')
  return result
}
async function choose(page: Page, menu: string, value?: string) {
  await trigger(page).click()
  if (!value) return item(page, menu).click()
  await item(page, menu).press('ArrowRight')
  await page.getByRole('menuitemradio', { name: value, exact: true }).press('Enter')
}
async function checked(page: Page, menu: string) {
  await trigger(page).click()
  await item(page, menu).press('ArrowRight')
  const value = await page.locator('[role="menuitemradio"][aria-checked="true"] .menu-label').textContent()
  await page.keyboard.press('Escape')
  return value
}
/** A point of the list that is no row, heading or button. */
const blank = (page: Page) => page.locator('#bot-list .side-scroll').evaluate(el => {
  const r = el.getBoundingClientRect()
  for (let y = r.bottom - 3; y > r.top; y -= 4) for (const x of [r.left + 3, r.left + r.width / 2]) {
    const at = document.elementFromPoint(x, y)
    if (at && el.contains(at) && !at.closest('button,.bot-entry,.group-title')) return { x, y }
  }
  throw Error('No blank space')
})
/** Right-click and compare the menu's corner with the pointer. */
async function atPointer(page: Page, target: Locator, where = { x: 0.7, y: 0.5 }) {
  await target.scrollIntoViewIfNeeded()
  const box = (await target.boundingBox())!
  const x = Math.round(box.x + box.width * where.x), y = Math.round(box.y + box.height * where.y)
  await page.mouse.click(x, y, { button: 'right' })
  const menu = page.getByRole('menu')
  await expect(menu).toBeVisible()
  const placed = await menu.evaluate((el: HTMLElement) => ({ left: parseFloat(el.style.left), top: parseFloat(el.style.top),
    width: el.offsetWidth, height: el.offsetHeight, W: innerWidth, H: innerHeight }))
  const clamp = (value: number, size: number, edge: number) => Math.max(8, Math.min(value, edge - size - 8))
  expect(Math.abs(placed.left - clamp(x, placed.width, placed.W))).toBeLessThanOrEqual(3)
  expect(Math.abs(placed.top - clamp(y, placed.height, placed.H))).toBeLessThanOrEqual(3)
  await page.keyboard.press('Escape')
  await expect(menu).toHaveCount(0)
}
const shot = async (target: Page, name: string) => {
  const folder = process.env.HQ_MENUS_EVIDENCE
  if (!folder) return
  await mkdir(resolve(folder), { recursive: true })
  await target.waitForTimeout(500)
  const cdp = await target.context().newCDPSession(target)
  const size = await target.evaluate(() => ({ width: innerWidth, height: innerHeight }))
  await cdp.send('Emulation.setDeviceMetricsOverride', { ...size, deviceScaleFactor: 2, mobile: false })
  const { data } = await cdp.send('Page.captureScreenshot', { format: 'png' })
  await writeFile(resolve(folder, name + '.png'), Buffer.from(data, 'base64'))
  await cdp.send('Emulation.clearDeviceMetricsOverride')
  await cdp.detach()
}

test('both modes offer the same menus, and every menu opens at the pointer', async ({ hq }) => {
  test.setTimeout(180000)
  const { page } = hq
  await jasper(page)
  const s = await setup(hq, fixtures => { meta(fixtures[0], 'jasper').pinned = true })
  try {
    await trigger(page).click()
    const single = await tree(page)
    expect(Object.keys(single)).toEqual(['Show', 'Activity', 'Sort by', 'Group by', 'Bots in sidebar', 'Pinned Bots', 'Chats under Bots', 'Show hidden Bots'])
    expect(single['Pinned Bots']).toEqual(['Faces', 'Rows'])
    const space = await blank(page)
    await page.mouse.click(space.x, space.y, { button: 'right' })
    const singleSpace = await labels(page)
    await page.keyboard.press('Escape')
    const own = (bot: string) => s.list.locator(`.bot-button[data-profile="${bot}"]`)
    await atPointer(page, own('jasper'))
    await atPointer(page, own('scout'))
    await atPointer(page, own('cove'), { x: 0.2, y: 0.8 })

    await s.all()
    await expect(s.row('Workshop', 'Jasper')).toBeVisible()
    await trigger(page).click()
    const { 'Refresh Bots': extra, ...every } = await tree(page)
    expect(extra).toEqual([])
    expect(every).toEqual(single)
    const at = await blank(page)
    await page.mouse.click(at.x, at.y, { button: 'right' })
    // Creating names this window's gateway; linked Bots are already all listed here.
    expect((await labels(page)).map(name => name.replace(/ · This Mac$/, ''))).toEqual(
      [...singleSpace.filter(name => name !== 'Add Bots from gateways'), 'Refresh Bots'])
    await expect(item(page, 'New Bot · This Mac')).toBeVisible()
    await page.keyboard.press('Escape')

    // Face tiles and rows, this gateway's and another's, and near the edges.
    for (const gateway of ['This Mac', 'Studio']) await atPointer(page, s.row(gateway, 'Scout'))
    await atPointer(page, s.row('This Mac', 'Jasper'), { x: 0.9, y: 0.2 })
    await atPointer(page, s.row('Studio', 'Jasper'))
    await atPointer(page, s.row('Workshop', 'Atlas'), { x: 0.2, y: 0.9 })
    await s.row('Workshop', 'Milo').scrollIntoViewIfNeeded()
    await atPointer(page, s.row('Workshop', 'Milo'), { x: 0.05, y: 0.9 })
    // Shift+F10 opens at the row's corner, as in one gateway, and returns focus.
    const target = s.row('Studio', 'Atlas')
    await target.focus()
    const box = (await target.boundingBox())!
    await page.keyboard.press('Shift+F10')
    const corner = await page.getByRole('menu').evaluate((el: HTMLElement) => ({ left: parseFloat(el.style.left), top: parseFloat(el.style.top), height: el.offsetHeight, H: innerHeight }))
    expect(Math.abs(corner.left - Math.max(8, box.x))).toBeLessThanOrEqual(3)
    expect(Math.abs(corner.top - Math.min(box.y + box.height, corner.H - corner.height - 8))).toBeLessThanOrEqual(3)
    await page.keyboard.press('Escape')
    await expect(target).toBeFocused()

    // Faces and Rows from the menu, shared with the single view and Settings.
    await expect(s.pinned.locator('.pin-grid')).toHaveCount(1)
    await choose(page, 'Pinned Bots', 'Rows')
    await expect(s.pinned.locator('.pin-rows')).toHaveCount(1)
    await atPointer(page, s.row('Studio', 'Scout'))
    await s.mode('This Mac')
    await expect(s.list.locator('.pin-rows')).toHaveCount(1)
    expect(await checked(page, 'Pinned Bots')).toBe('Rows')
    await choose(page, 'Pinned Bots', 'Faces')
    await expect(s.list.locator('.pin-grid')).toHaveCount(1)
  } finally { s.close() }
})

test('filters and Bots in sidebar cover every gateway, one without a window, and each mode keeps its own', async ({ hq }) => {
  test.setTimeout(180000)
  const { page } = hq
  const s = await setup(hq, fixtures => { fixtures.forEach(age); meta(fixtures[1], 'jasper').pinned = true })
  try {
    // The first entry copies the single view's choice.
    await choose(page, 'Bots in sidebar', 'Pinned Bots only')
    await s.windows[1].close()
    await s.all()
    await expect(s.row('Workshop', 'Jasper')).toBeVisible()
    await expect(s.row('Studio', 'Atlas')).toHaveCount(0)
    expect(await checked(page, 'Bots in sidebar')).toBe('Pinned Bots only')
    await choose(page, 'Bots in sidebar', 'None')
    await expect(s.list.locator('.bot-button')).toHaveCount(0)
    await s.list.getByRole('button', { name: 'Show all Bots', exact: true }).click()
    await expect(s.row('Studio', 'Atlas')).toBeVisible()

    // Every Bot of this Mac talked an hour ago; elsewhere only Jasper did.
    const recent = [...(await s.list.locator('.bot-button[aria-label$="· This Mac"]').evaluateAll(all => all.map(b => b.getAttribute('aria-label')!))),
      'Jasper · Studio', 'Jasper · Workshop'].sort()
    expect(recent.length).toBeGreaterThan(5)
    const shown = () => s.list.locator('.bot-button').evaluateAll(all => all.map(b => b.getAttribute('aria-label')!).sort())
    await choose(page, 'Activity', 'Recently active')
    await expect.poll(shown).toEqual(recent)
    await expect(s.list.locator('.bot-filters')).toContainText('Recently active')
    await choose(page, 'Activity', 'Older')
    await expect(s.row('Workshop', 'Atlas')).toBeVisible()
    for (const name of recent) await expect(s.list.getByRole('button', { name, exact: true })).toHaveCount(0)
    await choose(page, 'Show', 'Group chats')
    await expect(s.list.getByText('No Bots match these filters.', { exact: true })).toBeVisible()
    await expect(s.list.locator('.bot-button')).toHaveCount(0)
    await s.list.getByRole('button', { name: 'Clear Bot filters' }).click()
    await expect(s.row('Workshop', 'Atlas')).toBeVisible()
    await choose(page, 'Show', 'Bots')
    await choose(page, 'Activity', 'Recently active')
    await expect.poll(shown).toEqual(recent)
    await choose(page, 'Clear filters')
    await expect(s.list.locator('.bot-filters')).toHaveCount(0)
    await choose(page, 'Activity', 'Recently active')
    await choose(page, 'Show hidden Bots')

    // The single view still has its own choices.
    await s.mode('This Mac')
    await expect(s.list.locator('.bot-filters')).toHaveCount(0)
    expect(await checked(page, 'Bots in sidebar')).toBe('Pinned Bots only')
    await expect(async () => {
      await trigger(page).click()
      await expect(item(page, 'Show hidden Bots')).toHaveAttribute('aria-checked', 'true')
    }).toPass()
    await page.keyboard.press('Escape')
    await choose(page, 'Bots in sidebar', 'All Bots')
    await choose(page, 'Bots in sidebar', 'None')
    await s.all()
    expect(await checked(page, 'Bots in sidebar')).toBe('All Bots')

    // A restart keeps each mode's own choices, and drops Show and Activity as the single view does.
    await expect(s.list.locator('.bot-filters')).toContainText('Recently active')
    await page.reload()
    await expect(s.row('Workshop', 'Atlas')).toBeVisible()
    await expect(s.list.locator('.bot-filters')).toHaveCount(0)
    expect(await checked(page, 'Activity')).not.toBe('Recently active')
    expect(await checked(page, 'Bots in sidebar')).toBe('All Bots')
    await trigger(page).click()
    await expect(item(page, 'Show hidden Bots')).toHaveAttribute('aria-checked', 'false')
    await page.keyboard.press('Escape')
    await s.mode('This Mac')
    expect(await checked(page, 'Bots in sidebar')).toBe('None')
  } finally { s.close() }
})

test('another gateway’s hidden Bots are listed only to unhide them, and counted nowhere', async ({ hq }) => {
  test.setTimeout(180000)
  const { page, server } = hq
  const hide = (fixture: Fixture, profile: string) => Object.assign(meta(fixture, profile), { hidden: true, pinned: true })
  hide(server, 'milo')
  await page.reload()
  await jasper(page)
  const s = await setup(hq, fixtures => { hide(fixtures[0], 'orbit'); hide(fixtures[1], 'tulip') })
  try {
    const [studio, workshop] = s.fixtures
    await s.windows[1].close()
    await s.all()
    // Open window, closed window and this window each list their own.
    for (const [gateway, bot] of [['This Mac', 'Milo'], ['Studio', 'Orbit'], ['Workshop', 'Tulip']]) {
      await expect(s.section(gateway).getByRole('button', { name: /Hidden Bots 1/ })).toBeVisible()
      await expect(s.section(gateway).getByRole('button', { name: bot + ' · ' + gateway, exact: true })).toHaveAttribute('data-hidden')
      await expect(s.pinned.getByRole('button', { name: bot + ' · ' + gateway, exact: true })).toHaveCount(0)
      await expect(s.section(gateway).locator('.group-title').first()).toContainText(gateway + ' · ' + await s.section(gateway).locator('.bot-button:not([data-hidden])').count())
    }
    await expect(s.list.locator('.bot-entry.unread')).toHaveCount(0)
    const directory = await page.evaluate(() => window.hq.call('gatewayDirectory', { refresh: true }))
    expect(JSON.stringify(directory)).not.toContain('"hidden":')
    expect(directory.filter(g => g.id).flatMap(g => g.bots.map(b => b.profile)).filter(p => p === 'orbit' || p === 'tulip')).toHaveLength(2)
    await page.getByRole('button', { name: 'Start chat in a tab', exact: true }).click()
    const picker = page.getByRole('dialog', { name: 'New Chat With…', exact: true })
    await expect(picker.getByRole('button', { name: 'Atlas · Studio · @atlas', exact: true })).toBeVisible()
    await expect(picker.getByRole('button', { name: 'Orbit · Studio · @orbit', exact: true })).toHaveCount(0)
    await page.keyboard.press('Escape')

    // Its own gateway's hidden Bot has the ordinary menu; another's offers Unhide alone.
    await s.row('This Mac', 'Milo').click({ button: 'right' })
    await expect(item(page, 'Unhide')).toBeVisible()
    await expect(item(page, 'Chat history')).toBeVisible()
    await page.keyboard.press('Escape')
    await s.row('Studio', 'Orbit').click()
    await expect(page.locator('.all-gateway-chat')).toHaveCount(0)
    expect(await labels(page)).toEqual(['Unhide'])
    await item(page, 'Unhide').click()
    await expect.poll(() => meta(studio, 'orbit').hidden).toBe(false)
    await expect(s.section('Studio').getByRole('button', { name: /Hidden Bots/ })).toHaveCount(0)
    await atPointer(page, s.row('Workshop', 'Tulip'))
    await s.row('Workshop', 'Tulip').click({ button: 'right' })
    await item(page, 'Unhide').click()
    await expect.poll(() => meta(workshop, 'tulip').hidden).toBe(false)
    expect(writes(server)).toHaveLength(0)

    await choose(page, 'Show hidden Bots')
    await expect(s.list.getByRole('button', { name: /Hidden Bots/ })).toHaveCount(0)
  } finally { s.close() }
})

test('section headings have this gateway’s menu; another gateway offers Mark all as read', async ({ hq }) => {
  test.setTimeout(180000)
  const { page, server } = hq
  await jasper(page)
  const s = await setup(hq)
  try {
    const heading = (gateway: string, name: string) => s.section(gateway).locator('.all-gateway-subheading').filter({ hasText: name })
    const order = () => s.section('This Mac').locator('.all-gateway-subheading button[aria-expanded]:not([aria-haspopup])').allTextContents()
    await s.list.locator('.group-title').filter({ hasText: 'Work' }).click({ button: 'right' })
    const single = await labels(page)
    await page.keyboard.press('Escape')
    await s.all()
    await heading('This Mac', 'Work').click({ button: 'right' })
    await expect(page.getByRole('menu')).toBeVisible()
    const mine = await labels(page)
    expect(mine).toEqual(['New Bot', 'New section', 'Rename section', 'Move up', 'Move down', 'Mark all as read', 'Delete Section'])
    expect(single).toEqual(mine)
    await page.keyboard.press('Escape')
    const before = await order()
    const at = before.indexOf('Work')
    await heading('This Mac', 'Work').click({ button: 'right' })
    await item(page, at ? 'Move up' : 'Move down').click()
    await expect.poll(async () => (await order()).indexOf('Work')).toBe(at ? at - 1 : 1)
    // Folding is this window's and leaves the rows of the other sections.
    await heading('This Mac', 'Home').locator('button').first().click()
    await expect(s.row('This Mac', 'Cove')).toHaveCount(0)
    await expect(s.row('This Mac', 'Jasper')).toBeVisible()
    await atPointer(page, heading('This Mac', 'Work'))

    await s.row('Workshop', 'Jasper').click({ button: 'right' })
    await item(page, 'Mark as unread').click()
    await expect(s.list.locator('.bot-entry.unread')).toHaveCount(1)
    await heading('Workshop', 'Work').click({ button: 'right' })
    expect(await labels(page)).toEqual(['Mark all as read'])
    await item(page, 'Mark all as read').click()
    await expect(s.list.locator('.bot-entry.unread')).toHaveCount(0)
    expect(writes(server).filter(c => c.params.ui_meta?.['hermes-bots']?.sectionName)).toHaveLength(0)
  } finally { s.close() }
})

test('the Bots menus in light and dark', async ({ hq }) => {
  test.skip(!process.env.HQ_MENUS_EVIDENCE, 'Screenshots are taken on request.')
  test.setTimeout(180000)
  const { page } = hq
  const s = await setup(hq, fixtures => {
    meta(fixtures[0], 'jasper').pinned = true
    meta(fixtures[1], 'tulip').pinned = true
  })
  try {
    for (const scheme of ['light', 'dark'] as const) {
      await page.emulateMedia({ colorScheme: scheme, reducedMotion: 'reduce' })
      if (scheme === 'dark') await s.mode('This Mac')
      await trigger(page).click()
      await shot(page, 'filter-menu-single-' + scheme)
      await page.keyboard.press('Escape')
      await s.all()
      await expect(s.row('Workshop', 'Jasper')).toBeVisible()
      await trigger(page).click()
      await shot(page, 'filter-menu-all-gateways-' + scheme)
      await page.keyboard.press('Escape')
      // Tall enough that the menu needn't move up from the pointer.
      await hq.resize(1280, 1120)
      for (const [name, target] of [['row', s.row('This Mac', 'Jasper')], ['tile', s.row('Studio', 'Scout')]] as const) {
        const box = (await target.boundingBox())!
        // A visible pointer mark, for the picture only.
        const point = { x: Math.round(box.x + box.width * 0.6), y: Math.round(box.y + box.height * 0.5) }
        await page.evaluate(({ x, y }) => {
          const dot = document.createElement('i')
          dot.id = 'pointer-mark'
          dot.style.cssText = `position:fixed;left:${x - 4}px;top:${y - 4}px;width:8px;height:8px;border-radius:4px;background:red;z-index:99999;pointer-events:none`
          document.body.append(dot)
        }, point)
        await page.mouse.click(point.x, point.y, { button: 'right' })
        await shot(page, `right-click-${name}-all-gateways-${scheme}`)
        await page.keyboard.press('Escape')
        await page.evaluate(() => document.getElementById('pointer-mark')?.remove())
      }
      await hq.resize(1280, 860)
      await choose(page, 'Pinned Bots', 'Rows')
      await page.mouse.move(900, 500)
      await shot(page, 'pinned-rows-all-gateways-' + scheme)
      await choose(page, 'Pinned Bots', 'Faces')
    }
  } finally { s.close() }
})
