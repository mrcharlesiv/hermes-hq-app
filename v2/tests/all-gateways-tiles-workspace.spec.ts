import { test, expect, jasper, type Fixture } from './support/fixture'
import { allGateways, archive, capture } from './support/allGatewayPages'
import type { Page } from '@playwright/test'

test.skip(process.platform !== 'darwin', 'All Gateways work pages are a desktop Mac stage.')
test.use({ visualReferences: true, visualScale: 2 })

const syncKey = 'hermes-hq-sync.pins'
const tile = (profile: string, kind: string, value: string, title: string, page?: string) => ({
  profile, kind, value, title, id: profile + '\u001f' + value, label: value.split('/').pop(), sessionId: profile + '-main',
  sessionTitle: 'Bot Chat', pinnedAt: 1, ...(page && { page }) })
const board = (server: Fixture, pins: object[]) => {
  server.profiles[0].ui_meta[syncKey] = { v: 1, at: 42, data: { pins, pages: [{ id: 'main', name: 'Main' }, { id: 'studio', name: 'Studio' }] } }
}
async function openTiles(page: Page) {
  await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
  await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Tiles', exact: true }).click()
  return page.locator('.tiles-workspace')
}
const saved = (server: Fixture) => server.calls.filter(call => call.method === 'profiles.configure').length

// The real WorkPage, IPC and owner windows. Only the fictional gateway's HTTPS
// service and the destination of its WebSocket dial are fake. No tile file exists:
// nothing in this view may read, approve or render one.
test('All Gateways Tiles lists each gateway’s tiles apart and leaves every tile with its own gateway', async ({ hq: { app, page, server, resize } }) => {
  test.setTimeout(150000)
  const agenda = '/Studio/Dashboards/agenda.html'
  board(server, [tile('jasper', 'file', agenda, 'Agenda'), tile('atlas', 'link', 'https://example.invalid/status', 'Build status')])
  // The same Bot, tile id and name as This Mac's, plus two of its own.
  const peer = await archive(app, page, fixture => board(fixture, [tile('jasper', 'file', agenda, 'Agenda'),
    tile('atlas', 'link', 'https://example.invalid/archive?token=fictional', 'Archive status', 'studio'),
    tile('jasper', 'image', '/Archive/Samples/sample-photo.png', '')]))
  try {
    // Every tile list, change, file preview, version and snapshot any window asks main for.
    // (The ordinary page's own "tileWork" status of Bot requests is not a tile read.)
    await app.evaluate(({ ipcMain }) => {
      const handlers = (ipcMain as any)._invokeHandlers as Map<string, (...args: any[]) => unknown>
      const call = handlers.get('hq:call')!
      const asked: string[] = (globalThis as any).tileCalls = []
      handlers.set('hq:call', (event, key, payload) => {
        if (/^(tiles|tilePreview|tileVersions|tileSnapshot|tileWindow|pageVersions|remotePreview|preview)$/.test(key)) asked.push(key === 'tiles' ? 'tiles:' + payload?.action : key)
        return call(event, key, payload)
      })
    })
    const asked = async () => [...new Set(await app.evaluate(() => (globalThis as any).tileCalls as string[]))]
    await jasper(page)
    await resize(1440, 900)
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    const tiles = await openTiles(page)
    const heading = page.locator('.work-header .page-heading')
    const own = tiles.locator('article')
    const reads = () => peer.fixture.calls.filter(call => call.method === 'profiles.list').length
    // One gateway: the page as it always was.
    await expect(own).toHaveCount(2)
    await expect(heading).toContainText('This Mac')
    await expect(tiles.locator('.gateway-tiles, .gateway-tiles-own')).toHaveCount(0)
    await expect(tiles.getByRole('textbox', { name: 'Describe a new tile' })).toBeVisible()
    await capture(page, 'tiles-one-gateway')
    // Taking part in All Gateways is not yet a window showing All Gateways.
    await allGateways(page, false)
    await expect(tiles.locator('.gateway-tiles')).toHaveCount(0)
    expect(await page.evaluate(() => window.hq.call('combinedTiles', { action: 'sources' }))).toEqual({ sources: [] })

    await allGateways(page, true)
    await expect(heading).toContainText('All Gateways')
    await expect(tiles.locator('.gateway-tiles-own')).toHaveText('This Mac')
    const remote = tiles.getByRole('region', { name: 'Tiles on Archive', exact: true })
    const cards = remote.locator('.row')
    await expect(cards).toHaveCount(3)
    await expect(own).toHaveCount(2)
    // The same Bot, tile id and name on both gateways stay two tiles.
    await expect(own.filter({ hasText: 'Agenda' })).toHaveCount(1)
    await expect(cards.nth(0)).toContainText('Agenda')
    await expect(cards.nth(0)).toContainText('Page · Jasper · Main')
    await expect(cards.nth(1)).toContainText('Archive status')
    await expect(cards.nth(1)).toContainText('Web link · Atlas · Studio')
    await expect(cards.nth(2)).toContainText('Sample Photo')
    await expect(cards.nth(2)).toContainText('Image · Jasper · Main')
    // A card is a name: no address, file path, frame or picture of another gateway's tile.
    await expect(remote.locator('iframe, img, webview, a[href]')).toHaveCount(0)
    const text = await remote.innerText()
    for (const secret of ['example.invalid', 'fictional', '/Studio/', '/Archive/', '.html', '.png']) expect(text).not.toContain(secret)
    await capture(page, 'tiles-all-gateways')

    // Search covers every gateway.
    await tiles.getByRole('button', { name: 'Search all tiles' }).click()
    const search = tiles.getByRole('searchbox', { name: 'Search all tiles' })
    await search.fill('archive status')
    await expect(own).toHaveCount(0)
    await expect(cards).toHaveCount(1)
    await search.fill('agenda')
    await expect(own).toHaveCount(1)
    await expect(cards).toHaveCount(1)
    await search.fill('no such tile')
    await expect(tiles.getByText('No matching tiles', { exact: true })).toBeVisible()
    await expect(tiles.getByText('No tiles', { exact: true })).toHaveCount(0)
    await search.press('Escape')
    await expect(cards).toHaveCount(3)

    // A new tile has no silent destination.
    await tiles.getByRole('button', { name: 'Add Tile' }).click()
    await expect(page.getByRole('menuitem', { name: 'This Mac', exact: true })).toBeVisible()
    await expect(page.getByRole('menuitem', { name: /^Archive/ })).toContainText('Opens its window')
    await capture(page, 'tiles-all-gateways-add-menu')
    await page.getByRole('menuitem', { name: 'This Mac', exact: true }).click()
    await expect(page.getByRole('dialog')).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(page.getByRole('dialog')).toHaveCount(0)
    // Archive makes its tiles in its own window.
    await expect(peer.remote.locator('.tiles-workspace')).toHaveCount(0)
    await tiles.getByRole('button', { name: 'Add Tile' }).click()
    await page.getByRole('menuitem', { name: /^Archive/ }).click()
    await expect(peer.remote.locator('.tiles-workspace article')).toHaveCount(2)
    await expect(peer.remote.getByRole('dialog')).toHaveCount(0)

    // Opening Archive's file tile goes to Archive, which has not approved its preview: nothing is read.
    await remote.getByRole('button', { name: 'Open Agenda · Archive in its gateway window' }).click()
    await expect(peer.remote.locator('.toast')).toContainText('Enable the preview in Tiles to view this file.')
    await expect(page.getByRole('dialog')).toHaveCount(0)
    // Displaying, searching and opening asked main only to list. No preview, approval, version or change.
    expect(await asked()).toEqual(['tiles:list'])
    expect([saved(server), saved(peer.fixture)]).toEqual([0, 0])

    // A change on this window's own board reaches only this gateway.
    await tiles.getByRole('button', { name: 'Options for Build status' }).click()
    await page.getByRole('menuitem', { name: 'Remove tile' }).click()
    await page.getByRole('button', { name: 'Remove tile' }).click()
    await expect(own).toHaveCount(1)
    await expect(cards).toHaveCount(3)
    expect([saved(server), saved(peer.fixture)]).toEqual([1, 0])
    expect(peer.fixture.profiles[0].ui_meta[syncKey].data.pins).toHaveLength(3)
    expect(await asked()).toEqual(['tiles:list', 'tiles:unpin'])

    // Offline: one status row and none of its old cards; this gateway's board stays usable.
    peer.fixture.offline = true
    for (const socket of peer.fixture.gateway.clients) socket.terminate()
    await expect(remote.getByRole('status')).toContainText('Offline', { timeout: 20000 })
    await expect(cards.filter({ hasText: /Agenda|Archive status|Sample/ })).toHaveCount(0)
    await expect(own).toHaveCount(1)
    await tiles.getByRole('button', { name: 'Add Tile' }).click()
    await expect(page.getByRole('menuitem', { name: 'This Mac', exact: true })).toBeVisible()
    await expect(page.getByRole('menuitem', { name: /^Archive/ })).toHaveCount(0)
    await page.keyboard.press('Escape')
    await capture(page, 'tiles-all-gateways-one-offline')
    expect(await tiles.evaluate(element => element.scrollWidth - element.clientWidth)).toBe(0)

    // A closed window is not a background permission: nothing is dialled for the list.
    // (The pin list rides on the gateway's profile list, which its own window also asks for while it is open.)
    await peer.remote.close()
    await expect(remote.getByRole('status')).toContainText('Window closed', { timeout: 5000 })
    const closedReads = reads()
    await tiles.getByRole('button', { name: 'Refresh tiles' }).click()
    await expect(remote.getByRole('button', { name: 'Open window' })).toBeVisible()
    expect(reads()).toBe(closedReads)
    await capture(page, 'tiles-all-gateways-window-closed')
    // Made-up tickets, tokens and changes are nothing.
    for (const request of [{ action: 'open', ticket: 'jasper\u001f' + agenda }, { action: 'open', ticket: crypto.randomUUID() },
      { action: 'read', token: '' }, { action: 'add', token: 'Archive' }, { action: 'unpin', id: 'jasper\u001f' + agenda }, { action: 'preview', ticket: 'x' }])
      await expect(page.evaluate(request => window.hq.call('combinedTiles', request as never), request)).rejects.toThrow(/Refresh and try again/)

    // Back to one gateway: exactly the ordinary Tiles page.
    await allGateways(page, false)
    await expect(tiles.locator('.gateway-tiles, .gateway-tiles-own')).toHaveCount(0)
    await expect(heading).toContainText('This Mac')
    await expect(own).toHaveCount(1)
    await tiles.getByRole('button', { name: 'Add Tile' }).click()
    await expect(page.getByRole('dialog')).toBeVisible()
    await expect(page.getByRole('menu')).toHaveCount(0)
    expect(server.errors).toEqual([])
  } finally { peer.close() }
})
