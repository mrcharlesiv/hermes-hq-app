import { writeFile } from 'node:fs/promises'
import { test, expect, jasper, type Fixture } from './support/fixture'
import { allGateways, archive } from './support/allGatewayPages'

function seed(server: Fixture, slug: string, left: number) {
  const answer = server.answer.bind(server)
  server.answer = (profile, method, params) => method === 'model.options' ? {
    provider: slug, providers: [{ slug, name: slug, authenticated: true, usage: {
      windows: [{ label: 'Weekly', used_percent: 100 - left }],
    } }],
  } : answer(profile, method, params)
}
function counts(server: Fixture) {
  return Object.fromEntries([...new Set(['model.options', 'session.stats', 'usage.bars', 'session.account_usage', 'profiles.list',
    ...server.calls.map(call => call.method)])].sort().map(method =>
    [method, server.calls.filter(call => call.method === method).length]))
}

test.use({ visualReferences: true })
test('usage read counts on open, ten cross-gateway switches and ten minutes idle', async ({ hq: { app, page, server, resize } }) => {
  test.setTimeout(process.env.HQ_USAGE_REAL_IDLE === '1' ? 750000 : 150000)
  seed(server, 'openai-codex', 80)
  const peer = await archive(app, page, fixture => seed(fixture, 'anthropic', 20))
  try {
    await resize(1440, 900)
    await jasper(page)
    await allGateways(page, true)
    const sidebar = page.getByRole('complementary', { name: 'Bots', exact: true })
    await expect(sidebar.getByRole('button', { name: 'Jasper · Archive', exact: true })).toBeVisible()
    // One animation-frame boundary after the model panel's ordinary startup requests settle.
    await expect(page.locator('.rail-limits .limit-stack button').first()).toBeVisible()
    await page.waitForTimeout(1000)
    const opened = { Garden: counts(server), Archive: counts(peer.fixture) }
    for (let n = 0; n < 10; n++) {
      await sidebar.getByRole('button', { name: n % 2 ? 'Jasper · This Mac' : 'Jasper · Archive', exact: true }).click()
      await expect(page.locator('textarea:visible').first()).toBeEnabled()
    }
    await page.waitForTimeout(1000)
    const switched = { Garden: counts(server), Archive: counts(peer.fixture) }
    const realIdle = process.env.HQ_USAGE_REAL_IDLE === '1'
    if (realIdle) await page.waitForTimeout(600_000)
    else {
      await page.clock.install()
      await peer.remote.clock.install()
      await page.clock.fastForward(600_000)
      await peer.remote.clock.fastForward(600_000)
      await page.waitForTimeout(1000)
    }
    const idle = { Garden: counts(server), Archive: counts(peer.fixture) }
    const receipt = { opened, switched, idle, idleClock: realIdle ? 'Ten minutes of real idle; neither renderer nor main clock is changed.' :
      'Both renderer clocks advanced ten minutes; main-process timers remain real.' }
    if (process.env.HQ_USAGE_READ_COUNTS) await writeFile(process.env.HQ_USAGE_READ_COUNTS, JSON.stringify(receipt, null, 2))
    console.log('USAGE_READ_COUNTS', JSON.stringify(receipt))
    for (const gateway of ['Garden', 'Archive'] as const) for (const operation of ['model.options', 'session.stats', 'usage.bars', 'session.account_usage'])
      expect(idle[gateway][operation], gateway + ' ' + operation).toBe(switched[gateway][operation])
  } finally { peer.close() }
})
