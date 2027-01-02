// A conversation read from another gateway survives its owner window opening,
// closing, reloading and reconnecting. Three fictional gateways own a "Jasper".
import { test, expect, Fixture, jasper } from './support/fixture'
import { base, installStudio } from './support/studio'
import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import type { ElectronApplication, Page } from '@playwright/test'

test.skip(process.platform !== 'darwin', 'All Gateways is a desktop Mac stage.')

const origins = [base, 'https://workshop.example.invalid:10000']
const names = ['Studio', 'Workshop']
const changed = 'This link changed. Reopen the Bot from the list.'
type HQ = { app: ElectronApplication; page: Page; server: Fixture; resize: (w: number, h: number) => Promise<unknown> }

const line = (role: string, text: string, i: number) => ({ role, content: text, id: 'row-' + i, timestamp: 1_700_000_000 + i })

async function setup({ app, page, server, resize }: HQ) {
  const fixtures: Fixture[] = [], windows: Page[] = [], ids: string[] = []
  for (let i = 0; i < origins.length; i++) {
    const fixture = new Fixture()
    fixtures.push(fixture)
    await installStudio(app, fixture, false, origins[i])
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(({ address, name }) => window.hq.call('gatewayAdd', { address, name }), { address: origins[i], name: names[i] })
    await expect.poll(() => app.windows().length).toBe(i + 2)
    const remote = app.windows().find(w => w !== page && !windows.includes(w))!
    windows.push(remote)
    await jasper(remote)
    ids.push(await remote.evaluate(() => window.hq.call('host', undefined).then(h => (h as any).gatewayId as string)))
  }
  await page.reload()
  await jasper(page)
  for (const [i, fixture] of fixtures.entries()) {
    fixture.threads.set('jasper-main', Array.from({ length: 40 }, (_, n) =>
      line(n % 2 ? 'assistant' : 'user', names[i] + ' note ' + n + '. Compare both brass finishes under the same light.', n)) as never)
  }
  await resize(1280, 800)
  await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
  await page.locator('.side-top .page-heading button').click()
  await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()

  const file = join(tmpdir(), 'brass-' + Date.now() + '.txt')
  await writeFile(file, 'Fictional brass sample sizes.')
  await app.evaluate(({ dialog, ipcMain }, path) => {
    dialog.showOpenDialog = (async () => ({ canceled: false, filePaths: [path] })) as never
    const handlers = (ipcMain as any)._invokeHandlers as Map<string, Function>
    const call = handlers.get('hq:call')!
    const log = ((globalThis as any).linkedOpens = [] as any[])
    handlers.set('hq:call', (event: unknown, key: string, payload: any) => {
      if (key === 'linkedChat' && payload?.action === 'open') {
        log.push(payload)
        if ((globalThis as any).failOpen) { (globalThis as any).failOpen = false; return Promise.reject(Error('Gateway list timed out.')) }
      }
      return call(event, key, payload)
    })
  }, file)

  const chat = page.locator('.all-gateway-chat')
  const composer = page.locator('#linked-composer')
  const transcript = chat.locator('.transcript')
  const row = (gateway: string) => page.locator('#bot-list').getByRole('region', { name: gateway, exact: true })
    .getByRole('button', { name: 'Jasper · ' + gateway, exact: true })
  const open = async (gateway: string) => {
    await row(gateway).click()
    await expect(chat.locator('.chat-name')).toContainText(gateway)
    await expect(composer).toBeEnabled()
  }
  const attach = async () => {
    await chat.getByRole('button', { name: 'Attach files', exact: true }).click()
    await expect(chat.locator('.file-chip strong')).toHaveText(/brass-/)
  }
  const opens = () => app.evaluate(() => (globalThis as any).linkedOpens.length as number)
  const submits = () => [server, ...fixtures].map(f => f.calls.filter(c => c.method === 'prompt.submit').length)
  const reveal = async (i: number) => {
    const known = app.windows()
    await page.evaluate(id => window.hq.call('gatewayUse', { id }), ids[i])
    await expect.poll(() => app.windows().length).toBe(known.length + 1)
    windows[i] = app.windows().find(w => !known.includes(w))!
    await expect(windows[i].locator('.message').first()).toBeVisible()
  }
  // The fixture addresses one socket per Bot; a real gateway tells each subscriber.
  const broadcast = (fixture: Fixture) => {
    fixture.sockets.get = () => ({ readyState: 1, send: (data: string) => { for (const c of fixture.gateway.clients) c.send(data) } }) as never
  }
  const close = () => {
    for (const fixture of fixtures) {
      for (const socket of fixture.gateway.clients) socket.terminate()
      fixture.gateway.close()
    }
  }
  return { app, page, server, fixtures, windows, ids, chat, composer, transcript, row, open, attach, opens, submits, reveal, broadcast, close }
}
type Studio = Awaited<ReturnType<typeof setup>>

const events: [string, (s: Studio) => Promise<unknown>, (s: Studio) => Promise<unknown>][] = [
  ['opens', s => s.windows[0].close(), s => s.reveal(0)],
  ['closes', async () => {}, s => s.windows[0].close()],
  ['reloads', async () => {}, async s => { await s.windows[0].reload(); await expect(s.windows[0].locator('.message').first()).toBeVisible() }],
  ['reconnects', async () => {}, async s => { for (const socket of s.fixtures[0].gateway.clients) socket.terminate() }],
]

/** The chat is usable again and no longer says anything went wrong. */
async function resumed(s: Studio) {
  await expect(s.composer).toBeEnabled({ timeout: 20000 })
  await expect(s.chat).not.toContainText(changed)
  await expect(s.chat).not.toContainText('Connecting')
  await expect(s.chat.locator('.chat-name')).toContainText('Studio')
}

for (const [name, arrange, act] of events) {
  test(`idle chat with a draft, a file and a reading place survives when the window ${name}`, async ({ hq }) => {
    test.setTimeout(150000)
    const s = await setup(hq)
    try {
      await arrange(s)
      await s.open('Studio')
      await s.composer.fill('Unsent Studio draft.')
      await s.attach()
      await s.transcript.evaluate(el => { el.scrollTop = Math.round((el.scrollHeight - el.clientHeight) / 2); el.dispatchEvent(new WheelEvent('wheel', { deltaY: -1, bubbles: true })) })
      await s.page.waitForTimeout(400)
      const place = await s.transcript.evaluate(el => el.scrollTop)
      const before = await s.opens()
      await act(s)
      await expect.poll(() => s.opens(), { timeout: 20000 }).toBeGreaterThan(before)
      await resumed(s)
      await expect(s.composer).toHaveValue('Unsent Studio draft.')
      await expect(s.chat.locator('.file-chip strong')).toHaveText(/brass-/)
      await expect(s.transcript).toContainText('Studio note 20.')
      await expect(s.transcript).not.toContainText('Workshop note')
      expect(Math.abs(await s.transcript.evaluate(el => el.scrollTop) - place)).toBeLessThan(40)
      // Settled: no timer keeps asking.
      await s.page.waitForTimeout(1500)
      const settled = await s.opens()
      await s.page.waitForTimeout(2500)
      expect(await s.opens()).toBe(settled)
      expect(settled - before).toBeLessThanOrEqual(4)
      expect(s.submits()).toEqual([0, 0, 0])
      // The kept file still goes to its own gateway, once.
      await s.chat.getByRole('button', { name: 'Send message', exact: true }).click()
      await expect.poll(() => s.submits()).toEqual([0, 1, 0])
    } finally { s.close() }
  })

  test(`a running reply is followed without a second send when the window ${name}`, async ({ hq }) => {
    test.setTimeout(150000)
    const s = await setup(hq)
    try {
      await arrange(s)
      await s.open('Studio')
      await s.composer.fill('please hold')
      await s.composer.press('Enter')
      await expect(s.chat.getByRole('button', { name: 'Stop reply' })).toBeVisible()
      await s.composer.fill('Next question, not sent.')
      const before = await s.opens()
      await act(s)
      await expect.poll(() => s.opens(), { timeout: 20000 }).toBeGreaterThan(before)
      await resumed(s)
      await expect(s.composer).toHaveValue('Next question, not sent.')
      await expect(s.transcript).toContainText('please hold')
      await s.composer.fill('')
      await expect(s.chat.getByRole('button', { name: 'Stop reply' })).toBeVisible()
      await s.page.waitForTimeout(1500)
      s.broadcast(s.fixtures[0])
      s.fixtures[0].complete('jasper', 'The held reply arrived.')
      await expect(s.transcript).toContainText('The held reply arrived.')
      await expect(s.transcript.getByText('The held reply arrived.')).toHaveCount(1)
      expect(s.submits()).toEqual([0, 1, 0])
    } finally { s.close() }
  })
}

test('a chosen history and a new chat are resumed as themselves', async ({ hq }) => {
  test.setTimeout(150000)
  const s = await setup(hq)
  try {
    await s.open('Studio')
    await s.chat.getByRole('button', { name: 'Chats', exact: true }).click()
    await s.chat.getByRole('button', { name: /New chat/ }).click()
    await expect(s.composer).toBeEnabled()
    await s.composer.fill('Draft for a new chat.')
    await s.windows[0].reload()
    await resumed(s)
    await expect(s.chat.locator('.chat-name')).toContainText('New chat')
    await expect(s.composer).toHaveValue('Draft for a new chat.')
    await expect(s.transcript).not.toContainText('Studio note')
  } finally { s.close() }
})

test('a brief reconnect between two online directory reports restores the same chat', async ({ hq }) => {
  const s = await setup(hq)
  try {
    await s.open('Studio')
    await s.composer.fill('Unsent Studio draft.')
    await s.attach()
    // The directory coalesces updates. Leave its last online snapshot in
    // place while the owning window and the conversation reconnect.
    await s.app.evaluate(({ ipcMain }) => {
      const handlers = (ipcMain as any)._invokeHandlers as Map<string, Function>
      const call = handlers.get('hq:call')!
      handlers.set('hq:call', (event: unknown, key: string, payload: any) => {
        if (key === 'gatewayPresence' && payload?.state !== 'online') return
        return call(event, key, payload)
      })
    })
    const before = await s.opens()
    const studio = s.fixtures[0]
    const socket = studio.sockets.get('jasper')!
    for (const client of studio.gateway.clients) client.terminate()
    await expect.poll(() => studio.sockets.get('jasper')?.readyState === 1 &&
      studio.sockets.get('jasper') !== socket, { timeout: 15000 }).toBe(true)
    await expect.poll(s.opens, { timeout: 10000 }).toBeGreaterThan(before)
    await resumed(s)
    await expect(s.composer).toHaveValue('Unsent Studio draft.')
    await expect(s.chat.locator('.file-chip strong')).toHaveText(/brass-/)
    expect(s.submits()).toEqual([0, 0, 0])
    await s.chat.getByRole('button', { name: 'Send message', exact: true }).click()
    await expect.poll(s.submits).toEqual([0, 1, 0])
  } finally { s.close() }
})

test('Try again and Reconnect ask for a new offer', async ({ hq }) => {
  test.setTimeout(150000)
  const s = await setup(hq)
  try {
    await s.app.evaluate(() => { (globalThis as any).failOpen = true })
    await s.row('Studio').click()
    await expect(s.chat).toContainText('Gateway list timed out.')
    await s.chat.getByRole('button', { name: 'Try again', exact: true }).click()
    await resumed(s)
    const offers = await s.app.evaluate(() => (globalThis as any).linkedOpens.map((o: any) => o.browse as string))
    expect(new Set(offers).size).toBe(offers.length)
    // Signing in again is not a window event: it waits for the reader.
    await s.composer.fill('Kept across sign-in.')
    await s.attach()
    await s.app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await installStudio(s.app, s.fixtures[0], false, origins[0])
    await s.app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await s.page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), origins[0])
    const reconnect = s.chat.getByRole('button', { name: 'Reconnect', exact: true })
    await expect(s.composer).toBeDisabled()
    await reconnect.click()
    await resumed(s)
    await expect(s.composer).toHaveValue('Kept across sign-in.')
    await expect(s.chat.locator('.file-chip strong')).toHaveText(/brass-/)
    expect(s.submits()).toEqual([0, 0, 0])
  } finally { s.close() }
})

for (const change of ['removed', 'renamed'] as const) {
  test(`a Bot ${change} while the window reloads is refused and never replaced`, async ({ hq }) => {
    test.setTimeout(150000)
    const s = await setup(hq)
    try {
      await s.open('Studio')
      await s.composer.fill('Only for this Jasper.')
      const fixture = s.fixtures[0]
      if (change === 'removed') fixture.profiles = fixture.profiles.filter(b => b.name !== 'jasper')
      else fixture.profiles.find(b => b.name === 'jasper')!.name = 'jasper-renamed'
      const before = await s.opens()
      await s.windows[0].reload()
      await expect(s.chat).toContainText(changed, { timeout: 20000 })
      await expect(s.composer).toBeDisabled()
      await expect(s.transcript).not.toContainText('Workshop note')
      const again = s.chat.getByRole('button', { name: 'Reconnect', exact: true })
      if (await again.count()) await again.click()
      await expect(s.chat).toContainText(changed)
      await s.page.waitForTimeout(2000)
      expect(await s.opens() - before).toBeLessThanOrEqual(4)
      expect(s.submits()).toEqual([0, 0, 0])
    } finally { s.close() }
  })
}

test('a ready notice during a failed resume reopens the same chat without replay', async ({ hq }) => {
  const s = await setup(hq)
  try {
    await s.open('Studio')
    const draft = 'Check the brass sample.'
    await s.composer.fill(draft)
    await s.app.evaluate(({ ipcMain }) => {
      const handlers = (ipcMain as any)._invokeHandlers as Map<string, Function>
      const call = handlers.get('hq:call')!
      handlers.set('hq:call', (event: Electron.IpcMainInvokeEvent, key: string, q: any) => {
        if (key !== 'linkedChat' || q.action !== 'open' || !q.resume) return call(event, key, q)
        handlers.set('hq:call', call)
        return new Promise((_, reject) => {
          ;(globalThis as any).settleResume = () => {
            event.sender.send('hq:event', { kind: 'linkedChat', token: q.resume,
              view: { rows: [], running: false, disconnected: true, resumable: true, moved: true, ready: true } })
            reject(Error('The previous offer expired.'))
          }
        })
      })
    })
    await s.windows[0].close()
    await expect.poll(() => s.app.evaluate(() => !!(globalThis as any).settleResume)).toBe(true)
    await expect(s.composer).toBeDisabled()
    const before = await s.opens()
    await s.app.evaluate(() => (globalThis as any).settleResume())
    await expect.poll(s.opens).toBeGreaterThan(before)
    await resumed(s)
    await expect(s.composer).toHaveValue(draft)
    expect(s.submits()).toEqual([0, 0, 0])
  } finally { s.close() }
})

test('removing a gateway retires the pane and draft without replay', async ({ hq }) => {
  test.setTimeout(150000)
  const s = await setup(hq)
  try {
    await s.open('Studio')
    await s.windows[0].close()
    await resumed(s)
    const draft = 'A private draft for the removed studio.'
    await s.composer.fill(draft)
    const before = await s.opens()
    await s.page.evaluate(id => window.hq.call('gatewayRemove', { id }), s.ids[0])
    // Withdrawal, unlike a changed chat, also retires the refusal pane.
    await expect(s.page.locator('.all-gateway-chat')).toHaveCount(0)
    await expect(s.composer).toHaveCount(0)
    await expect(s.page.locator('body')).not.toContainText(draft)
    expect(await s.opens()).toBe(before)
  } finally { s.close() }
})

test('a saved linked chat resumes with its draft and file', async ({ hq }) => {
  test.setTimeout(150000)
  const s = await setup(hq)
  try {
    const { page } = s
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio').filter({ hasText: /This Mac|Local Hermes/ }).first().click()
    await page.getByRole('button', { name: 'Search', exact: true }).click()
    await page.getByRole('combobox').fill('Add Bots from gateways')
    await page.getByRole('option').filter({ hasText: 'Add Bots from gateways' }).first().click()
    const picker = page.getByRole('dialog', { name: 'Add Bots from gateways' })
    await picker.getByRole('switch', { name: 'Jasper · @jasper · Studio' }).click()
    await picker.getByRole('button', { name: 'Done', exact: true }).click()
    await page.getByRole('region', { name: 'Linked Bots' }).getByTitle('Jasper · @jasper · Studio').click()
    const dialog = page.getByRole('dialog', { name: 'Jasper · Main chat' })
    const composer = dialog.getByRole('textbox')
    await expect(composer).toBeEnabled()
    await composer.fill('Saved link draft.')
    await dialog.getByRole('button', { name: 'Attach files', exact: true }).click()
    await expect(dialog.locator('.file-chip strong')).toHaveText(/brass-/)
    for (const act of [
      async () => { await s.windows[0].reload(); await expect(s.windows[0].locator('.message').first()).toBeVisible() },
      async () => { await s.windows[0].close() },
    ]) {
      const before = await s.opens()
      await act()
      await expect.poll(() => s.opens(), { timeout: 20000 }).toBeGreaterThan(before)
      await expect(composer).toBeEnabled({ timeout: 20000 })
      await expect(composer).toHaveValue('Saved link draft.')
      await expect(dialog.locator('.file-chip strong')).toHaveText(/brass-/)
    }
    expect(s.submits()).toEqual([0, 0, 0])
  } finally { s.close() }
})
