import { test, expect, jasper } from './support/fixture'
import { allGateways, archive, capture } from './support/allGatewayPages'
import type { Page } from '@playwright/test'

test.skip(process.platform !== 'darwin', 'All Gateways work pages are a desktop Mac stage.')
test.use({ visualReferences: true, visualScale: 2 })

async function openProjects(page: Page) {
  await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
  await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Sessions', exact: true }).click()
  if (await page.evaluate(() => innerWidth >= 760)) await page.getByRole('button', { name: 'Expand Sessions' }).click()
  const panel = page.getByRole('main', { name: 'Sessions', exact: true })
  await panel.getByRole('group', { name: 'Session list' }).getByRole('button', { name: 'Projects', exact: true }).click()
  return panel
}
const book = { id: 'book', slug: 'book', name: 'Bookmark designs', created_at: 100 }

// The real WorkPage, IPC and owner windows. Only the fictional gateway's HTTPS
// service and the destination of its WebSocket dial are fake.
test('All Gateways Projects lists each gateway apart and opens a project only in its own gateway', async ({ hq: { app, page, server, resize } }) => {
  test.setTimeout(150000)
  server.projectLists.set('jasper', [{ ...book, primary_path: '/Studio/Bookmarks' }])
  // The same project id and name as This Mac's, one more project, and one folder two Bots share.
  const peer = await archive(app, page, fixture => {
    fixture.projectLists.set('jasper', [book, { id: 'prints', slug: 'prints', name: 'Archive prints', description: 'Fictional print runs', primary_path: '/Archive/Prints', created_at: 90 }])
    fixture.projectLists.set('atlas', [{ id: 'prints-2', slug: 'prints', name: 'Archive prints', primary_path: '/Archive/Prints/', created_at: 80 }])
  })
  try {
    await jasper(page)
    await resize(1440, 900)
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    const panel = await openProjects(page)
    const heading = page.locator('.work-header .page-heading')
    const tab = panel.getByRole('group', { name: 'Session list' }).getByRole('button', { name: 'Projects', exact: true })
    const rows = panel.locator('.project-directory .session-pair')
    const reads = () => peer.fixture.calls.filter(call => call.method === 'projects.list').length
    const changes = () => peer.fixture.calls.map(call => call.method).filter(method => /creat|updat|delet|remov|renam|archiv|mov|prompt/.test(method))
    // One gateway: the page as it always was.
    await expect(rows).toHaveCount(1)
    await expect(heading).toContainText('This Mac')
    await expect(panel.locator('.gateway-projects')).toHaveCount(0)
    await expect(panel.locator('.project-directory .section-title')).toContainText('Projects')
    await capture(page, 'projects-one-gateway')
    // Taking part in All Gateways is not yet a window showing All Gateways.
    await allGateways(page, false)
    await expect(panel.locator('.gateway-projects')).toHaveCount(0)
    expect(await page.evaluate(() => window.hq.call('combinedProjects', { action: 'sources' }))).toEqual({ sources: [] })
    const before = reads()

    await allGateways(page, true)
    await expect(heading).toContainText('All Gateways')
    const remote = panel.getByRole('region', { name: 'Projects on Archive', exact: true })
    await expect(remote.locator('.session-pair')).toHaveCount(2)
    await expect(panel.locator('.project-directory .section-title').first()).toContainText('This Mac')
    // One read per visible Bot of the other gateway; its two holders of one folder are one row.
    expect(reads() - before).toBe(peer.fixture.profiles.length)
    await expect(remote.getByRole('button', { name: 'Open Archive prints · Archive in its gateway window' })).toContainText('Jasper, Atlas · Fictional print runs')
    // The same project id and name on both gateways stay two rows.
    await expect(rows.filter({ hasText: 'Bookmark designs' })).toHaveCount(2)
    await expect(rows).toHaveCount(3)
    await capture(page, 'projects-all-gateways')

    // Search works across the gateways.
    const search = panel.getByRole('searchbox', { name: 'Search projects' })
    await search.fill('prints')
    await expect(rows).toHaveCount(1)
    await expect(remote.locator('.session-pair')).toHaveCount(1)
    await search.fill('no such project')
    await expect(panel.getByText('No matching projects.', { exact: true })).toBeVisible()
    await expect(panel.getByText('No projects', { exact: true })).toHaveCount(0)
    await search.fill('')
    await expect(rows).toHaveCount(3)

    // This Mac's project opens here as before, and choosing Projects again returns to the list.
    await rows.filter({ hasText: 'Bookmark designs' }).first().getByRole('button', { name: /Bookmark designs/ }).first().click()
    await expect(panel.locator('.project-heading')).toContainText('Bookmark designs')
    await expect(heading).toContainText('This Mac')
    await expect(panel.locator('.gateway-projects')).toHaveCount(0)
    await tab.click()
    await expect(panel.locator('.project-heading')).toHaveCount(0)
    await expect(heading).toContainText('All Gateways')
    await expect(rows).toHaveCount(3)

    // Archive's project opens in Archive's own window. Nothing is written anywhere.
    await remote.getByRole('button', { name: 'Open Archive prints · Archive in its gateway window' }).click()
    await expect(peer.remote.getByRole('main', { name: 'Sessions', exact: true }).locator('.project-heading')).toContainText('Archive prints')
    await expect(peer.remote.locator('.work-header .page-heading')).toContainText('Archive')
    await expect(panel.locator('.project-heading')).toHaveCount(0)
    expect(changes()).toEqual([])
    expect(server.calls.map(call => call.method).filter(method => /creat|updat|delet|remov|renam|archiv|mov|prompt/.test(method))).toEqual([])

    // "No projects" for the page is said only when every gateway answered with none.
    const lists = [server.projectLists.get('jasper')!, peer.fixture.projectLists.get('jasper')!, peer.fixture.projectLists.get('atlas')!]
    server.projectLists.set('jasper', [])
    await panel.getByRole('button', { name: 'Refresh list', exact: true }).click()
    await expect(panel.getByText('No projects on this gateway', { exact: true })).toHaveCount(1)
    await expect(panel.getByText('No projects', { exact: true })).toHaveCount(0)
    peer.fixture.projectLists.set('jasper', []); peer.fixture.projectLists.set('atlas', [])
    await panel.getByRole('button', { name: 'Refresh list', exact: true }).click()
    await expect(panel.getByText('No projects', { exact: true })).toBeVisible()
    await expect(panel.getByText('No projects on this gateway', { exact: true })).toHaveCount(2)
    await capture(page, 'projects-all-gateways-none')
    peer.fixture.projectLists.set('jasper', lists[1]); peer.fixture.projectLists.set('atlas', lists[2])
    await panel.getByRole('button', { name: 'Refresh list', exact: true }).click()
    await expect(remote.locator('.session-pair')).toHaveCount(2)

    // Offline: a status row and none of its old rows. This Mac has none, yet the page does not claim "No projects".
    peer.fixture.offline = true
    for (const socket of peer.fixture.gateway.clients) socket.terminate()
    await expect(remote.getByRole('status')).toContainText('Offline', { timeout: 20000 })
    await expect(remote.locator('.session-pair')).toHaveCount(0)
    await expect(panel.getByText('No projects on this gateway', { exact: true })).toHaveCount(1)
    await expect(panel.getByText('No projects', { exact: true })).toHaveCount(0)
    server.projectLists.set('jasper', lists[0])
    await panel.getByRole('button', { name: 'Refresh list', exact: true }).click()
    await expect(rows).toHaveCount(1)
    await capture(page, 'projects-all-gateways-one-offline')
    expect(await panel.evaluate(element => element.scrollWidth - element.clientWidth)).toBe(0)

    // A closed window is not a background permission: nothing is dialled for the list.
    const closedReads = reads()
    await peer.remote.close()
    await expect(remote.getByRole('status')).toContainText('Window closed', { timeout: 5000 })
    await panel.getByRole('button', { name: 'Refresh list', exact: true }).click()
    await expect(remote.getByRole('button', { name: 'Open window' })).toBeVisible()
    expect(reads()).toBe(closedReads)
    await capture(page, 'projects-all-gateways-window-closed')
    // Made-up tickets and tokens are nothing.
    for (const request of [{ action: 'open', ticket: 'book' }, { action: 'open', ticket: crypto.randomUUID() }, { action: 'read', token: '' }])
      await expect(page.evaluate(request => window.hq.call('combinedProjects', request as never), request)).rejects.toThrow(/Refresh and try again/)

    // Back to one gateway: exactly the ordinary Projects list.
    await allGateways(page, false)
    await expect(panel.locator('.gateway-projects')).toHaveCount(0)
    await expect(heading).toContainText('This Mac')
    await expect(panel.locator('.project-directory .section-title')).toContainText('Projects')
    await expect(rows).toHaveCount(1)
    expect(server.errors).toEqual([])
  } finally { peer.close() }
})
