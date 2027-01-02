import { test, expect, jasper, type Fixture } from './support/fixture'
import { allGateways, archive, capture } from './support/allGatewayPages'

test.use({ visualReferences: true, visualScale: 2 })
test('a replaced provider login cannot return through an older read in flight', async ({ hq: { app, page, server } }) => {
  const answer = server.answer.bind(server)
  const result = (label: string, used: number) => ({ provider: 'openai-codex', providers: [{ slug: 'openai-codex',
    name: 'OpenAI Codex', authenticated: true, usage: { accounts: [{ id: label, label: label + '@example.com', state: 'ready',
      windows: [{ label: 'Weekly', used_percent: used }] }] } }] })
  let replaced = false, waiting = 0
  let release: ((value: unknown) => void) | undefined
  let hold = false
  server.answer = (profile, method, params) => {
    if (method !== 'model.options') return answer(profile, method, params)
    if (profile === 'jasper' && hold && !replaced) {
      waiting++
      return new Promise(resolve => { release = resolve })
    }
    return replaced ? result('new-login', 60) : result('old-login', 20)
  }
  const peer = await archive(app, page)
  try {
  await jasper(page)
  await allGateways(page, true)
  const rings = page.locator('.rail-limits .limit-stack')
  await expect(rings.getByRole('button').first()).toHaveAccessibleName(/old-login/)
  await rings.getByRole('button').first().click()
  const panel = page.getByRole('dialog', { name: 'Usage remaining', exact: true })
  hold = true
  await panel.getByRole('button', { name: 'Refresh usage limits', exact: true }).click()
  await expect.poll(() => waiting).toBe(1)
  replaced = true
  server.send('jasper', 'jasper-main', 'accounts.changed', {})
  await expect(panel).not.toContainText('old-login')
  release!(result('old-login', 20))
  await expect(rings.getByRole('button').first()).toHaveAccessibleName(/new-login.*40% left/)
  await expect(panel).not.toContainText('old-login')
  } finally { release?.(result('old-login', 20)); peer.close() }
})

test('a nearly used-up plan of this window still offers a backup account', async ({ hq: { app, page, server } }) => {
  allowances(server, 'openai-codex', 5)
  const peer = await archive(app, page, fixture => allowances(fixture, 'openai-codex', 60))
  try {
    await jasper(page)
    await allGateways(page, true)
    await page.getByRole('button', { name: 'Settings', exact: true }).click()
    const settings = page.getByRole('dialog', { name: 'Settings', exact: true })
    await settings.getByRole('button', { name: 'Usage', exact: true }).click()
    await expect(settings.locator('.combined-usage .limit-provider')).toHaveCount(2)
    await expect(settings.locator('.combined-usage').getByRole('button', { name: 'Add backup OpenAI Codex account…' })).toHaveCount(1)
  } finally { peer.close() }
})

export function allowances(server: Fixture, slug: string, left: number) {
  const answer = server.answer.bind(server)
  server.answer = (profile, method, params) => method === 'model.options' ? {
    provider: slug, providers: [{ slug, name: slug === 'openai-codex' ? 'OpenAI Codex' : 'Claude', authenticated: true,
      usage: { accounts: [{ id: 'login-1', state: 'ready', label: 'demo@example.com', windows: [{ label: 'Weekly', used_percent: 100 - left }] }] } }],
  } : answer(profile, method, params)
}

for (const peerBot of ['Jasper', 'Atlas']) test('All Gateways usage rings and panel keep both gateway headings · ' + peerBot, async ({ hq: { app, page, server, resize } }) => {
  test.setTimeout(120000)
  allowances(server, 'openai-codex', 80)
  const peer = await archive(app, page, fixture => allowances(fixture, 'anthropic', 20))
  try {
    await jasper(page)
    await resize(1440, 900)
    const rings = page.locator('.rail-limits .limit-stack')
    await expect(rings.getByRole('button', { name: /Codex/ })).toHaveCount(1)
    await rings.getByRole('button').first().click()
    await capture(page, 'usage-single')
    await page.keyboard.press('Escape')
    await allGateways(page, true)
    await expect(rings.getByRole('button')).toHaveCount(2)
    await expect(rings.getByRole('button').first()).toHaveAccessibleName(/Codex/)
    await page.getByRole('complementary', { name: 'Bots', exact: true }).getByRole('button', { name: peerBot + ' · Archive', exact: true }).click()
    await expect(rings.getByRole('button').first()).toHaveAccessibleName(/Claude/)
    if (peerBot === 'Atlas') {
      await expect.poll(() => peer.fixture.calls.filter(call => call.profile === 'atlas' && call.method === 'model.options').length).toBe(1)
      expect(server.calls.filter(call => call.profile === 'atlas' && call.method === 'model.options')).toEqual([])
    }
    await page.getByRole('complementary', { name: 'Bots', exact: true }).getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
    await expect(rings.getByRole('button').first()).toHaveAccessibleName(/Codex/)
    await rings.getByRole('button').first().click()
    const panel = page.getByRole('dialog', { name: 'Usage remaining', exact: true })
    await expect(panel.getByRole('heading', { name: 'This Mac', exact: true })).toBeVisible()
    await expect(panel.getByRole('heading', { name: 'Archive', exact: true })).toBeVisible()
    await expect(panel.locator('.limit-summary')).toHaveCount(2)
    await capture(page, 'usage-all-gateways')
    await page.keyboard.press('Escape')
    await page.getByRole('button', { name: 'Settings', exact: true }).click()
    const settings = page.getByRole('dialog', { name: 'Settings', exact: true })
    await settings.getByRole('button', { name: 'Usage', exact: true }).click()
    await expect(settings.locator('.combined-usage').getByRole('heading', { name: 'Archive', exact: true })).toBeVisible()
    await expect(settings.locator('.combined-usage .limit-provider')).toHaveCount(2)
    await capture(page, 'usage-settings')
    const peerAnswer = peer.fixture.answer.bind(peer.fixture)
    peer.fixture.answer = (profile, method, params) => method === 'model.options' ? { providers: [] } : peerAnswer(profile, method, params)
    await settings.getByRole('button', { name: 'Refresh usage', exact: true }).click()
    await expect(settings.locator('.combined-usage .limit-provider')).toHaveCount(1)
    await expect(rings.getByRole('button')).toHaveCount(1)
    peer.fixture.answer = peerAnswer
    await settings.getByRole('button', { name: 'Refresh usage', exact: true }).click()
    await expect(settings.locator('.combined-usage .limit-provider')).toHaveCount(2)
    await expect(rings.getByRole('button')).toHaveCount(2)
    await settings.getByRole('button', { name: 'Close dialog', exact: true }).click()
    let offline = true
    peer.fixture.gateway.prependListener('connection', socket => { if (offline) socket.terminate() })
    for (const socket of peer.fixture.gateway.clients) socket.terminate()
    await expect(rings.getByRole('button')).toHaveCount(1)
    await rings.getByRole('button').first().click()
    await expect(panel.getByRole('heading', { name: 'Archive', exact: true })).toBeVisible()
    await expect(panel.getByText('Offline', { exact: true })).toBeVisible()
    await expect(panel.locator('.limit-summary')).toHaveCount(1)
    // The opened account sits under the last gateway's name, so it says whose it is.
    await expect(panel.locator('.limit-inspect h4')).toHaveText('This Mac · OpenAI Codex · demo@example.com')
    const edge = (name: string) => panel.getByText(name, { exact: true }).evaluate(element => {
      const range = document.createRange()
      range.selectNodeContents(element)
      return Math.round(range.getBoundingClientRect().left)
    })
    expect(await edge('Offline')).toBe(await edge('Archive'))
    await capture(page, 'usage-offline')
    offline = false
    const other = await peer.remote.evaluate(async () => (await window.hq.call('gatewayTabs', {})).id)
    await page.evaluate(id => window.hq.call('gatewayReconnect', { id }), other)
    await expect(rings.getByRole('button')).toHaveCount(2)
    await expect(panel.getByText('Offline', { exact: true })).toHaveCount(0)
    await expect(panel.locator('.limit-summary')).toHaveCount(2)
  } finally { peer.close() }
})

test('same login on two gateways stays separate, overflow matches the list and an empty gateway stays named', async ({ hq: { app, page, server, resize } }) => {
  test.setTimeout(120000)
  const long = 'Fictional research and design account for samples and drawings at example.com'
  const seed = (fixture: Fixture) => {
    const answer = fixture.answer.bind(fixture)
    fixture.answer = (profile, method, params) => method === 'model.options' ? {
      provider: 'openai-codex', providers: ['openai-codex', 'anthropic', 'google-ai-ultra', 'studio'].map((slug, index) => ({
        slug, name: slug, authenticated: true, usage: { accounts: [{ id: 'login-1', label: long, state: 'ready',
          windows: [{ label: 'Weekly', used_percent: 20 + index * 10 }] }] },
      })),
    } : answer(profile, method, params)
  }
  seed(server)
  const peer = await archive(app, page, seed)
  try {
    await jasper(page)
    await resize(1440, 900)
    await allGateways(page, true)
    const rings = page.locator('.rail-limits .limit-stack')
    await expect(rings.getByRole('button')).toHaveCount(3)
    await expect(rings.getByRole('button').last()).toContainText('+6')
    await rings.getByRole('button').last().click()
    const panel = page.getByRole('dialog', { name: 'Usage remaining', exact: true })
    await expect(panel.locator('.limit-summary')).toHaveCount(8)
    await panel.getByRole('button', { name: 'Lowest first', exact: true }).click()
    await expect(panel.locator('.section-title')).toHaveText(['This Mac', 'Archive'])
    await expect(panel.locator('.limit-summary')).toHaveCount(8)
    expect(await panel.evaluate(element => element.scrollWidth <= element.clientWidth)).toBe(true)
    const layout = await panel.locator('.limit-providers').evaluate(list => {
      const rows = [...list.querySelectorAll('.section-title, .limit-summary')]
      const boxes = rows.map(row => row.getBoundingClientRect())
      return {
        scrolls: list.scrollHeight > list.clientHeight,
        rows: boxes.length,
        separate: boxes.every((box, i) => !i || box.top >= boxes[i - 1].bottom),
        contained: rows.every((row, i) => [...row.children].every(child => {
          const box = child.getBoundingClientRect()
          return box.top >= boxes[i].top && box.bottom <= boxes[i].bottom
        })),
      }
    })
    expect(layout).toEqual({ scrolls: true, rows: 10, separate: true, contained: true })
    await capture(page, 'usage-long-accounts')
    const answer = peer.fixture.answer.bind(peer.fixture)
    peer.fixture.answer = (profile, method, params) => method === 'model.options' ? { providers: [] } : answer(profile, method, params)
    await panel.getByRole('button', { name: 'Refresh usage limits', exact: true }).click()
    await expect(panel.getByText('No limits reported', { exact: true })).toBeVisible()
    await expect(panel.locator('.limit-summary')).toHaveCount(4)
    await expect(rings.getByRole('button').last()).toContainText('+2')
    const remoteWindow = await app.browserWindow(peer.remote)
    await remoteWindow.evaluate(window => window.close())
    await remoteWindow.dispose()
    await expect(panel.getByText('Window closed', { exact: true })).toBeVisible()
    await expect(panel.getByRole('heading', { name: 'Archive', exact: true })).toBeVisible()
  } finally { peer.close() }
})
