import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test.use({ withWorkspace: true })

test('check a closed gateway until quit, restore the owning draft and stop on account removal', async ({
  hq: { app, page, server },
}, info) => {
  test.setTimeout(150000)
  const studio = new Fixture()
  try {
    await installStudio(app, studio)
    await app.evaluate(() => {
      ;(globalThis as typeof globalThis & { studioAttempts: number }).studioAttempts = 1
    })
    await jasper(page)
    await page.locator('#composer').fill('This Mac only')
    await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find((w) => w !== page)!
    await jasper(remote)
    await remote.locator('#composer').fill('Keep in Studio')
    const id = await remote.evaluate(async () => (await window.hq.call('gatewayList', undefined)).active)
    const owner = await app.browserWindow(remote)
    await owner.evaluate((win) => win.setSize(520, 500))
    await remote.locator('.place-bar').getByRole('button', { name: 'More' }).click()
    await remote
      .getByRole('group', { name: 'More destinations' })
      .getByRole('button', { name: 'Gateways', exact: true })
      .click()
    const setting = remote.getByRole('switch', { name: 'Check in the background' })
    await expect(setting).toBeEnabled()
    await expect(setting).not.toBeChecked()
    await setting.press('Space')
    await expect(setting).toBeChecked()
    for (const colorScheme of ['light', 'dark'] as const) {
      await remote.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
      await expect(setting).toBeInViewport()
      expect(
        await remote
          .locator('.gateways-dialog .dialog-body')
          .evaluate((el) => el.scrollWidth <= el.clientWidth),
      ).toBe(true)
      await remote.screenshot({
        path: info.outputPath('gateway-check-' + colorScheme + '.png'),
        scale: 'css',
      })
    }
    await remote.keyboard.press('Escape')
    await expect(remote.getByRole('dialog', { name: 'Gateways' })).toBeHidden()
    await expect.poll(() => page.evaluate(() => window.hq.call('gatewayBackground', {}))).toBe(false)
    await remote.close()
    const cached = () =>
      page.evaluate(
        async (id) =>
          (await window.hq.call('gatewayDirectory', { refresh: false })).find((group) => group.id === id),
        id,
      )
    await expect.poll(async () => (await cached())?.state).toBe('online')
    expect((await cached())?.background).toBe(true)
    const remoteCalls = studio.calls.length
    studio.profiles.find((b) => b.name === 'jasper')!.canonical_session = {
      id: 'jasper-main',
      last_active: Date.now() + 60000,
      preview: 'Private Studio message',
    }
    await app.evaluate(({ powerMonitor }) => {
      powerMonitor.emit('resume')
    })
    await expect.poll(async () => (await cached())?.bots.find((b) => b.profile === 'jasper')?.unread).toBe(1)
    expect(JSON.stringify(await cached())).not.toMatch(
      /Private Studio|jasper-main|through|markers|Keep in Studio/,
    )
    // The check reads status and the finished turn. It never opens a chat.
    const reads = studio.calls.slice(remoteCalls).map((c) => c.method)
    expect(reads).toContain('profiles.list')
    const connecting = ['client.capabilities', 'runtime.describe']
    const allowed = [...connecting, 'profiles.list', 'session.active_list', 'session.transcript']
    expect(reads.filter((m) => !allowed.includes(m))).toEqual([])
    await page.evaluate((id) => window.hq.call('gatewayUse', { id, profile: 'jasper' }), id)
    await expect.poll(() => app.windows().length).toBe(2)
    const reopened = app.windows().find((w) => w !== page)!
    await expect(reopened.locator('#composer')).toHaveValue('Keep in Studio', { timeout: 15000 })
    await expect(page.locator('#composer')).toHaveValue('This Mac only')
    expect((await cached())?.background).toBeUndefined()
    expect(await reopened.evaluate(() => window.hq.call('gatewayBackground', {}))).toBe(true)
    await reopened.close()
    await expect.poll(async () => (await cached())?.state).toBe('online')
    await page.evaluate((id) => window.hq.call('gatewayRemove', { id }), id)
    expect(await cached()).toBeUndefined()
    await expect.poll(() => studio.gateway.clients.size).toBe(0)
    expect([...studio.calls, ...server.calls].some((c) => c.method === 'prompt.submit')).toBe(false)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

test('a closed gateway still posts a reply alert, and its click opens that window', async ({
  hq: { app, page },
}) => {
  test.setTimeout(150000)
  const studio = new Fixture()
  type Posted = typeof globalThis & { posted: Electron.Notification[]; studioAttempts: number }
  try {
    await installStudio(app, studio)
    await app.evaluate(({ Notification }) => {
      const state = globalThis as Posted
      state.studioAttempts = 1
      state.posted = []
      Notification.isSupported = () => true
      Notification.prototype.show = function () {
        state.posted.push(this)
      }
    })
    await jasper(page)
    await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find((w) => w !== page)!
    await jasper(remote)
    await remote.evaluate(() => window.hq.call('gatewayBackground', { enabled: true }))
    const before = studio.calls.length
    await remote.close()
    await expect.poll(() => studio.calls.slice(before).some((c) => c.method === 'profiles.list')).toBe(true)
    await page.waitForTimeout(1000)
    studio.profiles.find((b) => b.name === 'jasper')!.canonical_session = {
      id: 'jasper-main',
      last_active: Date.now() + 60000,
      preview: 'Private Studio message',
    }
    await app.evaluate(({ powerMonitor }) => {
      powerMonitor.emit('resume')
    })
    const posted = () => app.evaluate(() => (globalThis as Posted).posted.map((a) => [a.title, a.body]))
    // Previews are off, so the alert does not carry the message.
    await expect.poll(posted, { timeout: 40000 }).toEqual([['Jasper', 'New reply']])
    await app.evaluate(() => (globalThis as Posted).posted[0].emit('click', {} as Electron.Event))
    await expect.poll(() => app.windows().length).toBe(2)
    const reopened = app.windows().find((w) => w !== page)!
    await expect(reopened.locator('.chat-title')).toContainText('Jasper', { timeout: 20000 })
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

test('a gateway window that closes before its page reported still alerts, once for each reply', async ({
  hq: { app, page },
}) => {
  test.setTimeout(150000)
  const studio = new Fixture()
  type Call = (event: Electron.IpcMainInvokeEvent, key: string, payload?: { asked?: string }) => unknown
  type Posted = typeof globalThis & {
    posted: Electron.Notification[]
    studioAttempts: number
    reports: { holdAll: boolean; real: Call }
  }
  const began = Date.now()
  const reply = (minutes: number) => {
    studio.profiles.find((b) => b.name === 'jasper')!.canonical_session = {
      id: 'jasper-main',
      last_active: began + minutes * 60000,
      preview: 'Private Studio message',
    }
    return app.evaluate(({ powerMonitor }) => {
      powerMonitor.emit('resume')
    })
  }
  const posted = () => app.evaluate(() => (globalThis as Posted).posted.map((a) => [a.title, a.body]))
  const one = ['Jasper', 'New reply']
  try {
    await installStudio(app, studio)
    await app.evaluate(({ BrowserWindow, ipcMain, Notification }) => {
      const state = globalThis as Posted
      state.studioAttempts = 1
      state.posted = []
      Notification.isSupported = () => true
      Notification.prototype.show = function () {
        state.posted.push(this)
      }
      // Never deliver a scheduled report. Only an explicit handover can beat close.
      const first = BrowserWindow.getAllWindows()[0].webContents.id
      const handlers = (ipcMain as unknown as { _invokeHandlers: Map<string, Call> })._invokeHandlers
      const real = handlers.get('hq:call')!
      state.reports = { holdAll: false, real }
      handlers.set('hq:call', (event, key, payload) => {
        if (event.sender.id !== first && key === 'gatewayPresence' && (state.reports.holdAll || !payload?.asked))
          return
        return real(event, key, payload)
      })
    })
    await jasper(page)
    await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find((w) => w !== page)!
    await jasper(remote)
    await remote.evaluate(() => window.hq.call('gatewayBackground', { enabled: true }))
    const before = studio.calls.length
    await remote.close()
    await expect.poll(() => studio.calls.slice(before).some((c) => c.method === 'profiles.list')).toBe(true)
    await page.waitForTimeout(1000)
    await reply(1)
    await expect.poll(posted, { timeout: 15000 }).toEqual([one])
    // The alert opens the window. It closes again before this page has reported anything at all.
    await app.evaluate(() => {
      const state = globalThis as Posted
      state.reports.holdAll = true
      state.posted[0].emit('click', {} as Electron.Event)
    })
    await expect.poll(() => app.windows().length).toBe(2)
    const reopened = app.windows().find((w) => w !== page)!
    await expect(reopened.locator('.chat-title')).toContainText('Jasper', { timeout: 20000 })
    const again = studio.calls.length
    await reopened.close()
    await expect.poll(() => studio.calls.slice(again).some((c) => c.method === 'profiles.list')).toBe(true)
    await page.waitForTimeout(1000)
    // Nothing new has arrived, so a wake is not a second alert for the first reply.
    await reply(1)
    await page.waitForTimeout(1500)
    expect(await posted()).toEqual([one])
    await reply(3)
    await expect.poll(posted, { timeout: 15000 }).toEqual([one, one])
    // A removed gateway is no longer checked.
    const id = await page.evaluate(
      async () => (await window.hq.call('gatewayDirectory', { refresh: false })).find((g) => g.background)?.id,
    )
    expect(id).toBeTruthy()
    await page.evaluate((id) => window.hq.call('gatewayRemove', { id: id! }), id)
    await reply(5)
    await page.waitForTimeout(1500)
    expect(await posted()).toEqual([one, one])
  } finally {
    await app
      .evaluate(({ ipcMain }) => {
        const { reports } = globalThis as Posted
        if (!reports?.real) return
        ;(ipcMain as unknown as { _invokeHandlers: Map<string, Call> })._invokeHandlers.set('hq:call', reports.real)
      })
      .catch(() => {})
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

for (const scenario of ['setting', 'focused', 'read elsewhere', 'sign out'] as const)
  test(`closed-window reply respects ${scenario}`, async ({ hq: { app, page, resize } }) => {
    const studio = new Fixture()
    type State = typeof globalThis & {
      studioAttempts: number
      posted: string[]
      viewing: boolean
      through: number
      checked: number
    }
    try {
      await installStudio(app, studio)
      await app.evaluate(({ Notification, powerMonitor }, origin) => {
        const state = globalThis as State
        state.studioAttempts = 1
        state.posted = []
        state.through = state.checked = 0
        Notification.isSupported = () => true
        Notification.prototype.show = function () { state.posted.push(this.body) }
        powerMonitor.getSystemIdleState = () => 'active'
        powerMonitor.emit('user-did-become-active')
        const fetch = globalThis.fetch
        globalThis.fetch = async (input, init) => {
          const url = new URL(input instanceof Request ? input.url : input)
          if (url.origin === origin && url.pathname.includes('/viewing/')) {
            state.viewing = init?.method === 'PUT'
            return Response.json({ ok: true, ttl: 45 })
          }
          if (url.origin === origin && url.pathname === '/api/sessions/jasper-main') {
            if (state.through) state.checked++
            return Response.json({ id: 'jasper-main', profile: 'jasper', last_read_at: state.through, last_active: state.through })
          }
          return fetch(input, init)
        }
      }, base)
      await jasper(page)
      await resize(1300, 840)
      await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
      await expect.poll(() => app.windows().length).toBe(2)
      const remote = app.windows().find((w) => w !== page)!
      await jasper(remote)
      if (scenario === 'read elsewhere') {
        await remote.evaluate(() => {
          const prefs = JSON.parse(localStorage.getItem('hq.settings') || '{}')
          localStorage.setItem('hq.settings', JSON.stringify({ ...prefs, synced: ['sessions'] }))
        })
        await remote.reload()
        await expect(remote.locator('.chat-title')).toContainText('Jasper')
      }
      const id = await remote.evaluate(async () => (await window.hq.call('gatewayList', undefined)).active)
      await remote.evaluate(() => window.hq.call('gatewayBackground', { enabled: true }))
      if (scenario === 'setting') {
        await remote.getByRole('button', { name: 'Search', exact: true }).click()
        const search = remote.getByRole('combobox').first()
        await search.fill('Approval requests')
        await search.press('Enter')
        const toggle = remote.getByRole('switch', { name: 'New replies' })
        await expect(toggle).toBeChecked()
        // Force close before the next batched presence, regardless of machine speed.
        await remote.clock.install()
        await remote.clock.pauseAt(new Date(Date.now() + 1000))
        await toggle.evaluate((button) => (button as HTMLElement).click())
        await expect(toggle).not.toBeChecked()
      }
      const posted = () => app.evaluate(() => (globalThis as State).posted)
      if (scenario === 'sign out') {
        await remote.evaluate(() => window.hq.call('gatewaySignOut', undefined)).catch((error) => {
          if (!remote.isClosed()) throw error
        })
        await expect.poll(() => page.evaluate(async (id) =>
          (await window.hq.call('gatewayList', undefined)).gateways.some((g) => g.id === id), id)).toBe(false)
        await expect.poll(() => studio.gateway.clients.size).toBe(0)
        const before = studio.calls.length
        await app.evaluate(({ powerMonitor }) => { powerMonitor.emit('resume') })
        expect(studio.calls.length).toBe(before)
        expect(await posted()).toEqual([])
        return
      }
      const before = studio.calls.length
      await remote.close()
      await expect.poll(() => studio.calls.slice(before).some((c) => c.method === 'session.active_list')).toBe(true)
      if (scenario === 'focused') {
        await page.evaluate(() => { document.hasFocus = () => true })
        await (await app.browserWindow(page)).evaluate((w) => { w.isFocused = () => true; w.emit('focus') })
        await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
        await page.locator('.side-top .page-heading button').click()
        await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
        await page.locator('#bot-list').getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
        await expect(page.locator('#linked-composer')).toBeEnabled()
        await expect.poll(() => app.evaluate(() => (globalThis as State).viewing)).toBe(true)
      }
      const reply = async (at: number) => {
        const start = studio.calls.length
        studio.profiles.find((b) => b.name === 'jasper')!.canonical_session = {
          id: 'jasper-main', last_active: at, preview: 'Private Studio message',
        }
        await app.evaluate(({ powerMonitor }) => { powerMonitor.emit('resume') })
        await expect.poll(() => studio.calls.slice(start).some((c) => c.method === 'session.transcript' && c.profile === 'jasper')).toBe(true)
      }
      const at = Date.now() + 60000
      if (scenario === 'read elsewhere') await app.evaluate((_, through) => { (globalThis as State).through = through }, at)
      await reply(at)
      if (scenario === 'read elsewhere') await expect.poll(() => app.evaluate(() => (globalThis as State).checked)).toBe(1)
      await page.waitForTimeout(500)
      expect(await posted()).toEqual([])
      if (scenario === 'setting') return
      if (scenario === 'focused') {
        await page.locator('#bot-list').getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
        await expect.poll(() => app.evaluate(() => (globalThis as State).viewing)).toBe(false)
      }
      await reply(at + 60000)
      await expect.poll(posted).toEqual(['New reply'])
    } finally {
      for (const socket of studio.gateway.clients) socket.terminate()
      studio.gateway.close()
    }
  })

test('linked stream and background check deliver the same two replies with one alert each', async ({
  hq: { app, page },
}) => {
  test.setTimeout(150000)
  const studio = new Fixture()
  type Posted = typeof globalThis & { posted: Electron.Notification[]; studioAttempts: number }
  try {
    await installStudio(app, studio)
    await app.evaluate(({ Notification }) => {
      const state = globalThis as Posted
      state.studioAttempts = 1
      state.posted = []
      Notification.isSupported = () => true
      Notification.prototype.show = function () {
        state.posted.push(this)
      }
    })
    await jasper(page)
    await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find((w) => w !== page)!
    await jasper(remote)
    await remote.evaluate(() => window.hq.call('gatewayBackground', { enabled: true }))
    const id = await remote.evaluate(async () => (await window.hq.call('gatewayList', undefined)).active)
    const before = studio.calls.length
    await remote.close()
    await expect.poll(() => studio.calls.slice(before).some((c) => c.method === 'profiles.list')).toBe(true)
    // Keep an admitted stream in the other window without mounting or reading its Chat.
    const token = await page.evaluate(async (id) => {
      const port = window.hq, profile = 'jasper', token = crypto.randomUUID()
      await port.call('linkedBots', { refresh: true })
      await port.call('linkedBots', { refresh: true, source: id })
      await port.call('linkedBots', { change: { id, profile, enabled: true } })
      const opened = await port.call('linkedChat', { action: 'open', token, id, profile, reading: {} })
      if (!opened?.stream) throw new Error('No linked stream')
      const state = window as Window & { sharedRows?: string[] }
      port.listen(event => {
        if (event.kind === 'linkedChat' && event.token === token && event.view.stream === opened.stream)
          state.sharedRows = event.view.rows.map(row => row.text)
      })
      return token
    }, id)
    const posted = () => app.evaluate(() => (globalThis as Posted).posted.map(a => [a.title, a.body]))
    const refresh = () => app.evaluate(({ powerMonitor }) => { powerMonitor.emit('resume') })
    // Fixture.send targets the last connection. A background transcript read
    // opens a different socket, so keep delivering frames to the live one.
    const watching = studio.calls.length
    const stream = studio.sockets.get('jasper')!
    const expected: string[][] = []
    for (const text of ['Quartz tide', 'Amber tide']) {
      const sid = 'jasper-main'
      expect(stream.readyState).toBe(1)
      studio.sockets.set('jasper', stream)
      studio.active.set(sid, `turn-${expected.length}`)
      studio.send('jasper', sid, 'message.start', {})
      studio.complete('jasper', text, sid)
      studio.profiles.find(b => b.name === 'jasper')!.canonical_session = {
        id: sid, last_active: Date.now() + 60000 * (1 + expected.length), preview: text,
      }
      const before = studio.calls.length
      await refresh()
      await expect.poll(() => page.evaluate(() => (window as Window & { sharedRows?: string[] }).sharedRows))
        .toContain(text)
      await expect.poll(() => studio.calls.slice(before).some(c => c.method === 'session.transcript'),
        { timeout: 40000 }).toBe(true)
      expected.push(['Jasper', 'New reply'])
      await expect.poll(posted, { timeout: 40000 }).toEqual(expected)
      await expect(page.getByText(text)).toHaveCount(0)
    }
    const last = studio.calls.length
    await refresh()
    await expect.poll(() => studio.calls.slice(last).some(c => c.method === 'profiles.list'),
      { timeout: 40000 }).toBe(true)
    await page.evaluate(token => window.hq.call('linkedChat', { action: 'close', token }), token)
    expect(await posted()).toEqual(expected)
    expect(studio.calls.slice(watching).filter(c =>
      ['model.options', 'session.stats', 'usage.bars', 'session.account_usage'].includes(c.method))).toEqual([])
    expect(app.windows()).toHaveLength(1)
    expect(studio.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(0)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
