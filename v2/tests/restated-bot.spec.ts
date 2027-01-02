import { mkdir, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import type { Page } from '@playwright/test'
import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

// Compaction can append the latest message to its summary row. The copy has no
// display kind, metadata or platform message ID, and shares the summary's row ID.
const words = 'The fictional garden check passed.'
const carried = 'Message from 🤖 Nova (@nova): ' + words
const ask = 'Please plan the fictional garden.'
const later = 'Message from 🤖 Nova (@nova): The fictional gate is shut.'
type Row = Record<string, unknown>
const row = (role: string, text: string, extra: Row = {}): Row => ({ role, text, content: text, ...extra })
const exchange = (): Row[] => [
  row('system', 'Fictional summary of the request.', { row_kind: 'compaction', row_id: 3, compacted_messages: 54 }),
  row('user', ask, { row_kind: 'message', row_id: 3 }),
  row('system', 'Fictional summary of the check.', { row_kind: 'compaction', row_id: 4, compacted_messages: 54 }),
  row('user', carried, { row_kind: 'message', row_id: 4 }),
]
const after = (): Row[] => [
  row('assistant', 'Nova, thank you. I noted the fictional check.', { row_id: 5 }),
  row('user', later, { row_id: 6, display_kind: 'internal_notification', platform_message_id: 'bot:0f1e2d3c' }),
  row('assistant', 'Nova, noted.', { row_id: 7 }),
]
function store(fixture: Fixture, rows: Row[]) {
  const at = Date.now() / 1000 - 600
  const history = fixture.threads.get('jasper-main')!
  history.splice(0, history.length, ...rows.map((r, i) => ({ timestamp: at + Number(r.row_id ?? i), ...r })) as never[])
}
const bubbles = (page: Page, scope = '.chat') => page.locator(scope + ' .message.user .user-content')
async function folded(page: Page, scope = '.chat', summaries = 2) {
  await expect(page.locator(scope + ' .activity-group > summary')).toHaveText('With Nova · 4 messages')
  await expect(bubbles(page, scope)).toHaveText([ask])
  await expect(page.locator(scope).getByText('Earlier context summarized')).toHaveCount(summaries)
  await expect(page.locator(scope).getByText(words, { exact: false })).not.toBeVisible()
}
async function shot(page: Page, name: string) {
  const folder = process.env.HQ_RESTATED_EVIDENCE
  if (!folder) return
  await mkdir(resolve(folder), { recursive: true })
  await page.waitForTimeout(700)
  const cdp = await page.context().newCDPSession(page)
  const size = await page.evaluate(() => ({ width: innerWidth, height: innerHeight }))
  await cdp.send('Emulation.setDeviceMetricsOverride', { ...size, deviceScaleFactor: 2, mobile: false })
  const { data } = await cdp.send('Page.captureScreenshot', { format: 'png' })
  await writeFile(resolve(folder, name + '.png'), Buffer.from(data, 'base64'))
  await cdp.send('Emulation.clearDeviceMetricsOverride')
  await cdp.detach()
}

test('a restated Bot message opens as folded Bot talk', async ({ hq: { page, server, resize } }) => {
  store(server, [...exchange(), ...after()])
  await resize(1100, 760)
  await jasper(page).catch(() => page.getByTitle('Jasper', { exact: true }).click())
  await folded(page)
  await page.mouse.move(0, 0)
  for (const colorScheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
    await shot(page, 'restated-' + colorScheme)
  }
  await page.locator('.chat .activity-group > summary').click()
  await expect(page.locator('.chat .activity-group')).toContainText(words)
  for (const colorScheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
    await shot(page, 'restated-open-' + colorScheme)
  }
})

test('the reload after compaction folds the restated copy', async ({ hq: { page, server } }) => {
  store(server, [
    row('user', ask, { row_id: 1 }),
    row('user', carried, { row_id: 2, display_kind: 'internal_notification', platform_message_id: 'bot:0a1b' }),
  ])
  await page.getByTitle('Jasper', { exact: true }).click()
  await expect(page.locator('.chat .activity-group > summary')).toHaveText('With Nova · 1 message')
  store(server, [...exchange(), ...after()])
  server.send('jasper', 'jasper-main', 'session.replay_gap', {})
  await folded(page)
})

test('an older page joins a summary to the message it carried', async ({ hq: { page, server } }) => {
  // The newest page holds 90 rows: the carried message first, its summary not.
  const filler = Array.from({ length: 88 }, (_, i) =>
    row(i % 2 ? 'assistant' : 'user', 'Fictional note ' + (i + 1) + '.', { row_id: 10 + i }))
  store(server, [...exchange(), row('assistant', 'Nova, noted.', { row_id: 5 }), ...filler])
  await page.getByTitle('Jasper', { exact: true }).click()
  const person = page.locator('.chat .message.user .user-content', { hasText: words })
  await expect(page.locator('.chat .transcript')).toContainText('Fictional note 88.')
  const older = () => server.calls.filter(c => c.method === 'session.transcript' && (c.params as Row).cursor).length
  await expect.poll(async () => {
    await page.locator('.chat .transcript').evaluate(el => { el.dispatchEvent(new WheelEvent('wheel', { deltaY: -500 })); el.scrollTop = 0 })
    return older()
  }).toBeGreaterThan(0)
  await expect(page.locator('.chat .activity-group > summary', { hasText: 'With Nova' })).toHaveCount(1)
  await expect(person).toHaveCount(0)
  await expect(page.locator('.chat .message.user .user-content', { hasText: ask })).toHaveCount(1)
  await expect(page.locator('.chat').getByText('Earlier context summarized')).toHaveCount(2)
})

test('the Bot list never previews a restated Bot message', async ({ hq: { page, server } }) => {
  store(server, [
    row('user', ask, { row_id: 1 }),
    row('assistant', 'The fictional plan is ready.', { row_id: 2 }),
    ...exchange().slice(2),
  ])
  await page.reload()
  const line = page.locator('#bot-list .bot-button[data-profile="jasper"]')
  await expect(line).toContainText('The fictional plan is ready.')
  await expect(line).not.toContainText(words)
})

test('a linked chat in All Gateways folds the restated message', async ({ hq: { app, page, resize } }) => {
  test.skip(process.platform !== 'darwin', 'All Gateways is a desktop Mac stage.')
  test.setTimeout(150000)
  const studio = new Fixture()
  try {
    await installStudio(app, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    await jasper(app.windows().at(-1)!)
    store(studio, [...exchange(), ...after()])
    await page.reload()
    await jasper(page)
    await resize(1280, 800)
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    await page.locator('#bot-list').getByRole('region', { name: 'Studio', exact: true })
      .getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    // A linked chat does not draw the summary notes.
    await folded(page, '.all-gateway-chat .chat', 0)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
