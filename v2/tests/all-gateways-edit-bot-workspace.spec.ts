// Edit Bot from an All Gateways chat: three fictional gateways each own a
// "Jasper". The editor must open on the owner's gateway and nowhere else.
import { test, expect, Fixture, jasper } from './support/fixture'
import { base, installStudio } from './support/studio'
import { mkdir } from 'node:fs/promises'
import { resolve } from 'node:path'
import { HEAD_KEY, defaultHead, storedHead } from '../src/hq/heads/head'
import type { ElectronApplication, Page } from '@playwright/test'

test.skip(process.platform !== 'darwin', 'All Gateways is a desktop Mac stage.')

const origins = [base, 'https://workshop.example.invalid:10000']
const names = ['Studio', 'Workshop']

async function setup(hq: { app: ElectronApplication; page: Page; resize: (w: number, h: number) => Promise<unknown> }) {
  const { app, page, resize } = hq
  const fixtures: Fixture[] = [], windows: Page[] = [], ids: string[] = []
  for (let i = 0; i < origins.length; i++) {
    const fixture = new Fixture()
    fixtures.push(fixture)
    const own = fixture.profiles.find(b => b.name === 'jasper')!
    own.ui_meta[HEAD_KEY] = storedHead({ ...defaultHead('jasper'), color: i ? 'rose' : 'lilac' })
    own.ui_meta_revisions[HEAD_KEY] = 2
    await installStudio(app, fixture, false, origins[i])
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
  await resize(1280, 800)
  await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
  await page.locator('.side-top .page-heading button').click()
  await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
  const row = (gateway: string, bot = 'Jasper') => page.locator('#bot-list').getByRole('region', { name: gateway, exact: true })
    .getByRole('button', { name: bot + ' · ' + gateway, exact: true })
  const header = page.locator('.all-gateway-chat .chat-head, .all-gateway-chat .chat header').first()
  const edit = { click: async () => {
    await page.locator('.all-gateway-chat .chat').getByRole('button', { name: 'Chat actions', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Bot actions', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Edit Bot', exact: true }).click()
  } }
  const open = async (gateway: string, bot = 'Jasper') => {
    await row(gateway, bot).click()
    await expect(page.locator('.all-gateway-chat .chat-name')).toContainText(gateway)
    await expect(page.locator('#linked-composer')).toBeEnabled()
  }
  const close = () => {
    for (const fixture of fixtures) {
      for (const socket of fixture.gateway.clients) socket.terminate()
      fixture.gateway.close()
    }
  }
  return { fixtures, windows, ids, row, header, edit, open, close }
}
const editors = (pages: Page[]) => Promise.all(pages.map(p => p.locator('.bot-editor').count()))

test('Edit Bot in an All Gateways chat opens the owning gateway editor for that Bot', async ({ hq }) => {
  test.setTimeout(120000)
  const { page } = hq
  const s = await setup(hq)
  try {
    for (const i of [0, 1]) {
      await s.open(names[i])
      await s.edit.click()
      const editor = s.windows[i].locator('.bot-editor')
      await expect(editor.getByLabel('Bot name')).toHaveValue('Jasper')
      expect(await editors([page, ...s.windows])).toEqual([0, +!i, +!!i])
      await s.windows[i].keyboard.press('Escape')
      await expect(editor).toHaveCount(0)
    }
  } finally { s.close() }
})

test('a closed gateway window opens on the Bot, and the chat can edit it again', async ({ hq }) => {
  test.setTimeout(150000)
  const { page, app } = hq
  const s = await setup(hq)
  try {
    await s.windows[0].close()
    await s.open('Studio')
    await page.locator('#linked-composer').fill('Still here after the window opens.')
    await s.edit.click()
    await expect.poll(() => app.windows().length).toBe(3)
    const studio = app.windows().find(w => w !== page && w !== s.windows[1])!
    await expect(studio.locator('.bot-editor').getByLabel('Bot name')).toHaveValue('Jasper')
    expect(await editors([page, s.windows[1]])).toEqual([0, 0])
    await studio.keyboard.press('Escape')
    await expect(studio.locator('.bot-editor')).toHaveCount(0)
    await expect(page.locator('#linked-composer')).toBeEnabled()
    await expect(page.locator('#linked-composer')).toHaveValue('Still here after the window opens.')
    await s.edit.click()
    await expect(studio.locator('.bot-editor').getByLabel('Bot name')).toHaveValue('Jasper')
  } finally { s.close() }
})

const accent = (page: Page, selector: string) => page.locator(selector).evaluate(el => getComputedStyle(el).getPropertyValue('--accent'))
const shot = async (page: Page, name: string) => {
  const folder = process.env.HQ_EDIT_BOT_EVIDENCE
  if (!folder) return
  await mkdir(resolve(folder), { recursive: true })
  await page.mouse.move(4, 4)
  await page.waitForTimeout(600)
  await page.screenshot({ path: resolve(folder, name + '.png') })
}
const writes = (fixture: Fixture, method: string) => fixture.calls.filter(c => c.method === method)

test('color and shape saved from All Gateways reach the open chat; a stale revision keeps the draft', async ({ hq }) => {
  test.setTimeout(150000)
  const { page, server } = hq
  const photo = await page.evaluate(() => {
    const c = document.createElement('canvas'); c.width = c.height = 256
    const ctx = c.getContext('2d')!; ctx.fillStyle = '#e76f51'; ctx.fillRect(0, 0, 256, 256)
    ctx.fillStyle = '#ffffff'; ctx.beginPath(); ctx.arc(128, 100, 46, 0, 7); ctx.arc(128, 250, 90, 0, 7); ctx.fill()
    return c.toDataURL()
  })
  const s = await setup(hq)
  try {
    const [studio, workshop] = s.fixtures
    const row = studio.profiles.find(b => b.name === 'jasper')!
    row.ui_meta['hermes-bots'].imageKind = 'photo'
    row.has_avatar = true
    studio.avatars.set('jasper', photo)
    await s.windows[0].reload()
    await jasper(s.windows[0])
    await s.open('Studio')
    await page.locator('#linked-composer').fill('Keep this Studio draft.')
    const before = await accent(page, '.all-gateway-chat .chat')
    const host = await accent(page, 'html')

    // Someone else saves first: the editor and its unsaved choice stay.
    await s.edit.click()
    const editor = s.windows[0].locator('.bot-editor')
    const teal = editor.getByRole('button', { name: 'Teal', exact: true })
    await teal.click()
    row.ui_meta_revisions[HEAD_KEY]++
    await editor.getByRole('button', { name: 'Save', exact: true }).click()
    await expect(editor.getByRole('alert')).toBeVisible()
    await expect(teal).toHaveAttribute('aria-pressed', 'true')
    expect(row.ui_meta[HEAD_KEY]).toMatchObject({ color: 'lilac' })
    await s.windows[0].keyboard.press('Escape')
    const discard = s.windows[0].getByRole('button', { name: /^Discard/ })
    if (await discard.count()) await discard.click()
    await expect(editor).toHaveCount(0)
    await s.windows[0].reload()
    await jasper(s.windows[0])
    await s.open('Studio')

    await s.edit.click()
    await teal.click()
    await expect(editor.locator('.face-preview img')).toBeVisible()
    await shot(s.windows[0], 'owner-editor-from-all-gateways')
    await editor.getByRole('button', { name: 'Save', exact: true }).click()
    await expect(editor).toHaveCount(0)
    expect(row.ui_meta[HEAD_KEY]).toMatchObject({ color: 'teal' })
    await expect.poll(() => accent(page, '.all-gateway-chat .chat')).not.toBe(before)
    expect(await accent(page, 'html')).toBe(host)
    await expect(page.locator('#linked-composer')).toHaveValue('Keep this Studio draft.')
    expect(studio.avatars.get('jasper')).toBe(photo)
    await expect(page.locator('.all-gateway-chat .chat-title img.face')).toBeVisible()
    await shot(page, 'all-gateways-chat-after-save')

    // Workshop's drawn namesake: a shape change, and only there.
    await s.open('Workshop')
    const drawn = await s.row('Workshop').screenshot()
    await s.edit.click()
    const other = s.windows[1].locator('.bot-editor')
    await other.getByRole('button', { name: 'Star', exact: true }).click()
    await other.getByRole('button', { name: 'Save', exact: true }).click()
    await expect(other).toHaveCount(0)
    expect(workshop.profiles.find(b => b.name === 'jasper')!.ui_meta[HEAD_KEY]).toMatchObject({ color: 'rose' })
    await expect.poll(async () => (await s.row('Workshop').screenshot()).equals(drawn)).toBe(false)
    for (const fixture of [server, studio, workshop]) expect(writes(fixture, 'profiles.set_asset')).toHaveLength(0)
    expect(writes(server, 'profiles.configure')).toHaveLength(0)

    // Bot Info takes the same route.
    await page.locator('.all-gateway-chat .chat').getByRole('button', { name: 'Chat actions', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Bot Info', exact: true }).click()
    await expect(s.windows[1].getByRole('main', { name: 'Bot Info' })).toBeVisible()
    await expect(page.getByRole('main', { name: 'Bot Info' })).toHaveCount(0)
  } finally { s.close() }
})

test('a Bot removed or renamed while its window was closed opens no editor', async ({ hq }) => {
  test.setTimeout(150000)
  const { page, app } = hq
  const s = await setup(hq)
  try {
    for (const [i, change] of [[0, 'delete'], [1, 'rename']] as const) {
      await s.windows[i].close()
      await s.open(names[i])
      const fixture = s.fixtures[i]
      if (change === 'delete') fixture.profiles = fixture.profiles.filter(b => b.name !== 'jasper')
      else fixture.profiles.find(b => b.name === 'jasper')!.name = 'jasper-renamed'
      const known = app.windows()
      await s.edit.click()
      await expect.poll(() => app.windows().filter(w => !known.includes(w)).length).toBe(1)
      const opened = app.windows().find(w => !known.includes(w))!
      await expect(opened.getByText('Refresh Bots and choose an available Bot.')).toBeVisible()
      expect(await editors(app.windows())).toEqual(app.windows().map(() => 0))
    }
    await expect(page.locator('.bot-editor')).toHaveCount(0)
  } finally { s.close() }
})

test('stale, forged, mismatched and removed-gateway requests stay refused', async ({ hq }) => {
  test.setTimeout(150000)
  const { page, app } = hq
  const s = await setup(hq)
  try {
    await app.evaluate(({ ipcMain }) => {
      const handlers = (ipcMain as any)._invokeHandlers as Map<string, Function>
      const call = handlers.get('hq:call')!
      handlers.set('hq:call', (event: unknown, key: string, payload: any) => {
        if (key === 'linkedBots' && payload?.edit) (globalThis as any).editTarget = payload.edit
        return call(event, key, payload)
      })
    })
    await s.open('Studio')
    await s.edit.click()
    await expect(s.windows[0].locator('.bot-editor')).toBeVisible()
    await s.windows[0].keyboard.press('Escape')
    const target = await app.evaluate(() => (globalThis as any).editTarget as { id: string; profile: string; browse: string })
    expect(target).toMatchObject({ id: s.ids[0], profile: 'jasper' })
    const send = (edit: typeof target | { id: string; profile: string }) =>
      page.evaluate(edit => window.hq.call('linkedBots', { edit }).then(() => 'opened', error => String(error)), edit)
    const refused = async (edit: Parameters<typeof send>[0]) => expect(await send(edit)).toContain('This link changed')
    await refused({ id: target.id, profile: target.profile })
    await refused({ ...target, browse: 'forged' })
    await refused({ ...target, id: s.ids[1] })
    await refused({ ...target, id: '' })
    await refused({ ...target, profile: 'tulip' })
    // Another selection replaces the offer.
    await s.open('Workshop')
    await refused(target)
    expect(await editors([page, ...s.windows])).toEqual([0, 0, 0])
    // A removed gateway is never replaced by a namesake elsewhere.
    await s.open('Studio')
    await s.edit.click()
    await expect(s.windows[0].locator('.bot-editor')).toBeVisible()
    await s.windows[0].keyboard.press('Escape')
    const last = await app.evaluate(() => (globalThis as any).editTarget as typeof target)
    await s.windows[0].close()
    await page.evaluate(id => window.hq.call('gatewayRemove', { id }), s.ids[0])
    const count = app.windows().length
    await refused(last)
    expect(app.windows()).toHaveLength(count)
    expect(await editors([page, s.windows[1]])).toEqual([0, 0])
  } finally { s.close() }
})
