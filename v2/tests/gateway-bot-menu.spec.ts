import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test.skip(process.platform === 'linux', 'All Gateways Together belongs to the Mac and Windows apps')

test('another gateway’s Bot is pinned, filed, marked, muted and hidden from the shared list', async ({
  hq: { app, page, resize },
}, info) => {
  test.setTimeout(130000)
  const studio = new Fixture()
  const file = (name: string, section: string) => {
    const row = studio.profiles.find((p) => p.name === name)!
    row.ui_meta = { ...row.ui_meta, 'hermes-bots': { ...row.ui_meta?.['hermes-bots'], sectionId: section.toLowerCase(), sectionName: section, hidden: false, pinned: false } }
  }
  file('milo', 'Garden')
  file('atlas', 'Workshop')
  try {
    await installStudio(app, studio)
    await app.evaluate(() => Object.assign(globalThis, { studioAttempts: 1 }))
    await resize(1360, 900)
    await jasper(page)
    await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find((w) => w !== page)!
    await jasper(remote)
    await remote.locator('#composer').fill('Keep this draft')
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.bringToFront()
    const list = page.locator('.side-scroll')
    const group = list.getByRole('region', { name: 'Studio Bots' })
    const milo = list.getByRole('button', { name: /^Milo, Studio/ })
    const choose = async (...path: string[]) => {
      await milo.first().click({ button: 'right' })
      for (const [i, name] of path.entries()) {
        const item = page.getByRole(i ? 'menuitemradio' : 'menuitem', { name, exact: true })
        await item.press(i < path.length - 1 ? 'ArrowRight' : 'Enter')
      }
    }

    // The Studio sections, as its own list shows them.
    const garden = group.getByRole('button', { name: 'Garden', exact: true })
    await expect(garden).toBeVisible()
    await expect(group.getByRole('button', { name: 'Workshop', exact: true })).toBeVisible()
    await page.screenshot({ path: info.outputPath('sections.png'), scale: 'css' })
    await garden.click()
    await expect(milo).toHaveCount(0)
    await garden.click()

    await choose('Move to section', 'Workshop')
    await expect(garden).toHaveCount(0)
    await expect(milo).toBeVisible()

    await choose('Mark as unread')
    await expect(milo).toHaveAccessibleName(/1 unread/)
    await choose('Mark as read')
    await expect(milo).not.toHaveAccessibleName(/unread/)

    await choose('Pin Bot')
    await expect(list.locator('.pin-grid').getByRole('button', { name: /^Milo, Studio/ })).toBeVisible()
    await choose('Unpin Bot')
    await expect(group.getByRole('button', { name: /^Milo, Studio/ })).toBeVisible()

    await milo.click({ button: 'right' })
    await page.screenshot({ path: info.outputPath('menu.png'), scale: 'css' })
    await page.getByRole('menuitem', { name: 'Mute Bot', exact: true }).press('ArrowRight')
    await page.getByText('Until I unmute', { exact: true }).click()
    await milo.click({ button: 'right' })
    await expect(page.getByRole('menuitem', { name: 'Unmute', exact: true })).toBeVisible()
    await page.keyboard.press('Escape')

    await choose('Hide from Bots')
    await expect(group.getByRole('button', { name: /^Milo/ })).toHaveCount(0)
    await list.getByRole('button', { name: /^Hidden Bots/ }).click()
    await choose('Unhide')
    await expect(group.getByRole('button', { name: /^Milo, Studio/ })).toBeVisible()

    // None of that touched the chat open in the Studio window.
    await expect(remote.locator('.chat-title')).toContainText('Jasper')
    await expect(remote.locator('#composer')).toHaveValue('Keep this draft')

    await choose('New chat')
    await expect(remote.locator('.chat-title')).not.toContainText('Jasper')

    // Without its window the Studio window opens first, then carries the choice out.
    await remote.close()
    await expect.poll(() => app.windows().length).toBe(1)
    await page.bringToFront()
    await page.evaluate(() => window.dispatchEvent(new Event('focus')))
    await expect(group.getByRole('button', { name: /^Milo, Studio/ })).toBeVisible()
    await expect(group.getByRole('button', { name: 'Workshop', exact: true })).toBeVisible()
    await choose('Pin Bot')
    await expect.poll(() => app.windows().length).toBe(2)
    await expect(list.locator('.pin-grid').getByRole('button', { name: /^Milo, Studio/ })).toBeVisible()

    // Only a Bot that gateway lists can be asked for anything.
    await expect(
      page.evaluate(async () => {
        const { gateways, id } = await window.hq.call('gatewayTabs', {})
        const other = gateways.find((g) => g.id !== id)!.id
        return window.hq.call('gatewayBot', { id: other, profile: 'nobody', command: { kind: 'hide', hidden: true } })
      }),
    ).rejects.toThrow(/available Bot/)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
