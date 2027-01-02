import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test('New chat inside a Bot starts with that Bot in All Gateways, and only the general one asks', async ({ hq: { app, page, server } }) => {
  const studio = new Fixture()
  studio.profiles = studio.profiles.filter((p) => p.name === 'jasper')
  server.threads.set('jasper-paper', [{ role: 'assistant', text: 'Fictional studio note', row_id: 1 }])
  server.titles.set('jasper-paper', 'Paper stock')
  try {
    await jasper(page)
    await installStudio(app, studio)
    await app.evaluate(() => {
      ;(globalThis as any).studioAttempts = 1
    })
    await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio', stayInPicker: true }), base)
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: /^All Gateways/ }).click()
    await page.locator('#bot-list').getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
    const picker = page.getByRole('dialog', { name: 'New Chat With…', exact: true })
    const name = page.locator('.chat-name:visible')
    const mainTab = page.locator('.chat-tabs .main-tab')
    const creates = () => [server, studio].map((s) => s.calls.filter((c) => c.method === 'session.create').length)
    const before = creates()
    const started = async () => {
      await expect(name).toContainText('New chat')
      await expect(picker).toHaveCount(0)
      await expect(page.locator('#composer')).toBeEnabled()
      expect(creates()).toEqual(before)
    }
    const back = async () => {
      await mainTab.click()
      await expect(mainTab).toHaveAttribute('aria-current', 'true')
    }
    await expect(mainTab).toBeVisible()

    await page.locator('.chat-tabs-new').click()
    await started()
    await back()

    // File > New Chat Here
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].webContents.send('hq:event', { kind: 'navigate', action: 'desk.here' }),
    )
    await started()
    await back()

    // The Bot's own list of chats
    await page.locator('.chat-tabs-all').click()
    await page.locator('aside.sessions-inspector header').getByRole('button', { name: 'New chat', exact: true }).click()
    await started()
    await back()

    // The general button names no Bot, so it still asks.
    await page.getByRole('button', { name: 'Start chat in a tab', exact: true }).click()
    await expect(picker).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(picker).toHaveCount(0)

    // The first message goes to this Bot on this gateway, once.
    await page.locator('.chat-tabs-new').click()
    await started()
    await page.locator('#composer').fill('A new local conversation.')
    await page.getByRole('button', { name: 'Send message', exact: true }).click()
    const sent = (s: Fixture) => s.calls.filter((c) => c.method === 'prompt.submit' && c.params.text === 'A new local conversation.')
    await expect.poll(() => sent(server).length).toBe(1)
    expect(sent(server)[0].profile).toBe('jasper')
    expect(sent(server)[0].params.session_id).not.toBe('jasper-main')
    expect(sent(studio)).toHaveLength(0)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
