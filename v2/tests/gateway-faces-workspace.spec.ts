import type { Locator, Page } from '@playwright/test'
import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test.use({ withWorkspace: true })
test.skip(process.platform !== 'darwin', 'All Gateways Together uses the Mac tab strip')

const blue = [22, 133, 208, 255], red = [206, 69, 53, 255], violet = [121, 84, 187, 255]
async function picture(page: Page, color: string) {
  return page.evaluate(color => {
    const canvas = document.createElement('canvas'); canvas.width = canvas.height = 96
    const pen = canvas.getContext('2d')!; pen.fillStyle = color; pen.fillRect(0, 0, 96, 96)
    pen.fillStyle = '#ffffff'; pen.fillRect(24, 24, 48, 48)
    return canvas.toDataURL()
  }, color)
}
function photo(fixture: Fixture, image: string) {
  const row = fixture.profiles.find(p => p.name === 'jasper')!
  row.has_avatar = true; row.ui_meta['hermes-bots'].imageKind = 'photo'
  row.ui_meta_revisions ??= {}; row.ui_meta_revisions['hermes-bots'] = (row.ui_meta_revisions['hermes-bots'] || 0) + 1
  fixture.avatars.set('jasper', image)
}
const corner = (row: Locator) => row.locator('img.face').evaluate(async node => {
  const image = node as HTMLImageElement
  await image.decode()
  const canvas = document.createElement('canvas'); canvas.width = canvas.height = 1
  canvas.getContext('2d')!.drawImage(image, 0, 0, 1, 1, 0, 0, 1, 1)
  return [...canvas.getContext('2d')!.getImageData(0, 0, 1, 1).data]
}).catch(() => undefined)
// A Bot without a photo keeps the drawing and color its owner saved.
async function drawn(row: Locator) {
  await expect(row.locator('img.face')).toHaveCount(0)
  expect((await row.locator('.face').first().evaluate(node => node.outerHTML)).toLowerCase()).toContain('#2f9e44')
}

test('Search, the picker, New Chat and Sessions show another gateway Bot photo or its own drawing', async ({ hq }) => {
  test.setTimeout(240000)
  const { app, page, server } = hq, studio = new Fixture()
  const assetReads = () => studio.calls.filter(c => c.method === 'profiles.get_asset').length
  try {
    server.profiles = server.profiles.filter(p => ['default', 'jasper'].includes(p.name))
    studio.profiles = studio.profiles.filter(p => ['jasper', 'default'].includes(p.name))
    const plain = studio.profiles.find(p => p.name === 'default')!
    Object.assign(plain.ui_meta['hermes-bots'], { title: 'Nova', color: '#2f9e44' })
    for (const fixture of [server, studio])
      fixture.threads.set('jasper-proof', fixture.threads.get('jasper-main')!.slice(0, 2))
    server.titles.set('jasper-proof', 'Garden plan')
    studio.titles.set('jasper-proof', 'Studio proofs')
    studio.threads.set('default-proof', studio.threads.get('default-main')!.slice(0, 1))
    studio.titles.set('default-proof', 'Nova notes')
    photo(server, await picture(page, '#1685d0'))
    photo(studio, await picture(page, '#ce4535'))
    await page.reload(); await jasper(page)
    await installStudio(app, studio); await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    const opened = app.waitForEvent('window')
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    const remote = await opened
    await jasper(remote)
    const studioId = (await page.evaluate(() => window.hq.call('gatewayList', undefined))).gateways.find(g => g.name === 'Studio')!.id
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.bringToFront()

    // The Add Bots picker reads a listed Bot only while it is open.
    const listed = (id = studioId, profile = 'jasper') => page.evaluate(({ id, profile }) => window.hq.call('gatewayBrowse',
      { action: 'portrait', view: 'picker-boundary', id, profile, picker: true }).then(r => r.portrait?.length ? 'photo' : 'none', () => 'refused'), { id, profile })
    expect(await listed()).toBe('refused')
    await page.getByRole('button', { name: 'Search', exact: true }).click()
    await page.getByRole('combobox').fill('Add Bots from gateways')
    await page.getByRole('option').filter({ hasText: 'Add Bots from gateways' }).first().click()
    const picker = page.getByRole('dialog', { name: 'Add Bots from gateways' })
    const picked = picker.locator('.row').filter({ hasText: '@jasper' })
    await expect.poll(() => corner(picked)).toEqual(red)
    await drawn(picker.locator('.row').filter({ hasText: '@default' }))
    expect(await listed()).toBe('photo')
    expect(await listed(studioId, 'nobody')).toBe('refused')
    await page.screenshot({ path: test.info().outputPath('picker.png') })
    await page.keyboard.press('Escape')
    await expect(picker).toHaveCount(0)
    await expect.poll(() => listed()).toBe('refused')

    // Search in All Gateways: this window's Bot and the other gateway's.
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    await expect(page.locator('.side-top .page-heading button')).toContainText('All Gateways')
    await page.getByRole('button', { name: 'Search', exact: true }).click()
    const found = (text: string) => page.getByRole('option').filter({ hasText: text })
    await page.getByRole('combobox').fill('jasper')
    await expect.poll(() => corner(found('Studio · @jasper'))).toEqual(red)
    await expect.poll(() => corner(found('This Mac · @jasper'))).toEqual(blue)
    // The photo takes the drawing's place; the name stays beside it.
    const left = async (text: string) => (await found(text).locator('strong').boundingBox())!.x
    expect(await left('Studio · @jasper')).toBe(await left('This Mac · @jasper'))
    await page.screenshot({ path: test.info().outputPath('search.png') })
    await page.getByRole('combobox').fill('Nova')
    await drawn(found('Studio · @default'))
    await page.keyboard.press('Escape')
    await page.keyboard.press('Escape')

    // New Chat picker and Sessions.
    await page.getByRole('button', { name: 'Start chat in a tab', exact: true }).click()
    const choice = page.getByRole('dialog', { name: 'New Chat With…', exact: true })
    await expect.poll(() => corner(choice.getByRole('button').filter({ hasText: 'Studio · @jasper' }))).toEqual(red)
    await drawn(choice.getByRole('button').filter({ hasText: 'Studio · @default' }))
    await choice.getByRole('button', { name: 'Cancel', exact: true }).click()
    await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
    await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Sessions', exact: true }).click()
    const rows = page.locator('.sessions-surface .session-conversation')
    await expect.poll(() => corner(rows.filter({ hasText: 'Studio proofs' }))).toEqual(red)
    await drawn(rows.filter({ hasText: 'Nova notes' }))

    // A changed photo arrives without reopening the page.
    const before = assetReads()
    photo(studio, await picture(page, '#7954bb'))
    await remote.evaluate(() => window.hq.call('gatewayDirectory', { refresh: true }))
    await remote.reload()
    await expect.poll(() => corner(rows.filter({ hasText: 'Studio proofs' })), { timeout: 20000 }).toEqual(violet)
    expect(assetReads()).toBeGreaterThan(before)

    // A Bot saved as a link shows its photo in Search outside the view.
    await page.locator('.sessions-surface .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'This Mac', exact: true }).click()
    await page.evaluate(() => window.hq.call('linkedBots', { refresh: true }))
    await page.evaluate(id => window.hq.call('linkedBots', { refresh: true, source: id }), studioId)
    await page.evaluate(id => window.hq.call('linkedBots', { change: { id, profile: 'jasper', enabled: true } }), studioId)
    await page.evaluate(() => window.hq.call('linkedBots', { dismiss: true }))
    await page.reload()
    await page.locator('.bot-entry.linked-bot').waitFor()
    await page.getByRole('button', { name: 'Search', exact: true }).click()
    await page.getByRole('combobox').fill('Studio jasper')
    await expect.poll(() => corner(found('Studio · @jasper').first())).toEqual(violet)
    await page.keyboard.press('Escape'); await page.keyboard.press('Escape')

    // A closed gateway keeps the drawing in the picker and stays closed. The
    // saved link's sidebar row has its own older read, so unlink it first.
    await page.evaluate(() => window.hq.call('linkedBots', { refresh: true }))
    await page.evaluate(id => window.hq.call('linkedBots', { refresh: true, source: id }), studioId)
    await page.evaluate(id => window.hq.call('linkedBots', { change: { id, profile: 'jasper', enabled: false } }), studioId)
    await page.reload()
    await expect(page.locator('.bot-entry').first()).toBeVisible()
    await expect(page.locator('.bot-entry.linked-bot')).toHaveCount(0)
    await remote.close()
    await expect.poll(() => app.windows().length).toBe(1)
    const reads = assetReads()
    expect(await listed()).toBe('refused')
    await page.evaluate(() => window.hq.call('linkedBots', { refresh: true }))
    expect(await listed()).toBe('refused')
    expect(assetReads()).toBe(reads)
    expect(app.windows()).toHaveLength(1)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})