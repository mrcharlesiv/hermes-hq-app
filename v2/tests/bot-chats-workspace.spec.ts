import type { Page } from '@playwright/test'
import { base, installStudio } from './support/studio'
import { expect, Fixture, jasper, test } from './support/fixture'

// Nine Bots. One has never been written to, and three have side chats of their own.
const ages: Record<string, number> = {
  default: 4, scout: 26, jasper: 48, atlas: 95, tulip: 60 * 27, orbit: 60 * 30, cove: 0, sage: 60 * 80, toast: 60 * 24 * 12,
}
const side: [string, string, string, number, boolean?][] = [
  ['jasper-review', 'Design review', 'Both brass samples are on the table.', 34, true],
  ['atlas-release', 'Release checklist', 'Two items left before the build.', 12],
  ['scout-trip', 'Weekend by the coast', 'The 8:40 train still has seats.', 70],
  ['tulip-draft', 'Newsletter draft', 'The second version is shorter.', 60 * 26],
]
function seed(server: Fixture) {
  const now = Date.now() / 1000
  const times = new Map<string, number>()
  server.profiles.splice(9)
  for (const [name, minutes] of Object.entries(ages)) {
    const rows = server.threads.get(name + '-main')!
    if (!minutes) server.threads.set(name + '-main', [])
    else {
      rows.forEach((row, i) => (row.timestamp = now - minutes * 60 - (rows.length - 1 - i) * 90))
      times.set(name + '-main', now - minutes * 60)
    }
  }
  for (const [id, title, text, minutes, pinned] of side) {
    server.threads.set(id, [{ role: 'assistant', row_id: 900, text, timestamp: now - minutes * 60 }])
    server.titles.set(id, title)
    server.sessionPreviews.set(id, text)
    if (pinned) server.pinnedSessions.add(id)
    times.set(id, now - minutes * 60)
  }
  const answer = server.answer.bind(server)
  server.answer = (profile, method, params) => {
    const result = answer(profile, method, params) as { sessions?: { id: string; last_active_at?: number }[] }
    if (method === 'session.list')
      for (const row of result?.sessions ?? []) if (times.has(row.id)) row.last_active_at = times.get(row.id)
    return result
  }
}
// The saved roster would keep the times it had before `seed`.
async function restart(page: Page, seen?: Record<string, number>) {
  await page.evaluate((seen) => {
    for (const key of Object.keys(localStorage))
      if (!['hq.whatsNew', 'hq.voiceLessons'].includes(key)) localStorage.removeItem(key)
    if (seen) localStorage.setItem('hq.settings', JSON.stringify({ seen }))
  }, seen)
  await page.reload()
  await jasper(page)
}
async function openSessions(page: Page) {
  await page.getByRole('navigation', { name: 'Workspace' }).getByRole('button', { name: 'More', exact: true }).click()
  await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Sessions', exact: true }).click()
}
const list = (page: Page) => page.locator('#session-list')
const rows = (page: Page) => list(page).locator('.session-conversation')
const headings = (page: Page) => list(page).locator('.section-title')
const section = (page: Page) => list(page).locator('.section').filter({ has: page.getByRole('button', { name: /^Bot chats/ }) })
const fold = (page: Page) => list(page).getByRole('button', { name: /^Bot chats/ })
async function pick(page: Page, choice: string, menu = 'Sort and group chats') {
  await list(page).getByRole('button', { name: menu, exact: true }).click()
  await page.getByRole('menuitem', { name: 'Bot chats in Sessions' }).click()
  const item = page.getByRole('menuitemradio', { name: choice, exact: true })
  await expect(item).toBeVisible()
  return item
}
async function choose(page: Page, choice: string, menu?: string) {
  await (await pick(page, choice, menu)).click()
  await expect(page.getByRole('menu')).toHaveCount(0)
}
const markBot = async (page: Page, title: string, name: string) => {
  await page.getByTitle(title, { exact: true }).click({ button: 'right' })
  await page.getByRole('menuitem', { name, exact: true }).press('Enter')
}

test('Bot chats stay out of Sessions, join the dates, or keep a section of their own', async ({
  hq: { page, server },
}, info) => {
  test.slow()
  seed(server)
  // Scout received a message 26 minutes ago. Seed its previous visit explicitly
  // so the first preview read cannot mark that message as already seen.
  await restart(page, { scout: Date.now() - 60 * 60 * 1000 })
  await markBot(page, 'Atlas', 'Mark as unread')
  await openSessions(page)
  const shot = (name: string) => page.screenshot({ path: info.outputPath(name + '.png') })

  // Off is the default and lists what it always has.
  await expect(rows(page)).toHaveCount(side.length)
  await expect(list(page)).not.toContainText('Bot chat')
  const tab = list(page).getByRole('button', { name: /^Chats/ })
  const tabText = await tab.innerText()
  const off = await pick(page, 'Off')
  await expect(off).toHaveAttribute('aria-checked', 'true')
  await shot('setting')
  await off.click()
  await expect(page.getByRole('menu')).toHaveCount(0)

  await choose(page, 'Mixed in')
  await expect(rows(page)).toHaveCount(side.length + 9)
  await expect(rows(page).filter({ hasText: 'Scout · Bot chat' })).toHaveAttribute('data-unread', 'true')
  const hermes = rows(page).filter({ hasText: 'Hermes · Bot chat' })
  await expect(hermes).toContainText('Here’s your briefing for today.')
  await expect(headings(page).first()).toHaveText('Pinned')
  await expect(fold(page)).toHaveCount(0)
  // One order by time, with side chats and Bot chats together.
  const today = list(page).locator('.section').filter({ has: page.locator('.section-title', { hasText: /^Today$/ }) })
  if (new Date().getHours() >= 2)
    await expect(today.locator('.session-subject')).toHaveText([
      'Hermes · Bot chat', 'Release checklist', 'Scout · Bot chat', 'Jasper · Bot chat', 'Weekend by the coast', 'Atlas · Bot chat',
    ])
  await expect(rows(page).filter({ hasText: 'Atlas · Bot chat' })).toHaveAttribute('data-unread', 'true')
  // The Bots list already counts it.
  await expect(tab).toHaveText(tabText)
  await shot('mixed')
  // No archive, delete or pin for a Bot’s main chat.
  await hermes.click({ button: 'right' })
  await expect(page.getByRole('menu')).toHaveCount(0)

  await choose(page, 'Own section')
  await expect(rows(page)).toHaveCount(side.length + 9)
  await expect(headings(page).nth(0)).toHaveText('Pinned')
  await expect(headings(page).nth(1)).toHaveText(/^Bot chats\s*9$/)
  const own = section(page)
  await expect(own.locator('.session-subject')).toHaveText(
    ['Hermes', 'Scout', 'Jasper', 'Atlas', 'Tulip', 'Orbit', 'Sage', 'Toast', 'Cove'])
  await expect(fold(page).locator('.unread-dot')).toHaveCount(0)
  await shot('section-open')

  await fold(page).click()
  await expect(fold(page)).toHaveAttribute('aria-expanded', 'false')
  await expect(rows(page)).toHaveCount(side.length)
  await expect(fold(page).locator('.unread-dot')).toBeVisible()
  await expect(tab).toHaveText(tabText)
  await shot('section-closed')
  // Search looks inside a closed section and leaves it closed.
  const search = list(page).getByRole('searchbox')
  await search.fill('rosemary')
  await expect(rows(page)).toHaveCount(1)
  await expect(rows(page)).toContainText('Sage')
  await search.fill('')
  await expect(fold(page)).toHaveAttribute('aria-expanded', 'false')
  await page.reload()
  await jasper(page)
  if (!(await list(page).isVisible())) await openSessions(page)
  await expect(fold(page)).toHaveAttribute('aria-expanded', 'false')
  // Reading the chat clears the row and the closed heading.
  await fold(page).click()
  const atlas = own.locator('.session-conversation').filter({ hasText: 'Atlas' })
  await expect(atlas).toHaveAttribute('data-unread', 'true')
  await expect(own.locator('.session-conversation[data-unread] .session-subject')).toHaveText(['Scout', 'Atlas'])
  for (const row of [atlas, own.locator('.session-conversation').filter({ hasText: 'Scout' })]) {
    await row.click()
    await expect(row).not.toHaveAttribute('data-unread', 'true')
  }
  await fold(page).click()
  await expect(fold(page).locator('.unread-dot')).toHaveCount(0)
  await fold(page).click()

  // A Bot filter keeps that Bot’s own chat, and other groupings still place it.
  await list(page).getByLabel('Filter chats by Bot').selectOption({ label: 'Scout' })
  await expect(own.locator('.session-subject')).toHaveText(['Scout'])
  await expect(rows(page)).toHaveCount(2)
  await list(page).getByLabel('Filter chats by Bot').selectOption({ label: 'All Bots' })
  // Opening a row opens the main chat that is already there.
  const created = server.calls.filter((c) => c.method === 'session.create').length
  await own.locator('.session-conversation').filter({ hasText: 'Hermes' }).click()
  await expect(page.locator('#transcript, .transcript').first()).toContainText('Here’s your briefing for today.')
  expect(server.calls.filter((c) => c.method === 'session.create')).toHaveLength(created)
  await own.locator('.session-conversation').filter({ hasText: 'Cove' }).click()
  await expect(page.locator('#composer')).toBeVisible()

  await choose(page, 'Off')
  await expect(rows(page)).toHaveCount(side.length)
  await expect(fold(page)).toHaveCount(0)
})

test.describe('several gateways', () => {
  test.use({ withWorkspace: true })
  test.skip(process.platform === 'linux', 'All Gateways Together uses the tab strip on Mac and Windows')
  test('the combined list follows the same setting and opens the owner’s main chat', async ({ hq: { page, server, app } }) => {
    const studio = new Fixture()
    try {
      seed(server)
      seed(studio)
      await restart(page)
      await installStudio(app, studio)
      await app.evaluate(() => { (globalThis as typeof globalThis & { studioAttempts: number }).studioAttempts = 1 })
      const opened = app.waitForEvent('window')
      await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
      const remote = await opened
      await jasper(remote)
      await remote.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
      await page.bringToFront()
      await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
      await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Sessions', exact: true }).click()
      await expect(rows(page)).toHaveCount(side.length * 2)
      await choose(page, 'Mixed in', 'List options')
      await expect(rows(page).filter({ hasText: 'Hermes · Bot chat' })).toHaveCount(2)
      await choose(page, 'Own section', 'List options')
      await expect(fold(page)).toHaveText(/^Bot chats\s*18$/)
      await expect(headings(page).nth(1)).toContainText('Bot chats')
      const row = section(page).locator('.session-conversation').filter({ hasText: 'Scout' }).filter({ hasText: 'Studio' })
      await row.press('Shift+F10')
      await expect(page.getByRole('menuitem')).toHaveText(['Open chat'])
      await page.getByRole('menuitem', { name: 'Open chat' }).click()
      await expect(remote.locator('.bot-button[data-profile="scout"]')).toHaveAttribute('aria-current', /.+/)
      await page.bringToFront()
      await choose(page, 'Off', 'List options')
      await expect(rows(page)).toHaveCount(side.length * 2)
    } finally {
      for (const socket of studio.gateway.clients) socket.terminate()
      studio.gateway.close()
    }
  })
})
