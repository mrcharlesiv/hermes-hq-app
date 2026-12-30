import { test, expect, Fixture, jasper } from './support/fixture'
import { base, installStudio } from './support/studio'
import type { ElectronApplication, Page } from '@playwright/test'
import { mkdir, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'

test.skip(process.platform === 'linux', 'Combined Tasks is a Mac and Windows stage.')
test.use({ withTasks: 'sample', visualReferences: true, visualScale: 2 })
async function capture(page: Page, name: string) {
  if (process.env.HQ_TASKS_PANEL_EVIDENCE !== '1') return
  const folder = resolve('../../tasks-panel-evidence')
  await mkdir(folder, { recursive: true })
  for (const colorScheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
    await expect(page.locator('html')).toHaveAttribute('data-theme', colorScheme)
    await page.mouse.move(2, 2)
    await page.screenshot({ path: resolve(folder, name + '-' + colorScheme + '.png') })
  }
}
const origins = [base, 'https://workshop.example.invalid:10000']
const names = ['Archive', 'Workshop']

async function peers(app: ElectronApplication, page: Page) {
  const fixtures: Fixture[] = [], windows: Page[] = []
  const close = () => { for (const fixture of fixtures) {
    for (const socket of fixture.gateway.clients) socket.terminate()
    fixture.gateway.close()
  } }
  // The two owner windows run real clocks. Finish their staggered sidebar
  // and reminder reads before measuring the combined panel's wire budget.
  await app.evaluate(({ ipcMain }) => {
    const handlers = (ipcMain as any)._invokeHandlers, original = handlers.get('hq:call')
    const settled = new Map<number, Set<string>>()
    ;(globalThis as any).taskStartup = settled
    handlers.set('hq:call', async (event: Electron.IpcMainInvokeEvent, key: string, payload: unknown) => {
      const answer = await original(event, key, payload)
      if (key === 'taskChatIndex' || key === 'taskReminders') {
        const id = event.sender.id
        if (!settled.has(id)) settled.set(id, new Set())
        settled.get(id)!.add(key)
      }
      return answer
    })
  })
  try { for (let i = 0; i < origins.length; i++) {
    const fixture = new Fixture()
    fixtures.push(fixture)
    await installStudio(app, fixture, false, origins[i])
    await app.evaluate((_, { origin, name }) => {
      const global = globalThis as any
      global.studioAttempts = 1
      global.combinedFixture ??= {}
      const state: { mode: string; reads: number; writes: number; release?: () => void } =
        global.combinedFixture[name] = { mode: 'online', reads: 0, writes: 0 }
      const previous = globalThis.fetch
      globalThis.fetch = async (input, init) => {
        const url = new URL(input instanceof Request ? input.url : input)
        const root = '/api/plugins/hermes-hq-push/tasks'
        if (url.origin !== origin || !url.pathname.startsWith(root)) return previous(input, init)
        if (new Headers(init?.headers).get('authorization') !== 'Bearer fixture-access') throw Error('Wrong Tasks owner')
        if (init?.method !== 'GET') { state.writes++; throw Error('Combined Tasks must not write') }
        if (url.pathname === root + '/settings') return Response.json({ enabled: true })
        if (url.pathname !== root) throw Error('Unexpected fictional Tasks route')
        state.reads++
        if (state.mode === 'offline') throw Error('Fictional gateway offline')
        if (state.mode === 'denied') return new Response(null, { status: 401 })
        if (state.mode === 'addon') return new Response(null, { status: 404 })
        if (state.mode === 'slow') await new Promise<void>(release => { state.release = release })
        return Response.json({ rev: 8, settings: { enabled: state.mode !== 'disabled' },
          sections: [{ id: 'design', name: 'Design' }], tasks: [
            { id: '2', rev: 3, title: name + ' sample review', status: 'needs_you', who: 'together', bot: 'jasper',
              section: 'design', notes: name + ' notes', status_note: 'Which sample should go first?', priority: 2 },
          ] })
      }
    }, { origin: origins[i], name: names[i] })
    await page.evaluate(({ address, name }) => window.hq.call('gatewayAdd', { address, name }), { address: origins[i], name: names[i] })
    await expect.poll(() => app.windows().length).toBe(i + 2)
    const remote = app.windows().find(window => window !== page && !windows.includes(window))!
    windows.push(remote)
    await jasper(remote)
    await expect.poll(() => remote.evaluate(() => window.hq.call('host', undefined).then(host => host.remoteTasks))).toBe(true)
  }
  for (const remote of windows) {
    const owner = await app.browserWindow(remote)
    try {
      await expect.poll(() => owner.evaluate(w => (globalThis as any).taskStartup.get(w.webContents.id)?.size)).toBe(2)
    } finally { await owner.dispose() }
  }
  } catch (error) { close(); throw error }
  return { fixtures, windows, close }
}
async function openTasks(page: Page) {
  const rail = page.getByRole('navigation', { name: 'Workspace' })
  await rail.getByRole('button', { name: 'More', exact: true }).click()
  const more = page.getByRole('group', { name: 'More destinations' })
  await more.getByRole('button', { name: 'Pin Tasks', exact: true }).click()
  await more.getByRole('button', { name: 'Tasks', exact: true }).click()
  return { rail, panel: page.getByRole('main', { name: 'Tasks', exact: true }) }
}
async function allGateways(page: Page, presentation: boolean) {
  await page.evaluate(async presentation => {
    await window.hq.call('gatewayTabs', { enabled: true })
    await window.hq.call('gatewayTabs', { presentation })
  }, presentation)
}

// The full route uses the real WorkPage, Tasks rows, owner leases and IPC.
// Only the two authenticated fictional gateways' HTTP/WebSocket endpoints are fake.
test('All Gateways Tasks combines three owners, isolates failures, and preserves single-gateway behavior', async ({ hq: { app, page, resize } }, info) => {
  test.setTimeout(120000)
  const connected = await peers(app, page)
  try {
    await jasper(page)
    await page.locator('#composer').fill('Keep the local review draft')
    await resize(1440, 900)
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    const { rail, panel } = await openTasks(page)
    await expect(panel.getByText('Choose the finish for the prototype', { exact: true })).toBeVisible()
    await expect(panel.getByRole('button', { name: /Task sources/ })).toHaveCount(0)
    // Merely enabling shared participation must not combine Tasks.
    await allGateways(page, false)
    await expect(panel.locator('.combined-tasks')).toHaveCount(0)
    expect(await page.evaluate(() => window.hq.call('combinedTaskSources', undefined))).toEqual([])
    const baseline = await app.evaluate(() => Object.values((globalThis as any).combinedFixture).map((s: any) => s.reads))
    await allGateways(page, true)
    const local = panel.getByRole('region', { name: 'Tasks on This Mac', exact: true })
    const archive = panel.getByRole('region', { name: 'Tasks on Archive', exact: true })
    const workshop = panel.getByRole('region', { name: 'Tasks on Workshop', exact: true })
    await expect(local.getByText('Choose the finish for the prototype', { exact: true })).toBeVisible()
    await expect(archive.getByText('Archive sample review', { exact: true })).toBeVisible()
    await expect(workshop.getByText('Workshop sample review', { exact: true })).toBeVisible()
    await expect(panel.getByRole('status').first()).toHaveText('3 of 3 gateways · Read only')
    expect(await app.evaluate(() => Object.values((globalThis as any).combinedFixture).map((s: any) => s.reads))).toEqual(baseline.map(n => n + 1))
    const quiet = await app.evaluate(({ BrowserWindow }) => ({
      loaded: process.env.Q_ELECTRON_QUIET_LOADED === '1', electron: process.versions.electron,
      windows: BrowserWindow.getAllWindows().map(window => ({ opacity: window.getOpacity(), focusable: window.isFocusable(), focused: window.isFocused() })),
    }))
    if (quiet.loaded) for (const window of quiet.windows) expect(window).toEqual({ opacity: 0, focusable: false, focused: false })
    await writeFile(info.outputPath('quiet-runtime.json'), JSON.stringify(quiet, null, 2))
    if (process.env.HQ_COMBINED_TASKS_EVIDENCE === '1') {
      await mkdir(resolve('../build/combined-tasks-evidence'), { recursive: true })
      await writeFile(resolve('../build/combined-tasks-evidence/quiet-runtime.json'), JSON.stringify(quiet, null, 2))
    }
    await expect(panel.getByRole('button', { name: /^Complete / })).toHaveCount(0)
    await expect(panel.getByLabel('Task title', { exact: true })).toHaveCount(0)
    const screenshot = async (name: string) => {
      await page.mouse.move(4, 4)
      await page.screenshot({ path: info.outputPath(name + '.png'), scale: 'css' })
      if (process.env.HQ_COMBINED_TASKS_EVIDENCE === '1') {
        const folder = resolve('../build/combined-tasks-evidence')
        await mkdir(folder, { recursive: true })
        await page.screenshot({ path: resolve(folder, name + '.png'), scale: 'css' })
      }
    }
    await screenshot('today-full-list')
    const search = panel.getByRole('searchbox', { name: 'Search combined tasks' })
    await search.fill('review')
    await screenshot('all-online')
    await page.emulateMedia({ colorScheme: 'dark', reducedMotion: 'reduce', contrast: 'more' })
    await screenshot('dark')
    await search.fill('')
    const picker = panel.getByRole('button', { name: 'Task sources, Combined Tasks' })
    await picker.press('Enter')
    await page.getByRole('menu').press('Escape')
    await expect(picker).toBeFocused()
    const refresh = () => panel.getByRole('button', { name: 'Refresh combined tasks' }).click()
    await app.evaluate(() => { (globalThis as any).combinedFixture.Archive.mode = 'slow' })
    await refresh()
    await expect(workshop.getByRole('button', { name: /Open Workshop sample review/ })).toBeEnabled()
    await expect(local.getByText('Choose the finish for the prototype', { exact: true })).toBeVisible()
    await expect(archive.getByRole('status')).toContainText('Taking longer than expected', { timeout: 10000 })
    await expect(archive.locator('.task-row')).toHaveCount(0)
    const slowCount = await app.evaluate(() => (globalThis as any).combinedFixture.Archive.reads)
    await archive.getByRole('button', { name: 'Retry' }).click()
    expect(await app.evaluate(() => (globalThis as any).combinedFixture.Archive.reads)).toBe(slowCount)
    await app.evaluate(() => { const s = (globalThis as any).combinedFixture.Archive; s.mode = 'online'; s.release() })
    await expect(archive.getByText('Archive sample review', { exact: true })).toBeVisible()
    for (const [mode, text] of [['denied', 'Sign in again or request access'], ['disabled', 'Tasks is off'], ['addon', 'Install or update the HQ add-on'], ['offline', 'Offline']]) {
      await app.evaluate((_, mode) => { (globalThis as any).combinedFixture.Archive.mode = mode }, mode)
      await refresh()
      await expect(archive.getByRole('status')).toHaveText(new RegExp(text))
      await expect(archive.locator('.task-row')).toHaveCount(0)
      await expect(workshop.getByText('Workshop sample review', { exact: true })).toBeVisible()
    }
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    await search.fill('review')
    await screenshot('one-offline')
    const session = await page.context().newCDPSession(page)
    await session.send('Emulation.clearDeviceMetricsOverride')
    await resize(520, 500)
    await expect.poll(() => page.evaluate(() => innerWidth)).toBe(520)
    await screenshot('narrow-top')
    await archive.getByRole('status').scrollIntoViewIfNeeded()
    await screenshot('narrow')
    expect(await panel.evaluate(element => element.scrollWidth - element.clientWidth)).toBe(0)
    await session.send('Emulation.clearDeviceMetricsOverride')
    await resize(1440, 900)
    await search.fill('')
    // Refresh does not replace the identity of unchanged rows.
    await app.evaluate(() => { (globalThis as any).combinedFixture.Archive.mode = 'online' })
    await refresh()
    const task = archive.getByRole('button', { name: /Open Archive sample review.*Archive/ })
    await expect(task).toBeVisible()
    const retained = await task.elementHandle()
    await refresh()
    await expect(task).toBeEnabled()
    expect(await task.evaluate((element, old) => element === old, retained)).toBe(true)
    await retained?.dispose()
    await task.click()
    const detail = connected.windows[0].getByRole('main', { name: 'Tasks', exact: true })
    await expect(detail.getByLabel('Task title', { exact: true })).toHaveValue('Archive sample review')
    await connected.windows[0].screenshot({ path: info.outputPath('owner-detail.png'), scale: 'css' })
    await expect(detail.getByLabel('Notes')).toHaveValue('Archive notes')
    await expect(page.locator('#composer')).toHaveValue('Keep the local review draft')
    expect(await app.evaluate(() => Object.values((globalThis as any).combinedFixture).map((s: any) => s.writes))).toEqual([0, 0])
    // A closed window is not a background Tasks permission.
    const closedReads = await app.evaluate(() => (globalThis as any).combinedFixture.Workshop.reads)
    await connected.windows[1].close()
    await expect(workshop.getByRole('status')).toContainText('Offline', { timeout: 2000 })
    expect(await app.evaluate(() => (globalThis as any).combinedFixture.Workshop.reads)).toBe(closedReads)
    await refresh()
    await expect(workshop.getByRole('status')).toContainText('Offline')
    await expect(archive.getByText('Archive sample review', { exact: true })).toBeVisible()
    // This window's own task opens in the panel, with a way back to all gateways.
    await local.getByRole('button', { name: /Choose the finish for the prototype/ }).click()
    await expect(panel.getByRole('complementary', { name: 'Task details' })).toBeVisible()
    await capture(page, '5-all-gateways-task')
    await panel.getByRole('button', { name: 'Back to All Gateways' }).click()
    await expect(local.getByText('Choose the finish for the prototype', { exact: true })).toBeVisible()
    await capture(page, '5-all-gateways-list')
    // Leaving the window mode restores the existing local Tasks editor.
    const [oldOffer] = await page.evaluate(() => window.hq.call('combinedTaskSources', undefined))
    await allGateways(page, false)
    await expect(panel.locator('.combined-tasks')).toHaveCount(0)
    await expect(panel.getByRole('button', { name: /Task sources/ })).toHaveCount(0)
    await expect(panel.getByText('Choose the finish for the prototype', { exact: true })).toBeVisible()
    const stale = await page.evaluate(token => window.hq.call('combinedTaskRead', { token })
      .then(result => result.state, () => 'refused'), oldOffer.token)
    expect(['unavailable', 'refused']).toContain(stale)
    expect(await page.evaluate(() => window.hq.call('combinedTaskSources', undefined))).toEqual([])
    await rail.getByRole('button', { name: 'Chat', exact: true }).click()
    await expect(page.locator('#composer')).toHaveValue('Keep the local review draft')
  } finally { connected.close() }
})

test('three gateways over five simulated minutes have no Tasks polling and bounded event reads', async ({ hq: { app, page } }, info) => {
  test.setTimeout(120000)
  const connected = await peers(app, page)
  try {
    await jasper(page)
    await allGateways(page, true)
    await page.clock.install()
    // The installed clock is already running during the next protocol turn.
    await page.clock.pauseAt(new Date(Date.now() + 1000))
    await app.evaluate(({ ipcMain }) => {
      const handlers = (ipcMain as any)._invokeHandlers
      const original = handlers.get('hq:call')
      const state: { reads: Record<string, number>; catalogs: number; tokens: Record<string, string>; owners: string[] } =
        (globalThis as any).combinedMeter = { reads: {}, catalogs: 0, tokens: {}, owners: [] }
      ipcMain.removeHandler('hq:call')
      ipcMain.handle('hq:call', async (event, key, payload) => {
        if (key === 'combinedTaskRead') {
          const owner = state.tokens[payload.token]
          state.reads[owner] = (state.reads[owner] ?? 0) + 1
        }
        const answer = await original(event, key, payload)
        if (key === 'combinedTaskSources') {
          state.catalogs++
          state.owners = answer.map((row: { id: string }) => row.id)
          for (const row of answer) state.tokens[row.token] = row.name
        }
        return answer
      })
    })
    const { panel } = await openTasks(page)
    await expect(panel.getByRole('status').first()).toHaveText('3 of 3 gateways · Read only')
    const meter = () => app.evaluate(() => JSON.parse(JSON.stringify((globalThis as any).combinedMeter)))
    const wire = () => app.evaluate(() => Object.fromEntries(Object.entries((globalThis as any).combinedFixture).map(([name, s]: any) => [name, s.reads])))
    const initial = await meter(), initialWire = await wire()
    await page.clock.runFor(300000)
    await expect(panel.getByRole('status').first()).toHaveText('3 of 3 gateways · Read only')
    const idle = await meter(), idleWire = await wire()
    expect(idle.reads).toEqual(initial.reads)
    expect(idleWire).toEqual(initialWire)
    for (let step = 0; step < 20; step++) {
      await app.evaluate(({ BrowserWindow }) => {
        // Broadcasting matches main's real source event; it does not fake any read.
        const owners: string[] = (globalThis as any).combinedMeter.owners
        for (const window of BrowserWindow.getAllWindows()) if (!window.isDestroyed())
          for (let event = 0; event < 100; event++) window.webContents.send('hq:event', { kind: 'combinedTasksChanged', source: owners[event % owners.length] })
      })
      await page.clock.runFor(15000)
      await expect.poll(async () => (await meter()).catalogs).toBe(idle.catalogs + step + 1)
      await expect(panel.getByRole('status').first()).toHaveText('3 of 3 gateways · Read only')
      await expect.poll(async () => (await wire()).Archive).toBe(idleWire.Archive + step + 1)
      await expect.poll(async () => (await wire()).Workshop).toBe(idleWire.Workshop + step + 1)
    }
    const storm = await meter(), stormWire = await wire()
    for (const name of ['This Mac', ...names]) expect(storm.reads[name] - idle.reads[name]).toBe(20)
    const receipt = { simulatedSecondsPerScenario: 300, gateways: 3, initial, initialWire, idle, idleWire, storm, stormWire }
    await writeFile(info.outputPath('request-counts.json'), JSON.stringify(receipt, null, 2))
    if (process.env.HQ_COMBINED_TASKS_EVIDENCE === '1') {
      const folder = resolve('../build/combined-tasks-evidence')
      await mkdir(folder, { recursive: true })
      await writeFile(resolve(folder, 'request-counts.json'), JSON.stringify(receipt, null, 2))
    }
  } finally { connected.close() }
})
