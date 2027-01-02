import { test, expect, Fixture, jasper } from './support/fixture'
import { allGateways, capture } from './support/allGatewayPages'
import { base, installStudio } from './support/studio'
import type { ElectronApplication, Page } from '@playwright/test'

test.skip(process.platform !== 'darwin', 'All Gateways work pages are a desktop Mac stage.')
test.use({ withTasks: 'sample', visualReferences: true, visualScale: 2 })

// Both fictional gateways use the same goal and proposal ids.
const goal = (title: string, why: string) => ({ id: 'launch', rev: 4, title, why, status: 'active', lead: 'jasper', helpers: [],
  milestones: [{ id: 'samples', title: 'Approve the samples', done: false, due: null }], measure: { start: 0, now: 2, target: 10, unit: 'samples' } })
const offer = (title: string) => ({ id: 'plan', kind: 'plan', state: 'new', goal: 'launch', bot: 'jasper', title, why: 'Two steps remain.', tasks: [{ title: 'Book the room' }] })

async function archiveGoals(app: ElectronApplication, page: Page) {
  const fixture = new Fixture()
  const close = () => {
    for (const socket of fixture.gateway.clients) socket.terminate()
    fixture.gateway.close()
  }
  try {
    await installStudio(app, fixture, false, base)
    await app.evaluate((_, { origin, goal, offer }) => {
      const global = globalThis as any
      global.studioAttempts = 1
      const state = global.archiveGoals = { mode: 'online', writes: [] as string[], rev: 8, goals: [goal] as any[], offers: [offer] as any[],
        task: { id: '3', rev: 1, title: 'Archive sample review', status: 'open', goal: 'launch' } as any }
      const previous = globalThis.fetch
      globalThis.fetch = async (input, init) => {
        const url = new URL(input instanceof Request ? input.url : input)
        const root = '/api/plugins/hermes-hq-push'
        if (url.origin !== origin || !/^\/api\/plugins\/hermes-hq-push\/(tasks|goals)(\/|$)/.test(url.pathname)) return previous(input, init)
        if (new Headers(init?.headers).get('authorization') !== 'Bearer fixture-access') throw Error('Wrong Tasks owner')
        if (state.mode === 'offline') throw Error('Fictional gateway offline')
        const method = init?.method ?? 'GET', path = url.pathname.slice(root.length)
        if (path === '/tasks/settings') return Response.json({ enabled: true, goals: true })
        if (method !== 'GET') {
          const body = JSON.parse(String(init?.body ?? '{}'))
          state.writes.push(method + ' ' + path + ' ' + (body.title ?? body.status ?? body.action ?? ''))
          state.rev++
          if (path === '/goals') state.goals.push({ ...body, id: 'goal-new', rev: 1 })
          else if (path === '/goals/launch') Object.assign(state.goals[0], body, { rev: body.rev + 1 })
          else if (path === '/tasks/3') Object.assign(state.task, body, { rev: body.rev + 1 })
          else if (path === '/tasks/offers/plan') state.offers = []
          else throw Error('Unexpected fictional write ' + path)
          return Response.json({})
        }
        if (path !== '/tasks') throw Error('Unexpected fictional Tasks route ' + path)
        return Response.json({ rev: state.rev, settings: { enabled: true, goals: true }, goal_bots: true,
          goals: state.goals, offers: state.offers, tasks: [state.task] })
      }
    }, { origin: base, goal: goal('Spring launch', 'The archive collection'), offer: offer('Archive launch plan') })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Archive' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find(window => window !== page)!
    await jasper(remote)
    await expect.poll(() => remote.evaluate(() => window.hq.call('host', undefined).then(host => host.remoteTasks))).toBe(true)
    return { fixture, remote, close }
  } catch (error) { close(); throw error }
}
async function openTasks(page: Page) {
  await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
  await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Tasks', exact: true }).click()
  return page.getByRole('main', { name: 'Tasks', exact: true })
}
const openGoals = (page: Page) => page.getByRole('button', { name: 'Goals', exact: true }).click()

test('All Gateways Goals keeps each gateway’s goals apart and writes only to the owner', async ({ hq: { app, page, resize } }) => {
  test.setTimeout(180000)
  await app.evaluate((_, { goal, offer }) => { (globalThis as any).fixtureGoals = { goals: [goal], offers: [offer], writes: [] } },
    { goal: goal('Spring launch', 'The studio collection'), offer: offer('Studio launch plan') })
  const peer = await archiveGoals(app, page)
  const local = () => app.evaluate(() => (globalThis as any).fixtureGoals.writes.length as number)
  const remote = () => app.evaluate(() => (globalThis as any).archiveGoals.writes as string[])
  try {
    await jasper(page)
    await resize(1440, 900)
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    const panel = await openTasks(page)
    // One gateway: Goals as it always was.
    await openGoals(page)
    await expect(panel.getByText('Spring launch', { exact: true })).toHaveCount(1)
    await expect(panel.locator('.combined-goals')).toHaveCount(0)
    await capture(page, 'goals-one-gateway')
    await panel.getByRole('button', { name: 'Tasks', exact: true }).click()
    await allGateways(page, true)
    await openGoals(page)
    const own = panel.getByRole('region', { name: 'Goals on This Mac', exact: true })
    const archive = panel.getByRole('region', { name: 'Goals on Archive', exact: true })
    await expect(own.getByRole('button', { name: /Spring launch.*studio collection/ })).toBeVisible()
    await expect(archive.getByRole('button', { name: /Spring launch.*archive collection/ })).toBeVisible()
    await capture(page, 'goals-all-gateways')

    // Status and progress of Archive's goal.
    await archive.getByRole('button', { name: /Spring launch/ }).click()
    await expect(panel.getByRole('button', { name: 'Ask for a plan' })).toHaveCount(0)
    await expect(panel.getByRole('button', { name: 'Open on Archive' })).toBeVisible()
    await capture(page, 'goals-detail')
    await panel.getByLabel('Goal status').selectOption('paused')
    await panel.getByLabel('Complete milestone Approve the samples').check()
    await panel.getByRole('button', { name: 'Save goal' }).click()
    await expect(archive.getByRole('button', { name: /Spring launch/ })).toBeVisible()
    expect(await remote()).toEqual(['PATCH /goals/launch Spring launch'])
    // A contributing task.
    await archive.getByRole('button', { name: /Spring launch/ }).click()
    await panel.getByRole('button', { name: 'Complete Archive sample review' }).click()
    await expect(panel.getByRole('button', { name: 'Reopen Archive sample review' })).toBeVisible()
    expect((await remote()).at(-1)).toBe('PATCH /tasks/3 done')
    await panel.getByRole('button', { name: 'Back to goals' }).click()

    // A new goal names its gateway: none is chosen beforehand.
    await panel.getByRole('button', { name: 'New goal' }).click()
    const gateway = panel.getByLabel('Gateway', { exact: true })
    await expect(gateway).toHaveValue('')
    await panel.getByLabel('Goal title').fill('Summer samples')
    await expect(panel.getByRole('button', { name: 'Save goal' })).toBeDisabled()
    await gateway.selectOption({ label: 'This Mac' })
    await gateway.selectOption({ label: 'Archive' })
    await expect(panel.getByLabel('Goal title')).toHaveValue('Summer samples')
    await capture(page, 'goals-new')
    await panel.getByRole('button', { name: 'Save goal' }).click()
    await expect(archive.getByRole('button', { name: /Summer samples/ })).toBeVisible()
    await expect(own.getByRole('button', { name: /Summer samples/ })).toHaveCount(0)
    expect((await remote()).at(-1)).toBe('POST /goals Summer samples')

    // A proposal is answered on its own gateway.
    await panel.getByRole('button', { name: 'Review proposals' }).click()
    const proposals = panel.getByRole('region', { name: 'Proposals on Archive', exact: true })
    await expect(panel.getByRole('region', { name: 'Proposals on This Mac', exact: true })).toContainText('Two steps remain.')
    await capture(page, 'goals-proposals')
    await proposals.getByRole('button', { name: 'Accept proposal' }).click()
    await expect(proposals.getByRole('button', { name: 'Accept proposal' })).toHaveCount(0)
    expect((await remote()).at(-1)).toBe('POST /tasks/offers/plan accept')
    expect(await local()).toBe(0)
    await panel.locator('.combined-goals').getByRole('button', { name: 'Tasks', exact: true }).click()

    // This window's own goal is saved here only.
    const before = (await remote()).length
    await openGoals(page)
    await own.getByRole('button', { name: /Spring launch/ }).click()
    await panel.getByLabel('Why this matters').fill('The studio spring collection')
    await panel.getByRole('button', { name: 'Save goal' }).click()
    await expect(own.getByRole('button', { name: /studio spring collection/ })).toBeVisible()
    expect(await local()).toBe(1)
    expect(await remote()).toHaveLength(before)

    // Archive's Goals page opens in Archive's window.
    await archive.getByRole('button', { name: /Summer samples/ }).click()
    await panel.getByRole('button', { name: 'Open on Archive' }).click()
    await expect(peer.remote.getByRole('heading', { name: 'Goals', exact: true })).toBeVisible()

    // Offline: one status line, no old goals, and the open editor leaves.
    await app.evaluate(() => { (globalThis as any).archiveGoals.mode = 'offline' })
    await panel.getByRole('button', { name: 'Refresh combined tasks' }).click()
    await expect(panel.getByRole('alert')).toHaveText('This goal’s gateway is no longer available.')
    await expect(panel.getByLabel('Goal title')).toHaveCount(0)
    await panel.locator('.combined-goals').getByRole('button', { name: 'Goals', exact: true }).click()
    await expect(archive.getByRole('status')).toContainText('Offline')
    await expect(archive.getByRole('button', { name: /Spring launch|Summer samples/ })).toHaveCount(0)
    await expect(own.getByRole('button', { name: /Spring launch/ })).toBeVisible()
    await capture(page, 'goals-one-offline')
  } finally { peer.close() }
})
