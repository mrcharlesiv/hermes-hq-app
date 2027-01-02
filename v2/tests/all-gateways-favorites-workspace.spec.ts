import { test, expect, jasper } from './support/fixture'
import { allGateways, archive, capture } from './support/allGatewayPages'
import type { Page } from '@playwright/test'

test.skip(process.platform !== 'darwin', 'All Gateways work pages are a desktop Mac stage.')
test.use({ visualReferences: true, visualScale: 2 })

async function openFavorites(page: Page) {
  await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
  await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Favorites', exact: true }).click()
  return page.getByRole('main', { name: 'Favorites', exact: true })
}
// The page's own gallery, on a page that shows one gateway.
async function add(page: Page, kind: string) {
  await page.getByRole('button', { name: 'Add action' }).click()
  await page.getByRole('dialog', { name: 'Add to Favorites' }).getByRole('button', { name: kind, exact: true }).click()
  await page.getByRole('button', { name: 'Save action' }).click()
}
const names = (page: Page) => page.evaluate(() => window.hqFavoritesList!()!.items.map(item => item.name))

test('All Gateways Favorites lists each gateway’s own board and never mixes them', async ({ hq: { app, page, resize } }) => {
  test.setTimeout(180000)
  const peer = await archive(app, page)
  try {
    await jasper(page)
    await resize(1440, 900)
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    // Archive's own board, made in its own window.
    await openFavorites(peer.remote)
    await add(peer.remote, 'Open Bot Chat')
    const panel = await openFavorites(page)
    await add(page, 'New Chat')
    await expect(panel.getByRole('article', { name: 'New Chat' })).toBeVisible()
    await expect(panel.getByRole('region')).toHaveCount(0)
    await capture(page, 'favorites-one-gateway')

    await allGateways(page, true)
    const other = panel.getByRole('region', { name: 'Favorites on Archive', exact: true })
    await expect(other.getByRole('button', { name: /Open Bot Chat/ })).toBeVisible()
    await expect(panel.getByRole('heading', { name: 'This Mac', exact: true })).toBeVisible()
    await capture(page, 'favorites-all-gateways')

    // Adding names no gateway beforehand, and the chosen one stays visible.
    await panel.getByRole('button', { name: 'Add action' }).click()
    const dialog = page.getByRole('dialog', { name: 'Add to Favorites' })
    await expect(dialog.getByLabel('Gateway', { exact: true })).toHaveValue('')
    await expect(dialog.getByRole('button', { name: 'Continue' })).toBeDisabled()
    await capture(page, 'favorites-add-gateway')
    await dialog.getByLabel('Gateway', { exact: true }).selectOption({ label: 'This Mac' })
    await dialog.getByRole('button', { name: 'Continue' }).click()
    await expect(dialog).toContainText('Gateway · This Mac')
    await dialog.getByRole('button', { name: 'Change', exact: true }).click()
    await expect(dialog.getByLabel('Gateway', { exact: true })).toHaveValue('')
    await dialog.getByRole('button', { name: 'Cancel' }).click()

    // Opening another gateway's favorite runs nothing and copies nothing.
    await other.getByRole('button', { name: /Open Bot Chat/ }).click()
    await expect(peer.remote.getByRole('article', { name: 'Open Bot Chat' })).toBeVisible()
    expect(await names(page)).toEqual(['New Chat'])
    expect(await names(peer.remote)).toEqual(['Open Bot Chat'])

    // Saved without a gateway, and Archive has a Bot with the same handle: ask.
    await allGateways(page, false)
    await page.evaluate(() => {
      const settings = JSON.parse(localStorage.getItem('hq.settings')!)
      for (const tile of settings.quickBoard.tiles) delete tile.gatewayId
      localStorage.setItem('hq.settings', JSON.stringify(settings))
    })
    await page.reload()
    await jasper(page)
    await openFavorites(page)
    await allGateways(page, true)
    await expect(other.getByRole('button', { name: /Open Bot Chat/ })).toBeVisible()
    await panel.getByRole('article', { name: 'New Chat' }).getByRole('button', { name: 'New Chat', exact: true }).click()
    const ask = page.getByRole('dialog', { name: 'New Chat' })
    await expect(ask).toContainText('saved without a gateway')
    await expect(ask.getByLabel('Gateway', { exact: true })).toHaveValue('')
    await capture(page, 'favorites-ask-gateway')
    await ask.getByRole('button', { name: 'Cancel' }).click()

    await peer.remote.close()
    await panel.getByRole('button', { name: 'Refresh cards' }).click()
    await allGateways(page, false)
    await allGateways(page, true)
    await expect(other.getByRole('status')).toContainText('Window closed')
    await expect(other.getByRole('button', { name: /Open Bot Chat/ })).toHaveCount(0)
    await capture(page, 'favorites-one-offline')
    await allGateways(page, false)
    await expect(panel.getByRole('region')).toHaveCount(0)
  } finally { peer.close() }
})
