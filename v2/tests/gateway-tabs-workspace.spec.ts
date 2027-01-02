import { here } from './support/platform'
import type { Page } from '@playwright/test'
import { AxeBuilder } from '@axe-core/playwright'
import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test.skip(process.platform === 'linux', 'Combined tabs belong to the Mac and Windows apps')
test.use({ withWorkspace: true })

const bar = (page: Page) => page.getByRole('tablist', { name: 'Open chats' })
const tabs = (page: Page) => bar(page).getByRole('tab')
const tab = (page: Page, name: string) => bar(page).getByRole('tab', { name, exact: true })
const snapshot = (page: Page) => page.evaluate(() => window.hq.call('gatewayTabs', {}))

async function openGateways(page: Page) {
  await page.locator('.place-bar').getByRole('button', { name: 'More' }).click()
  await page
    .getByRole('group', { name: 'More destinations' })
    .getByRole('button', { name: 'Gateways', exact: true })
    .click()
  await expect(page.getByRole('dialog', { name: 'Gateways' })).toBeVisible()
  return page.getByRole('switch', { name: 'All Gateways Together' })
}

test('a second gateway enables the page switcher without moving the title', async ({ hq: { app, page } }) => {
  const studio = new Fixture()
  try {
    await installStudio(app, studio)
    await app.evaluate(() => {
      ;(globalThis as typeof globalThis & { studioAttempts: number }).studioAttempts = 1
    })
    await jasper(page)
    const heading = page.locator('.side-top .page-heading')
    const title = heading.getByRole('heading', { name: 'Bots' })
    const name = heading.getByText(here('This Mac'), { exact: true })
    await expect(name).toBeVisible()
    await expect(heading.locator('button, svg')).toHaveCount(0)
    const before = await title.boundingBox()
    const subtitle = await name.boundingBox()
    await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find((w) => w !== page)!
    await jasper(remote)
    await expect(remote.getByRole('button', { name: 'Gateways, Studio', exact: true })).toBeVisible()
    await expect(heading.locator('button svg')).toBeVisible()
    expect(await title.boundingBox()).toEqual(before)
    // “This computer” is longer than “This Mac” and shortens to make room for the arrow.
    const { width: _width, ...place } = subtitle!
    expect(await name.boundingBox()).toMatchObject(process.platform === 'win32' ? place : subtitle!)
    // Both servers expose the same Bot IDs. A pin belongs to this gateway.
    const usage = (p: Page) => p.locator('.place-bar [data-place="usage"]')
    await remote.locator('.place-bar').getByRole('button', { name: 'More' }).click()
    await remote.locator('#workspace-more').getByRole('button', { name: 'Pin Token Usage', exact: true }).click()
    await remote.keyboard.press('Escape')
    await expect(usage(remote)).toBeVisible()
    await remote.reload()
    await expect(usage(remote)).toBeVisible()
    await expect(usage(page)).toHaveCount(0)
    await page.bringToFront()
    await page.locator('.place-bar').getByRole('button', { name: 'More' }).press('Enter')
    await page
      .getByRole('group', { name: 'More destinations' })
      // Tasks intentionally owns a Task sources menu; exercise the ordinary
      // gateway switcher on Jobs and leave Tasks' local scope to its own test.
      .getByRole('button', { name: 'Jobs', exact: true })
      .press('Enter')
    const switcher = page.locator('.work-header').getByRole('button', { name: here('Gateways, This Mac') })
    await switcher.press('Enter')
    await expect(page.getByRole('menuitemradio', { name: 'Local Hermes' })).toBeChecked()
    await expect(page.getByRole('menuitemradio', { name: 'Studio' })).not.toBeChecked()
    await page.keyboard.press('Escape')
    await expect(switcher).toBeFocused()
    await switcher.press('Enter')
    await page.getByRole('menuitem', { name: 'Manage gateways' }).press('Enter')
    await expect(page.getByRole('dialog', { name: 'Gateways', exact: true })).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(switcher).toBeFocused()
    const { id } = await snapshot(remote)
    await remote.close()
    await expect.poll(() => app.windows().length).toBe(1)
    await page.evaluate((id) => window.hq.call('gatewayRemove', { id }), id)
    await expect(switcher).toHaveCount(0)
    await expect(page.locator('.work-header .page-heading > span')).toHaveText(here('This Mac'))
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

test('Escape during the initial Cloud lookup returns to the gateway switcher in one press', async ({
  hq: { app, page },
}) => {
  await jasper(page)
  const draft = page.locator('#composer')
  await draft.fill('Keep the blue cover')
  const footer = page.locator('.side-footer').getByRole('button', { name: /^Switch gateway/ })
  await footer.press('Enter')
  const cloud = page.getByRole('menuitem', { name: 'Hermes Cloud' })
  await expect(cloud).toBeVisible()

  // Hold the first read until cancellation, independent of the host's sign-in state and IPC timing.
  const win = await app.browserWindow(page)
  const lookup = await win.evaluateHandle(({ webContents }) => {
    let finish: (() => void) | undefined
    const state = { cancelled: 0 }
    webContents.ipc.handle('hq:call', (_event: unknown, method: string) => {
      if (method === 'gatewayList') return { active: '', gateways: [] }
      if (method === 'gatewayBackground') return false
      if (method === 'cloud') return new Promise<void>((resolve) => {
        finish = resolve
      })
      if (method === 'gatewayCancel' && finish) {
        state.cancelled++
        finish()
      }
    })
    return state
  })
  await cloud.press('Enter')
  const dialog = page.getByRole('dialog', { name: 'Hermes Cloud' })
  await expect(dialog.getByRole('status')).toHaveText('Checking Hermes Cloud…')
  await page.keyboard.press('Escape')
  await expect(dialog).toBeHidden()
  await expect(footer).toBeFocused()
  await expect(draft).toHaveValue('Keep the blue cover')
  await expect.poll(() => lookup.evaluate((s) => s.cancelled)).toBe(1)
  await lookup.dispose()
  await win.dispose()
})

test('Mac gateway menu switches windows, adds and manages without disturbing either draft', async ({
  hq: { app, page, resize, server },
}, info) => {
  const studio = new Fixture()
  try {
    await installStudio(app, studio)
    await app.evaluate(() => {
      Object.assign(globalThis, { studioAttempts: 1 })
    })
    await jasper(page)
    const draft = page.locator('#composer')
    const footer = page
      .locator('.side-footer')
      .getByRole('button', { name: here('Switch gateway, This Mac Connected'), exact: true })
    const menu = page.getByRole('menu')
    await footer.press('Enter')
    await expect(menu.getByRole('menuitemradio', { name: 'Local Hermes' })).toBeChecked()
    await menu.getByRole('menuitem', { name: 'Add gateway' }).press('Enter')
    await expect(page.getByLabel('Gateway address')).toBeFocused()
    await page.keyboard.press('Escape')
    await expect(footer).toBeFocused()

    await draft.fill('Local draft')
    await footer.press('Enter')
    await menu.getByRole('menuitem', { name: 'Hermes Cloud' }).press('Enter')
    const cloud = page.getByRole('dialog', { name: 'Hermes Cloud', exact: true })
    await expect(cloud.getByRole('button', { name: 'Sign in with Nous' })).toBeEnabled()
    await page.keyboard.press('Escape')
    await expect(footer).toBeFocused()
    await expect(draft).toHaveValue('Local draft')

    const opened = app.waitForEvent('window')
    await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    const remote = await opened
    await jasper(remote)
    await remote.locator('#composer').fill('Studio draft')
    // macOS may defer keyboard focus on a locked screen. Prove that the exact window is shown.
    const localWindow = await app.browserWindow(page)
    await localWindow.evaluate((win) => win.hide())
    await remote.getByRole('button', { name: 'Gateways, Studio', exact: true }).click()
    await expect(remote.getByRole('menuitemradio', { name: 'Studio' })).toBeChecked()
    await remote.getByRole('menuitemradio', { name: /Local Hermes/ }).click()
    await expect.poll(() => localWindow.evaluate((win) => win.isVisible())).toBe(true)
    await localWindow.dispose()
    const studioWindow = await app.browserWindow(remote)
    await studioWindow.evaluate((win) => win.hide())
    await expect(draft).toHaveValue('Local draft')
    await expect(page.getByRole('dialog')).toHaveCount(0)

    const more = page.locator('.place-bar').getByRole('button', { name: 'More' })
    await more.press('Enter')
    await page
      .getByRole('group', { name: 'More destinations' })
      .getByRole('button', {
        name: here('Gateways, This Mac'),
      })
      .press('Enter')
    await expect(menu.getByRole('menuitemradio', { name: /Studio/ })).toBeInViewport()
    await page.keyboard.press('Escape')
    await expect(more).toBeFocused()

    for (const [width, height] of [
      [1440, 900],
      [520, 500],
    ]) {
      await resize(width, height)
      const trigger =
        width === 520
          ? page
              .getByRole('navigation', { name: 'Workspace' })
              .getByRole('button', { name: /^Switch gateway/ })
          : footer
      for (const colorScheme of ['light', 'dark'] as const) {
        await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
        await trigger.click()
        await expect(menu.getByRole('menuitemradio', { name: 'Local Hermes' })).toBeChecked()
        await expect(menu.getByRole('menuitem', { name: 'Manage gateways' })).toBeInViewport({ ratio: 1 })
        await page.screenshot({
          path: info.outputPath('gateway-menu-' + width + '-' + colorScheme + '.png'),
          scale: 'css',
        })
        await page.keyboard.press('Escape')
        await expect(trigger).toBeFocused()
      }
    }

    const rail = page.getByRole('navigation', { name: 'Workspace' })
    const compact = rail.getByRole('button', { name: /^Switch gateway/ })
    await compact.press('Enter')
    await menu.getByRole('menuitem', { name: 'Manage gateways' }).press('Enter')
    const directory = page.getByRole('dialog', { name: 'Gateways', exact: true })
    await directory.getByRole('button', { name: 'Rename Studio' }).click()
    const rename = page.getByRole('dialog', { name: 'Rename gateway' })
    await rename.getByLabel(here('Gateway name on this Mac')).fill('Local Hermes')
    await rename.getByRole('button', { name: 'Save name', exact: true }).click()
    await expect(directory.getByRole('button', { name: 'Rename Local Hermes' })).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(compact).toBeFocused()
    const cdp = await page.context().newCDPSession(page)
    await cdp.send('Emulation.setEmulatedMedia', {
      features: [
        { name: 'prefers-color-scheme', value: 'dark' },
        { name: 'prefers-contrast', value: 'more' },
        { name: 'prefers-reduced-transparency', value: 'reduce' },
        { name: 'prefers-reduced-motion', value: 'reduce' },
      ],
    })
    await page.addStyleTag({ content: ':root { --type-control: 17px; --type-caption: 15px }' })
    await expect(page.locator('html')).toHaveAttribute('data-contrast', 'high')
    await compact.press('Enter')
    await expect(menu.getByRole('menuitemradio', { name: new RegExp(here('On this Mac')) })).toBeChecked()
    const other = menu.getByRole('menuitemradio', { name: /studio.example.invalid/ })
    await expect(other).toBeInViewport({ ratio: 1 })
    await expect(other).not.toBeChecked()
    await page.keyboard.press('ArrowDown')
    await expect(menu.getByRole('menuitemradio', { name: /On this Mac/ })).toBeFocused()
    await page.keyboard.press('ArrowDown')
    await expect(other).toBeFocused()
    expect(await menu.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true)
    await page.screenshot({ path: info.outputPath('gateway-menu-duplicates.png'), scale: 'css' })
    const scan = await new AxeBuilder({ page }).include('.menu').setLegacyMode().analyze()
    expect(scan.violations.filter((issue) => ['critical', 'serious'].includes(issue.impact || ''))).toEqual(
      [],
    )
    await other.press('Enter')
    await expect.poll(() => studioWindow.evaluate((win) => win.isVisible())).toBe(true)
    await studioWindow.dispose()
    expect(app.windows()).toHaveLength(2)
    await expect(remote.locator('#composer')).toHaveValue('Studio draft')
    await expect(draft).toHaveValue('Local draft')
    await cdp.detach()
    expect([...server.calls, ...studio.calls].filter((c) => c.method === 'prompt.submit')).toHaveLength(0)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

test('All Gateways Together keeps each window’s tabs, navigation and drafts to itself', async ({
  hq: { app, page, server, resize },
}, info) => {
  test.setTimeout(130000)
  const studio = new Fixture()
  const sid = 'jasper-studio-proof'
  studio.threads.set(sid, [{ role: 'assistant', text: 'Check the proof.', row_id: 1 }])
  studio.titles.set(sid, 'Studio proofs')
  try {
    await installStudio(app, studio)
    await app.evaluate(() => {
      ;(globalThis as typeof globalThis & { studioAttempts: number }).studioAttempts = 1
    })
    await resize(1360, 840)
    await jasper(page)
    await page.locator('#composer').fill('For Local Hermes only')
    const localOrder = await tabs(page).allTextContents()
    await expect(await openGateways(page)).toHaveCount(0)
    await page.keyboard.press('Escape')
    await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find((w) => w !== page)!
    await jasper(remote)
    await remote.locator('#composer').fill('For Studio only')
    const remoteOrder = await tabs(remote).allTextContents()
    const { id } = await snapshot(remote)
    expect(id).toBeTruthy()
    const owner = await app.browserWindow(remote)
    await owner.evaluate((win) => win.setSize(520, 500))
    const together = await openGateways(remote)
    await expect(together).toBeEnabled()
    await expect(together).not.toBeChecked()
    await together.press('Space')
    await expect(together).toBeChecked()
    for (const colorScheme of ['light', 'dark'] as const) {
      await remote.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
      await expect(together).toBeInViewport()
      expect(
        await remote
          .locator('.gateways-dialog .dialog-body')
          .evaluate((el) => el.scrollWidth <= el.clientWidth),
      ).toBe(true)
      await remote.screenshot({
        path: info.outputPath('combined-tabs-' + colorScheme + '.png'),
        scale: 'css',
      })
    }
    await remote.keyboard.press('Escape')
    await expect(remote.getByRole('dialog', { name: 'Gateways' })).toBeHidden()
    await owner.evaluate((win) => win.setSize(1360, 840))
    await owner.dispose()

    await expect(remote.getByRole('region', { name: 'Local Hermes Bots' })).toHaveCount(0)
    // Sharing adds neither another gateway's Bots nor its tabs. Both gateways
    // use the same profile identifier. The book kept for each window starts
    // with what that window has open.
    await expect(tabs(page)).toHaveText(['Jasper'])
    await expect(tabs(remote)).toHaveText(['Jasper'])
    await tab(remote, 'Jasper').press('Shift+F10')
    await remote.getByRole('menuitem', { name: 'Pin tab', exact: true }).press('Enter')
    await expect(tab(remote, 'Jasper')).toHaveAccessibleDescription(/Pinned/)
    await expect(tab(page, 'Jasper')).not.toHaveAccessibleDescription(/Pinned/)

    await remote.locator('.place-bar').getByRole('button', { name: 'Jobs', exact: true }).click()
    await expect(remote.getByRole('main', { name: 'Jobs' })).toBeVisible()
    await expect.poll(async () => (await snapshot(remote)).history.at(-1)?.page).toBe('jobs')
    expect((await snapshot(page)).history.some((e) => e.page || e.gateway)).toBe(false)
    await remote.getByRole('button', { name: 'Go back', exact: true }).click()
    await expect(remote.locator('#composer')).toHaveValue('For Studio only')
    await expect(page.locator('#composer')).toHaveValue('For Local Hermes only')
    await remote.getByRole('button', { name: 'Go forward', exact: true }).click()
    await expect(remote.getByRole('main', { name: 'Jobs' })).toBeVisible()
    await tab(remote, 'Jasper').click()
    await expect(remote.locator('#composer')).toHaveValue('For Studio only')
    expect(JSON.stringify(await snapshot(remote))).not.toMatch(/For Studio only|For Local Hermes only/)

    const active = await openGateways(remote)
    await expect(active).toBeChecked()
    await active.press('Space')
    await expect(active).not.toBeChecked()
    await remote.keyboard.press('Escape')
    await expect(tabs(page)).toHaveText(localOrder)
    await expect(tabs(remote)).toHaveText(remoteOrder)
    await expect(tab(page, 'Jasper')).not.toHaveAccessibleDescription(/Pinned/)
    await expect(page.locator('#composer')).toHaveValue('For Local Hermes only')
    await expect(remote.locator('#composer')).toHaveValue('For Studio only')

    const again = await openGateways(remote)
    await again.press('Space')
    await expect(again).toBeChecked()
    await remote.keyboard.press('Escape')
    await expect(tab(remote, 'Jasper')).toHaveAccessibleDescription(/Pinned/)
    await expect(tab(page, 'Jasper')).not.toHaveAccessibleDescription(/Pinned/)
    await page.evaluate((id) => window.hq.call('gatewayRename', { id, name: 'Printing' }), id)
    await expect.poll(async () => (await snapshot(page)).gateways.find((g) => g.id === id)?.name).toBe('Printing')

    await remote.locator('.chat-tabs-all').click()
    await remote.locator('.other-sessions').getByRole('button', { name: /^Studio proofs/ }).click()
    await expect(tab(remote, 'Studio proofs')).toBeVisible()
    await expect(tab(page, 'Studio proofs')).toHaveCount(0)
    await remote.locator('#composer').fill('For the proof only')
    // A draft stays in its own window.
    await page.getByRole('button', { name: 'Start chat in a tab' }).click()
    await page.locator('#composer').fill('A private new draft')
    const draft = tab(page, 'New chat')
    await expect(draft).toBeVisible()
    await expect(tab(remote, 'New chat')).toHaveCount(0)
    await tab(page, 'Jasper').click()
    await draft.press('Delete')
    await expect(draft).toHaveCount(0)
    await remote.close()
    await expect.poll(() => app.windows().length).toBe(1)
    await page.evaluate((id) => window.hq.call('gatewayUse', { id }), id)
    await expect.poll(() => app.windows().length).toBe(2)
    const reopened = app.windows().find((w) => w !== page)!
    await expect(tab(reopened, 'Studio proofs')).toBeVisible({ timeout: 15000 })
    await tab(reopened, 'Studio proofs').click()
    await expect(reopened.locator('#composer')).toHaveValue('For the proof only')
    await expect(page.locator('#composer')).toHaveValue('For Local Hermes only')
    // Closing tabs in one window leaves the other window's editor and strip.
    await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
    await page
      .getByRole('group', { name: 'More destinations' })
      .getByRole('button', { name: 'Projects', exact: true })
      .click()
    await page.locator('.work-page').getByRole('button', { name: 'New project' }).click()
    await page.getByLabel('Project name').fill('Studio notes')
    await tab(reopened, 'Studio proofs').press('Shift+F10')
    await reopened.getByRole('menuitem', { name: 'Close all tabs' }).press('Enter')
    await expect(tabs(reopened)).toHaveCount(0)
    await expect(reopened.getByText('Select a Bot', { exact: true })).toBeVisible()
    await expect(page.getByLabel('Project name')).toHaveValue('Studio notes')
    await expect(tabs(page)).toHaveText(['Jasper'])
    await reopened.close()
    await expect.poll(() => app.windows().length).toBe(1)
    await page.evaluate((id) => window.hq.call('gatewayRemove', { id }), id)
    await expect(tabs(page)).toHaveText(localOrder)
    expect((await snapshot(page)).enabled).toBe(false)
    await expect(page.getByLabel('Project name')).toHaveValue('Studio notes')
    expect([...studio.calls, ...server.calls].some((c) => c.method === 'prompt.submit')).toBe(false)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

// This build shows other gateways in a window's own All Gateways view, not in every window's Bots list.
test.skip('Bots on every gateway keep their own photos in All Gateways', async ({ hq: { app, page, server } }, info) => {
  test.setTimeout(90000)
  const orange = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3PQQkAAAgEsItjRBObwwi+hcEKLNP1WgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELguHpmFpj8NWjwAAAABJRU5ErkJggg=='
  const teal = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAATklEQVR42u3PQQkAAAgEsEti4gttBN/CYAWWaV+LgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgMBlAbTAYR4qLu7lAAAAAElFTkSuQmCC'
  const studio = new Fixture()
  for (const [fixture, photo] of [[server, orange], [studio, teal]] as const) {
    fixture.avatars.set('jasper', photo)
    fixture.profiles.find((p) => p.name === 'jasper')!.has_avatar = true
  }
  try {
    await installStudio(app, studio)
    await app.evaluate(() => {
      ;(globalThis as typeof globalThis & { studioAttempts: number }).studioAttempts = 1
    })
    // The first window listed its Bots before they had photos.
    await page.reload()
    await jasper(page)
    await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find((w) => w !== page)!
    await jasper(remote)
    await (await openGateways(remote)).press('Space')
    await remote.keyboard.press('Escape')
    const photo = (window: Page, gateway: string) =>
      window.getByRole('region', { name: gateway + ' Bots' }).getByRole('button', { name: /^Jasper/ }).first().locator('img')
    const color = (window: Page, gateway: string) => photo(window, gateway).evaluate(async (img: HTMLImageElement) => {
      await img.decode()
      const canvas = document.createElement('canvas')
      canvas.width = canvas.height = 1
      const ctx = canvas.getContext('2d')!
      ctx.drawImage(img, 0, 0, 1, 1)
      const [red, , blue] = ctx.getImageData(0, 0, 1, 1).data
      return red > blue ? 'orange' : 'teal'
    })
    await expect(photo(remote, 'Local Hermes')).toBeVisible()
    await expect(photo(page, 'Studio')).toBeVisible()
    expect(await color(remote, 'Local Hermes')).toBe('orange')
    expect(await color(page, 'Studio')).toBe('teal')
    await photo(page, 'Studio').scrollIntoViewIfNeeded()
    await page.screenshot({ path: info.outputPath('photos.png'), scale: 'css' })
    // A window that starts again must not blank the photos other windows show.
    await remote.reload()
    await jasper(remote)
    await expect(photo(page, 'Studio')).toBeVisible()
    expect(await color(page, 'Studio')).toBe('teal')
    // So does a gateway checked in the background after its window closes.
    await remote.evaluate(() => window.hq.call('gatewayBackground', { enabled: true }))
    await remote.close()
    await expect.poll(() => app.windows().length).toBe(1)
    await expect(photo(page, 'Studio')).toBeVisible({ timeout: process.platform === 'win32' ? 30000 : 7000 })
    expect(await color(page, 'Studio')).toBe('teal')
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
