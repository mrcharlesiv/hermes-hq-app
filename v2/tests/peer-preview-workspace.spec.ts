import { test, expect, Fixture, jasper } from './support/fixture'
import { base, installStudio } from './support/studio'

test.skip(process.platform !== 'darwin', 'Mac All Gateways presentation')

test('a remote owning window receives the open This Mac peer roster preview before transcript hydration', async ({ hq: { app, page, server } }) => {
  const studio = new Fixture()
  await installStudio(app, studio, false)
  await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
  await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
  await expect.poll(() => app.windows().length).toBe(2)
  const remote = app.windows().find(window => window !== page)!
  try {
    await jasper(page)
    await jasper(remote)
    const proof = structuredClone(server.profiles.find(bot => bot.name === 'tulip')!)
    proof.name = 'peer-proof'
    proof.ui_meta['hermes-bots'].title = 'Peer Proof'
    proof.canonical_session = { id: 'peer-proof-main', preview: 'The peer proofs are **ready**.', last_active: Date.now() / 1000 }
    server.profiles.push(proof)
    server.threads.set('peer-proof-main', [])
    await app.evaluate(({ ipcMain }) => {
      const handlers = (ipcMain as any)._invokeHandlers
      const original = handlers.get('hq:call')
      const held = new Promise<void>(resolve => { (globalThis as any).releasePeerPreview = resolve })
      handlers.set('hq:call', async (event: unknown, key: string, value: any) => {
        if (key === 'preview' && value.profile === 'peer-proof') {
          await held
          return { preview: '', session: 'peer-proof-main', lastActive: Date.now() }
        }
        return original(event, key, value)
      })
    })
    await page.reload()
    await jasper(page)
    await remote.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await remote.locator('.side-top .page-heading button').click()
    await remote.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    const row = remote.locator('#bot-list').getByRole('button', { name: 'Peer Proof · This Mac', exact: true })
    await expect(row).toBeVisible()
    await expect(row.locator('small')).toHaveText('The peer proofs are ready.')
    await row.click()
    await expect(remote.locator('.all-gateway-chat #linked-composer')).toBeVisible()
    await expect(remote.locator('#composer')).not.toBeVisible()
    await app.evaluate(() => (globalThis as any).releasePeerPreview())
    await expect(row.locator('small')).toHaveText('@peer-proof')
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
