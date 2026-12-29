import type { Page } from '@playwright/test'
import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test.use({ withWorkspace: true })
test.skip(process.platform !== 'darwin', 'All Gateways Together uses the Mac tab strip')

const local = [22, 133, 208, 255], studioPhoto = [206, 69, 53, 255]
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
function chats(fixture: Fixture, titles: string[]) {
  for (const [index, title] of titles.entries()) {
    fixture.threads.set('jasper-proof-' + index, fixture.threads.get('jasper-main')!.slice(0, 2))
    fixture.titles.set('jasper-proof-' + index, title)
  }
}
const corner = (page: Page, row: string) => page.locator('.sessions-surface .session-conversation').filter({ hasText: row })
  .locator('img.face').evaluate(async node => {
    const image = node as HTMLImageElement
    await image.decode()
    const canvas = document.createElement('canvas'); canvas.width = canvas.height = 1
    canvas.getContext('2d')!.drawImage(image, 0, 0, 1, 1, 0, 0, 1, 1)
    return [...canvas.getContext('2d')!.getImageData(0, 0, 1, 1).data]
  })

test('Sessions follows the gateway at the top, and combined rows show each Bot photo', async ({ hq }) => {
  test.setTimeout(240000)
  const { app, page, server, resize } = hq, studio = new Fixture()
  const surface = page.locator('.sessions-surface')
  const rows = surface.locator('.session-conversation')
  const own = rows.filter({ hasText: 'Garden plan' })
  const away = rows.filter({ hasText: /Studio (proofs|invoices)/ })
  const gatewayFilter = surface.getByLabel('Filter chats by gateway')
  const botFilter = surface.getByLabel('Filter chats by Bot')
  const search = surface.getByRole('searchbox', { name: 'Search all chats' })
  const heading = surface.locator('.page-heading button')
  const choose = async (name: string) => {
    await heading.click()
    await page.getByRole('menuitemradio', { name, exact: true }).click()
    await expect(heading).toContainText(name)
  }
  try {
    server.profiles = server.profiles.filter(p => ['default', 'jasper'].includes(p.name))
    studio.profiles = studio.profiles.filter(p => p.name === 'jasper')
    chats(server, ['Garden plan'])
    chats(studio, ['Studio proofs', 'Studio invoices'])
    photo(server, await picture(page, '#1685d0'))
    photo(studio, await picture(page, '#ce4535'))
    await page.reload(); await jasper(page)
    await installStudio(app, studio); await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    const opened = app.waitForEvent('window')
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    let remote = await opened
    await jasper(remote)
    const studioId = (await page.evaluate(() => window.hq.call('gatewayList', undefined))).gateways.find(g => g.name === 'Studio')!.id
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    // Count the picture requests this window makes for offered Sessions rows.
    await app.evaluate(({ ipcMain }) => {
      const handlers = (ipcMain as any)._invokeHandlers as Map<string, (...args: any[]) => unknown>
      const call = handlers.get('hq:call')!
      const asked: string[] = []
      ;(globalThis as any).sessionPortraits = asked
      handlers.set('hq:call', (event, key, payload) => {
        if (key === 'gatewayBrowse' && payload.action === 'portrait' && payload.ticket) asked.push(payload.id + '/' + payload.profile)
        return call(event, key, payload)
      })
    })
    const asked = () => app.evaluate(() => [...(globalThis as any).sessionPortraits as string[]])
    await page.bringToFront()
    await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
    await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Sessions', exact: true }).click()

    // One gateway chosen: only its own chats, and no second gateway selector.
    await expect(own).toHaveCount(1)
    await expect(away).toHaveCount(0)
    await expect(gatewayFilter).toHaveCount(0)
    await expect(heading).toContainText('This Mac')
    expect(await asked()).toEqual([])
    await expect(page.evaluate(() => window.hq.call('gatewaySessions', { action: 'list', pages: 1 }))).rejects.toThrow()
    await search.fill('Garden')

    // All Gateways: both, with each Bot's own photo and one request per Bot.
    await choose('All Gateways')
    await expect(own).toHaveCount(1)
    await expect(away).toHaveCount(2)
    await expect(search).toHaveValue('')
    await expect(gatewayFilter).toHaveValue('*')
    await expect(botFilter).toHaveValue('*')
    for (const title of ['Studio proofs', 'Studio invoices']) {
      await expect(away.filter({ hasText: title }).locator('img.face')).toBeVisible()
      expect(await corner(page, title)).toEqual(studioPhoto)
    }
    expect(await corner(page, 'Garden plan')).toEqual(local)
    expect(await asked()).toEqual([studioId + '/jasper'])

    // Leaving the view drops its filters, query and menu at once.
    await gatewayFilter.selectOption({ label: 'Studio' })
    await botFilter.selectOption({ label: 'Jasper · Studio' })
    await search.fill('proofs')
    await expect(rows).toHaveCount(1)
    await rows.press('Shift+F10')
    await expect(page.getByRole('menuitem', { name: 'Open chat' })).toBeVisible()
    await page.keyboard.press('Escape')
    await choose('This Mac')
    await expect(own).toHaveCount(1)
    await expect(away).toHaveCount(0)
    await expect(gatewayFilter).toHaveCount(0)
    await expect(search).toHaveValue('')
    await expect(page.getByRole('menu')).toHaveCount(0)
    await choose('All Gateways')
    await expect(away).toHaveCount(2)
    await expect(gatewayFilter).toHaveValue('*')
    await expect(botFilter).toHaveValue('*')
    await expect(search).toHaveValue('')

    // The project list covers every gateway in sections and says so; Chats returns combined.
    const list = surface.getByRole('group', { name: 'Session list' })
    await botFilter.selectOption({ label: 'Jasper · Studio' })
    await list.getByRole('button', { name: 'Projects' }).click()
    await expect(heading).toContainText('All Gateways')
    await expect(surface.getByRole('region', { name: 'Projects on Studio', exact: true })).toBeVisible()
    await list.getByRole('button', { name: 'Chats' }).click()
    await expect(heading).toContainText('All Gateways')
    await expect(botFilter.locator('option:checked')).toHaveText('Jasper · Studio')
    // Switching while Projects is open leaves nothing combined behind it.
    await list.getByRole('button', { name: 'Projects' }).click()
    await heading.click()
    await page.getByRole('menuitemradio', { name: 'This Mac', exact: true }).click()
    await list.getByRole('button', { name: 'Chats' }).click()
    await expect(own).toHaveCount(1)
    await expect(away).toHaveCount(0)
    await expect(gatewayFilter).toHaveCount(0)

    // A ticket reads only while its offer stands; a refresh or a closed page ends it.
    await choose('All Gateways')
    await expect(away).toHaveCount(2)
    const boundary = await page.evaluate(async studioId => {
      const read = (ticket: string, id = studioId, profile = 'jasper') => window.hq.call('gatewayBrowse',
        { action: 'portrait', view: 'sessions-boundary', id, profile, ticket }).then(r => r.portrait?.length ? 'photo' : 'none', () => 'refused')
      const offer = async () => (await window.hq.call('gatewaySessions', { action: 'list', pages: 1 }))!.rows.find(r => r.gateway === studioId)!
      const first = await offer()
      const current = await offer()
      const result = { stale: await read(first.ticket), current: await read(current.ticket),
        otherBot: await read(current.ticket, studioId, 'default'), otherGateway: await read(current.ticket, ''),
        payload: JSON.stringify(current), closed: '' }
      await window.hq.call('gatewaySessions', { action: 'close' })
      result.closed = await read(current.ticket)
      return result
    }, studioId)
    expect(boundary).toMatchObject({ stale: 'refused', current: 'photo', otherBot: 'refused', otherGateway: 'refused', closed: 'refused' })
    expect(boundary.payload).not.toMatch(/data:image|blob:|avatar/)

    // The docked list and the narrow rail follow the same choice.
    await choose('This Mac')
    await resize(520, 500)
    await expect(own).toHaveCount(1)
    await expect(away).toHaveCount(0)
    await page.locator('.rail-gateway').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    await expect(away).toHaveCount(2)
    await expect(heading).toContainText('All Gateways')
    await page.locator('.rail-gateway').click()
    await page.getByRole('menuitemradio', { name: 'This Mac', exact: true }).click()
    await expect(away).toHaveCount(0)
    await resize(1440, 910)

    // A closed gateway keeps its chats and photos to itself and stays closed.
    await choose('All Gateways')
    await expect(away).toHaveCount(2)
    await expect(away.first().locator('img.face')).toBeVisible()
    const before = (await asked()).length
    await remote.close()
    await expect.poll(() => app.windows().length).toBe(1)
    await surface.getByRole('button', { name: 'Refresh list' }).click()
    await expect(surface.getByText('Open and connect Studio to include their chats.')).toBeVisible()
    await expect(away).toHaveCount(0)
    await expect(own).toHaveCount(1)
    expect((await asked()).length).toBe(before)
    expect(app.windows()).toHaveLength(1)

    // Both views survive a restart. The app may reopen either gateway's window.
    const restart = async (session: typeof hq) => {
      const next = await session.relaunch()
      await installStudio(next.app, studio); await next.app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
      await next.page.evaluate(() => window.hq.call('gatewayUse', { id: '' }))
      await next.page.evaluate(id => window.hq.call('gatewayUse', { id }), studioId)
      await expect.poll(() => next.app.windows().length).toBe(2)
      const found = await Promise.all(next.app.windows().map(async p =>
        ({ p, id: (await p.evaluate(() => window.hq.call('gatewayTabs', {}))).id })))
      const mine = found.find(w => w.id === '')!.p, other = found.find(w => w.id === studioId)!.p
      // The fake remote only exists now, so sign in to it again.
      await mine.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio', stayInPicker: true }), base)
      await expect(other.locator('.bot-button[data-profile="jasper"]')).toBeVisible()
      await expect.poll(() => other.evaluate(() => window.hq.call('gatewayDirectory', { refresh: false })
        .then(groups => groups.find(g => g.name === 'Studio')?.state))).toBe('online')
      await mine.bringToFront()
      await mine.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
      await mine.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Sessions', exact: true }).click()
      return { next, mine, list: mine.locator('.sessions-surface') }
    }
    let after = await restart(hq)
    await expect(after.list.locator('.page-heading button')).toContainText('All Gateways')
    await expect(after.list.locator('.session-conversation').filter({ hasText: /Studio (proofs|invoices)/ })).toHaveCount(2)
    for (const row of ['Garden plan', 'Studio proofs'])
      await expect(after.list.locator('.session-conversation').filter({ hasText: row }).locator('img.face')).toBeVisible()
    await after.list.locator('.page-heading button').click()
    await after.mine.getByRole('menuitemradio', { name: 'This Mac', exact: true }).click()
    await expect(after.list.locator('.session-conversation').filter({ hasText: 'Studio' })).toHaveCount(0)
    after = await restart(after.next)
    await expect(after.list.locator('.session-conversation').filter({ hasText: 'Garden plan' })).toHaveCount(1)
    await expect(after.list.locator('.session-conversation').filter({ hasText: 'Studio' })).toHaveCount(0)
    await expect(after.list.getByLabel('Filter chats by gateway')).toHaveCount(0)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})