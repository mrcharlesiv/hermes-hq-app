import { test, expect, Fixture, jasper } from './support/fixture'
import { allGateways, archive as peer, capture } from './support/allGatewayPages'
import type { ElectronApplication, Page } from '@playwright/test'

test.skip(process.platform !== 'darwin', 'All Gateways work pages are a desktop Mac stage.')
test.use({ visualReferences: true, visualScale: 2 })

// Archive's job ids equal This Mac's; only two names differ. Its HTTPS job routes record every change.
async function archive(app: ElectronApplication, page: Page) {
  const connected = await peer(app, page, fixture => {
    const jobs = fixture.jobs.get('jasper')!
    jobs[0].name = 'Archive briefing'
    jobs[3].name = 'Archive recap'
  })
  await app.evaluate((_, origin) => {
    const global = globalThis as any
    const writes: { path: string; method: string; body: unknown }[] = global.archiveJobWrites = []
    const previous = globalThis.fetch
    globalThis.fetch = async (input, init) => {
      const url = new URL(input instanceof Request ? input.url : input)
      if (url.origin !== origin || !url.pathname.startsWith('/api/cron/') || !init?.method || init.method === 'GET')
        return previous(input, init)
      if (new Headers(init.headers).get('authorization') !== 'Bearer fixture-access') throw Error('Wrong Jobs owner')
      writes.push({ path: url.pathname + url.search, method: init.method, body: init.body ? JSON.parse(String(init.body)) : undefined })
      if (url.pathname === '/api/cron/jobs' && init.method === 'POST') return Response.json({ id: 'studio-new', profile: 'jasper' })
      if (url.pathname === '/api/cron/jobs/studio-0/trigger') return Response.json({ id: 'studio-0', profile: 'jasper' })
      return previous(input, init)
    }
  }, connected.base)
  return connected
}
async function openJobs(page: Page) {
  await page.getByRole('navigation', { name: 'Workspace' }).getByRole('button', { name: 'Jobs', exact: true }).click()
  return page.getByRole('main', { name: 'Jobs', exact: true })
}
const changes = (fixture: Fixture) => fixture.calls
  .filter(call => call.method === 'cron.manage' && call.params.action !== 'list')
  .map(call => [call.profile, call.params.action, call.params.name])

// The real WorkPage, IPC, owner windows and their sockets. Only the fictional
// gateway's HTTPS service and the destination of its WebSocket dial are fake.
test('All Gateways Jobs lists each gateway apart and sends every change only to its owner', async ({ hq: { app, page, server, resize } }) => {
  test.setTimeout(150000)
  const peer = await archive(app, page)
  try {
    await jasper(page)
    await resize(1440, 900)
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    const panel = await openJobs(page)
    const heading = page.locator('.work-header .page-heading')
    // One gateway: the page as it always was.
    await expect(panel.locator('.job-summary')).toHaveCount(5)
    await expect(panel.locator('.combined-jobs')).toHaveCount(0)
    await expect(heading).toContainText('This Mac')
    await expect(panel.getByRole('button', { name: 'All Bots', exact: true })).toBeVisible()
    await expect(page.getByLabel('Workspace Bot')).toHaveValue('jasper')
    // Taking part in All Gateways is not yet a window showing All Gateways.
    await allGateways(page, false)
    await expect(panel.locator('.combined-jobs')).toHaveCount(0)
    expect(await page.evaluate(() => window.hq.call('combinedJobs', { action: 'sources' }))).toEqual({ sources: [] })
    const lists = (fixture: Fixture) => fixture.calls.filter(call => call.method === 'cron.manage' && call.params.action === 'list').length
    const before = lists(peer.fixture)

    await allGateways(page, true)
    await expect(heading).toContainText('All Gateways')
    await expect(page.getByLabel('Workspace Bot')).toHaveCount(0)
    const local = panel.getByRole('region', { name: 'Jobs on This Mac', exact: true })
    const remote = panel.getByRole('region', { name: 'Jobs on Archive', exact: true })
    await expect(local.locator('.job-summary')).toHaveCount(5)
    await expect(remote.locator('.job-summary')).toHaveCount(5)
    await expect(local.locator('.job-summary').first()).toContainText('Jasper · Morning briefing')
    await expect(remote.locator('.job-summary').first()).toContainText('Jasper · Archive briefing')
    // The same Bot handle, job id and job name on both gateways stay two rows.
    await expect(panel.locator('.job-summary').filter({ hasText: 'Jasper · Studio review' })).toHaveCount(2)
    // One read per visible Bot of the other gateway, and no timer behind it.
    expect(lists(peer.fixture) - before).toBe(peer.fixture.profiles.length)
    await capture(page, 'jobs-all-gateways')

    // Search and the status filter work across the gateways.
    const filter = panel.getByRole('button', { name: 'Filter jobs, All jobs' })
    await filter.click()
    await expect(page.getByRole('menuitem', { name: 'All jobs 10' })).toHaveAttribute('aria-current', 'true')
    await page.getByRole('menuitem', { name: 'Paused 2' }).click()
    await expect(local.locator('.job-summary')).toHaveCount(1)
    await expect(remote.locator('.job-summary')).toHaveCount(1)
    await panel.getByRole('button', { name: 'Filter jobs, Paused' }).click()
    await page.getByRole('menuitem', { name: 'All jobs 10' }).click()
    const search = panel.getByRole('searchbox', { name: 'Search jobs' })
    await search.fill('archive')
    await expect(local.locator('.job-summary')).toHaveCount(1)
    await expect(remote.locator('.job-summary')).toHaveCount(5)
    await search.fill('archive briefing')
    await expect(local.locator('.job-summary')).toHaveCount(0)
    await expect(remote.locator('.job-summary')).toHaveCount(1)
    await search.fill('archive recap')
    await expect(panel.locator('.job-summary')).toHaveCount(1)
    await search.fill('no such job')
    await expect(panel.getByText('No matching jobs', { exact: true })).toBeVisible()
    await panel.getByRole('button', { name: 'Clear filters' }).click()
    await expect(panel.locator('.job-summary')).toHaveCount(10)

    // Pause the twin on Archive: This Mac's twin is untouched.
    const twin = remote.locator('.job-summary').filter({ hasText: 'Studio review' })
    await twin.click()
    await remote.locator('.job-actions').scrollIntoViewIfNeeded()
    await capture(page, 'jobs-all-gateways-row-open')
    await remote.getByRole('button', { name: 'Pause', exact: true }).click()
    await expect(twin).toContainText('Paused')
    await expect(local.locator('.job-summary').filter({ hasText: 'Studio review' })).toContainText('Active')
    expect(changes(peer.fixture)).toEqual([['jasper', 'pause', 'studio-1']])
    expect(changes(server)).toEqual([])
    // Remove on This Mac, with the usual confirmation: Archive keeps its five.
    await local.locator('.job-summary').filter({ hasText: 'Studio review' }).click()
    await local.getByRole('button', { name: 'Remove' }).click()
    expect(changes(server)).toEqual([])
    await local.getByRole('button', { name: 'Confirm removal' }).click()
    await expect(local.locator('.job-summary')).toHaveCount(4)
    await expect(remote.locator('.job-summary')).toHaveCount(5)
    expect(changes(server)).toEqual([['jasper', 'remove', 'studio-1']])
    expect(changes(peer.fixture)).toEqual([['jasper', 'pause', 'studio-1']])

    // History, run and edit of an Archive job are answered by Archive.
    const briefing = remote.locator('.job-summary').filter({ hasText: 'Archive briefing' })
    await briefing.click()
    await remote.getByRole('button', { name: 'History' }).click()
    await expect(remote.getByRole('region', { name: 'Job history' })).toContainText('First result')
    await remote.getByRole('button', { name: 'Run now' }).click()
    await expect(remote.getByRole('group', { name: 'Run job now' })).toContainText('once on Archive · Jasper?')
    await remote.getByRole('button', { name: 'Confirm run' }).click()
    await expect.poll(() => app.evaluate(() => (globalThis as any).archiveJobWrites.map((write: any) => write.path)))
      .toEqual(['/api/cron/jobs/studio-0/trigger?profile=jasper'])
    // The notice names what happened; dismiss it so later evidence shows the page.
    await page.locator('.toast').filter({ hasText: 'Hermes accepted the run' }).click()
    await briefing.click()
    await remote.getByRole('button', { name: 'Edit', exact: true }).click()
    await expect(panel.getByRole('heading', { name: 'Edit job' })).toBeVisible()
    await expect(panel.getByLabel('Gateway and Bot')).toHaveCount(0)
    await panel.getByLabel('Name', { exact: true }).fill('Archive briefing, renamed')
    await panel.getByRole('button', { name: 'Save changes' }).click()
    await expect(panel.locator('.job-editor')).toHaveCount(0)
    expect(await app.evaluate(() => (globalThis as any).archiveJobWrites.at(-1))).toEqual({
      path: '/api/cron/jobs/studio-0?profile=jasper', method: 'PUT', body: { updates: { name: 'Archive briefing, renamed' } } })

    // A new job has no silent destination: the person picks a gateway and Bot, and can change it.
    await panel.getByRole('button', { name: 'New job' }).click()
    await expect(page.getByRole('menuitem', { name: 'This Mac · Jasper', exact: true })).toBeVisible()
    await capture(page, 'jobs-all-gateways-new-job-menu')
    await page.getByRole('menuitem', { name: 'Archive · Jasper', exact: true }).click()
    const destination = panel.getByLabel('Gateway and Bot')
    await expect(destination.locator('option:checked')).toHaveText('Archive · Jasper')
    await panel.getByLabel('Name', { exact: true }).fill('Sample check')
    await panel.getByLabel('Schedule', { exact: true }).fill('0 10 * * 1')
    await panel.getByLabel('Instructions for Archive · Jasper').fill('Check the fictional samples')
    await capture(page, 'jobs-all-gateways-new-job')
    await destination.selectOption({ label: 'This Mac · Jasper' })
    await expect(panel.getByLabel('Name', { exact: true })).toHaveValue('Sample check')
    await expect(panel.getByLabel('Instructions for This Mac · Jasper')).toHaveValue('Check the fictional samples')
    await destination.selectOption({ label: 'Archive · Jasper' })
    await expect(panel.getByLabel('Instructions for Archive · Jasper')).toHaveValue('Check the fictional samples')
    await panel.getByRole('button', { name: 'Create job' }).click()
    await expect(panel.locator('.job-editor')).toHaveCount(0)
    expect(await app.evaluate(() => (globalThis as any).archiveJobWrites.at(-1))).toEqual({
      path: '/api/cron/jobs?profile=jasper', method: 'POST',
      body: { name: 'Sample check', prompt: 'Check the fictional samples', schedule: '0 10 * * 1', deliver: 'bot-chat', model: '', provider: '', skills: [] } })
    expect(changes(server)).toEqual([['jasper', 'remove', 'studio-1']])

    // Offline: one status row, none of its old rows, and the other gateway stays usable.
    peer.fixture.offline = true
    for (const socket of peer.fixture.gateway.clients) socket.terminate()
    await expect(remote.getByRole('status')).toContainText('Offline', { timeout: 20000 })
    await expect(remote.locator('.job-summary')).toHaveCount(0)
    await expect(local.locator('.job-summary')).toHaveCount(4)
    await capture(page, 'jobs-all-gateways-one-offline')
    await local.locator('.job-summary').filter({ hasText: 'Morning briefing' }).click()
    await local.getByRole('button', { name: 'Pause', exact: true }).click()
    await expect(local.locator('.job-summary').filter({ hasText: 'Morning briefing' })).toContainText('Paused')
    await panel.getByRole('button', { name: 'New job' }).click()
    await expect(page.getByRole('menuitem', { name: 'This Mac · Jasper', exact: true })).toBeVisible()
    await expect(page.getByRole('menuitem', { name: 'Archive · Jasper', exact: true })).toHaveCount(0)
    await page.keyboard.press('Escape')
    expect(await panel.evaluate(element => element.scrollWidth - element.clientWidth)).toBe(0)

    // A closed window is not a background Jobs permission: nothing is dialled for the list.
    const closedLists = lists(peer.fixture)
    await peer.remote.close()
    await expect(remote.getByRole('status')).toContainText('Window closed', { timeout: 5000 })
    await panel.getByRole('button', { name: 'Refresh jobs' }).click()
    await expect(remote.getByRole('status')).toContainText('Window closed')
    await expect(remote.getByRole('button', { name: 'Open window' })).toBeVisible()
    expect(lists(peer.fixture)).toBe(closedLists)
    await capture(page, 'jobs-all-gateways-window-closed')

    // Back to one gateway: exactly the ordinary Jobs page.
    await allGateways(page, false)
    await expect(panel.locator('.combined-jobs')).toHaveCount(0)
    await expect(heading).toContainText('This Mac')
    await expect(panel.locator('.job-summary')).toHaveCount(4)
    await expect(panel.getByRole('button', { name: 'All Bots', exact: true })).toBeVisible()
    await capture(page, 'jobs-one-gateway')
    expect(server.errors).toEqual([])
  } finally { peer.close() }
})

test('All Gateways Jobs drops a change when the view is left and refuses a stale row', async ({ hq: { app, page, server } }) => {
  test.setTimeout(120000)
  const peer = await archive(app, page)
  try {
    await jasper(page)
    const panel = await openJobs(page)
    await allGateways(page, true)
    const remote = panel.getByRole('region', { name: 'Jobs on Archive', exact: true })
    const twin = remote.locator('.job-summary').filter({ hasText: 'Studio review' })
    await twin.click()
    // Archive answers its check slowly; meanwhile the window stops showing All Gateways.
    const answer = peer.fixture.answer.bind(peer.fixture)
    let release!: () => void, asked = 0
    peer.fixture.answer = (profile, method, params) => {
      if (method !== 'cron.manage' || params.action !== 'list' || profile !== 'jasper') return answer(profile, method, params)
      asked++
      return new Promise<void>(resolve => { release = resolve }).then(() => answer(profile, method, params))
    }
    await remote.getByRole('button', { name: 'Pause', exact: true }).click()
    await expect.poll(() => asked).toBe(1)
    await allGateways(page, false)
    await expect(panel.locator('.combined-jobs')).toHaveCount(0)
    peer.fixture.answer = answer
    release()
    // Archive's own window still reaches its jobs, and the job was never paused.
    const list = await peer.remote.evaluate(() => window.hq.rpc('jasper', 'cron.manage', { action: 'list', include_disabled: true }))
    expect(list.jobs?.find(job => job.job_id === 'studio-1')?.enabled).toBe(true)
    expect(changes(peer.fixture)).toEqual([])

    // The job changes on Archive after this window listed it: the click is refused and the list renews.
    await allGateways(page, true)
    await expect(twin).toContainText('Fridays at 10:30 AM')
    peer.fixture.jobs.get('jasper')![1].schedule = '0 9 * * 1'
    await twin.click()
    await remote.getByRole('button', { name: 'Pause', exact: true }).click()
    await expect(panel.getByRole('alert')).toContainText('This schedule changed. Refresh and review the job before continuing.')
    await expect(twin).toContainText('Mondays at 9:00 AM')
    await expect(twin).toContainText('Active')
    expect(changes(peer.fixture)).toEqual([])
    expect(changes(server)).toEqual([])
    // A ticket from before, a made-up one and another gateway's id are all nothing.
    for (const request of [{ action: 'pause', ticket: 'studio-1' }, { action: 'remove', ticket: crypto.randomUUID() },
      { action: 'editor', bot: 'jasper', request: { action: 'add', name: 'x', schedule: '0 9 * * *', prompt: 'x', deliver: 'bot-chat' } },
      { action: 'read', token: '' }])
      await expect(page.evaluate(request => window.hq.call('combinedJobs', request as never), request)).rejects.toThrow(/Refresh Jobs/)
    expect(changes(peer.fixture)).toEqual([])
    expect(changes(server)).toEqual([])
    // Another window may not use this window's view.
    await expect(peer.remote.evaluate(() => window.hq.call('combinedJobs', { action: 'sources' }))).resolves.toEqual({ sources: [] })
  } finally { peer.close() }
})
