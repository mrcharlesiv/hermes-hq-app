import type { Page } from '@playwright/test'
import { test, expect, jasper, type Fixture } from './support/fixture'
import { allGateways, archive } from './support/allGatewayPages'

const projects = [
  ['catalog', 'Catalog refresh'], ['labels', 'Label prints'],
  ['bookmarks', 'Bookmark designs'], ['signage', 'Studio signage'],
] as const
function seed(server: Fixture) {
  server.projectLists.set('jasper', projects.map(([id, name], i) => ({
    id, slug: id, name, primary_path: '/Studio/' + id, created_at: 100 + i,
  })))
  for (const [id, name] of projects) {
    const sid = 'jasper-' + id
    server.threads.set(sid, [{ row_id: 1, role: 'assistant', text: 'Ready.' }])
    server.titles.set(sid, name + ' notes')
    server.projectRows.set('jasper/' + id, [{ id: sid, title: name + ' notes' }])
  }
  server.liveSessions.add('jasper-signage')
  server.active.set('jasper-signage', 'printing')
  const answer = server.answer.bind(server)
  server.answer = (profile, method, params) => {
    const result = answer(profile, method, params) as { sessions?: { id: string }[] } | undefined
    if (method === 'session.list') for (const row of result?.sessions ?? []) {
      const at = projects.findIndex(([id]) => row.id === 'jasper-' + id)
      if (at >= 0) Object.assign(row, { cwd: '/Studio/' + projects[at][0], last_active_at: 1_790_000_000 - at * 86400 })
    }
    return result
  }
}
async function openProjects(page: Page) {
  await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
  await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Sessions', exact: true }).click()
  await page.getByRole('button', { name: 'Expand Sessions' }).click()
  const main = page.getByRole('main', { name: 'Sessions', exact: true })
  await main.getByRole('group', { name: 'Session list' }).getByRole('button', { name: 'Projects', exact: true }).click()
  return main
}

test.skip(process.platform !== 'darwin', 'All Gateways is a Mac presentation.')
for (const reversed of [false, true]) test(`merged project speed and active-first work in All Gateways with ${reversed ? 'peer' : 'first'} window as owner`, async ({ hq: { app, page, server } }) => {
  test.setTimeout(120_000)
  seed(server)
  const peer = await archive(app, page, seed)
  try {
    await jasper(page)
    const target = reversed ? peer.remote : page
    const owner = reversed ? peer.fixture : server
    await target.clock.install()
    await allGateways(target, true)
    const main = await openProjects(target)
    const ownRows = main.locator('.project-directory').first().locator('.row')
    await expect(ownRows.filter({ hasText: 'Studio signage' })).toHaveAccessibleName(/Working/)
    await expect(ownRows.first()).toContainText('Catalog refresh')
    await main.getByRole('button', { name: 'Keep active projects at top', exact: true }).click()
    await expect(ownRows.first()).toContainText('Studio signage')
    await expect(main.locator('.gateway-projects .session-pair')).toHaveCount(4)
    // The toggle only reorders known metadata; no new fetch is needed, and no
    // project polling is installed by entering All Gateways in either role.
    const reads = () => [server, peer.fixture].map(f => f.calls.filter(c => c.method.startsWith('projects.')).length)
    await expect.poll(reads).toEqual(reads())
    const before = reads()
    await target.clock.fastForward(60_000)
    expect(reads()).toEqual(before)
    const answer = owner.answer.bind(owner)
    owner.answer = ((profile: string, method: string, params: never) => {
      const result = answer(profile, method, params)
      // Hold archive/unread decoration, but let the project's own tree publish.
      return method === 'session.list' ? new Promise(done => setTimeout(() => done(result), 5000)) : result
    }) as Fixture['answer']
    await ownRows.filter({ hasText: 'Bookmark designs' }).click()
    await expect(main.locator('.project-conversation').filter({ hasText: 'Bookmark designs notes' })).toBeVisible({ timeout: 3500 })
    await main.getByRole('button', { name: 'Back to projects', exact: true }).click()
    await expect(main.getByRole('button', { name: 'Active projects pinned to top', exact: true })).toHaveAttribute('aria-pressed', 'true')
    expect(server.errors).toEqual([])
    expect(peer.fixture.errors).toEqual([])
  } finally { peer.close() }
})
