import type { Page } from '@playwright/test'
import { test, expect, jasper, otherChats, type Fixture } from './support/fixture'

test.use({ withAgent: true })

function chat(server: Fixture, id: string, title: string) {
  server.threads.set(id, [{ row_id: 1, role: 'assistant', text: title + ' is ready.' }])
  server.titles.set(id, title)
}
const under = (page: Page, name = 'Jasper') => page.getByRole('group', { name: 'Chats under ' + name })
const item = (page: Page, name: string) => page.getByRole('menuitem', { name, exact: true })
async function drawerMenu(page: Page, title: string) {
  if (!(await otherChats(page).isVisible()))
    await page.getByRole('button', { name: 'Other chats with Jasper' }).click()
  await otherChats(page).getByRole('button', { name: new RegExp(title) }).first().click({ button: 'right' })
  await expect(item(page, 'Rename chat')).toBeVisible()
}
async function saveShortcut(page: Page, id: string, extra: Record<string, unknown> = {}) {
  await page.evaluate(([id, extra]) => {
    const p = JSON.parse(localStorage.getItem('hq.settings') ?? '{}')
    localStorage.setItem('hq.settings', JSON.stringify({
      ...p, ...(extra as object),
      sessionPrefs: { ...p.sessionPrefs, botChatShortcuts: [{ profile: 'jasper', id }] },
    }))
  }, [id, extra] as const)
  await page.reload()
}

test('Pin chat lists the chat under its Bot by default and Unpin chat removes it', async ({ hq: { page, server } }) => {
  chat(server, 'jasper-poster', 'Poster review')
  await jasper(page)
  await expect(under(page)).toHaveCount(0)
  await drawerMenu(page, 'Poster review')
  await expect(page.getByRole('menuitem', { name: /Show under|from under/ })).toHaveCount(0)
  await item(page, 'Pin chat').click()
  await expect(under(page)).toContainText('Poster review')
  await under(page).getByRole('button', { name: 'Poster review' }).click({ button: 'right' })
  await expect(page.getByRole('menuitem', { name: /Show under|from under/ })).toHaveCount(0)
  await item(page, 'Unpin chat').click()
  await expect(under(page)).toHaveCount(0)
})

test('a chat added with Show under stays, and Unpin chat removes it without writing a pin', async ({ hq: { page, server } }) => {
  chat(server, 'jasper-notes', 'Garden notes')
  await jasper(page)
  await saveShortcut(page, 'jasper-notes')
  await expect(under(page)).toContainText('Garden notes')
  expect(server.pinnedSessions.size).toBe(0)
  await under(page).getByRole('button', { name: 'Garden notes' }).click({ button: 'right' })
  await expect(item(page, 'Pin chat')).toHaveCount(0)
  await item(page, 'Unpin chat').click()
  await expect(under(page)).toHaveCount(0)
  expect(server.calls.filter((c) => c.method === 'session.mutate')).toHaveLength(0)
})

test('Unpin chat on a saved chat that is also pinned removes both', async ({ hq: { page, server } }) => {
  chat(server, 'jasper-notes', 'Garden notes')
  server.pinnedSessions.add('jasper-notes')
  await jasper(page)
  await saveShortcut(page, 'jasper-notes')
  await under(page).getByRole('button', { name: 'Garden notes' }).click({ button: 'right' })
  await item(page, 'Unpin chat').click()
  await expect(under(page)).toHaveCount(0)
  await expect.poll(() => server.pinnedSessions.size).toBe(0)
})

test('more than five pins, including ones past the first page, show without changing Faces or polling', async ({ hq: { page, server } }) => {
  for (let i = 0; i < 60; i++) chat(server, 'jasper-' + String(i).padStart(2, '0'), 'Sample chat ' + String(i).padStart(2, '0'))
  for (const i of [0, 1, 2, 3, 4, 5, 57]) server.pinnedSessions.add('jasper-' + String(i).padStart(2, '0'))
  await jasper(page)
  await page.reload()
  await expect(under(page)).toContainText('Sample chat 57')
  await expect(under(page).getByRole('button', { name: /^Sample chat/ })).toHaveCount(7)
  const older = () => server.calls.filter((c) => c.method === 'session.list' && c.params.cursor).length
  const read = older()
  expect(read).toBeLessThanOrEqual(10)
  await page.waitForTimeout(3000)
  expect(older()).toBe(read)
})

test('pinning a chat leaves pinned Faces as they are', async ({ hq: { page, server } }) => {
  chat(server, 'jasper-poster', 'Poster review')
  await jasper(page)
  const faces = await page.locator('.pin-grid').count()
  await drawerMenu(page, 'Poster review')
  await item(page, 'Pin chat').click()
  await expect.poll(() => server.pinnedSessions.has('jasper-poster')).toBe(true)
  await expect(page.locator('.pin-grid')).toHaveCount(faces)
  await expect(page.locator('.pin-rows')).toHaveCount(0)
})


// The sidebar's cost. Counts are list reads, without the main-chat title lookup.
const lists = (server: Fixture) => server.calls.filter((c) => c.method === 'session.list' && !c.params.title)
function tenBots(server: Fixture) {
  server.profiles.splice(10)
  for (const p of server.profiles) for (const n of [1, 2]) chat(server, p.name + '-side' + n, 'Sample ' + n)
}
const change = (server: Fixture, name = 'jasper') => server.send(name, name + '-main', 'sessions.changed', {})

test('ten Bots with no pins cost one list read each, and a change reads only its own Bot', async ({ hq: { page, server } }) => {
  tenBots(server)
  await page.waitForTimeout(3000)
  const start = lists(server).length
  await page.reload()
  await jasper(page)
  await page.waitForTimeout(5000)
  const load = lists(server).slice(start)
  // One saved-chat read for each Bot shown as a row. Only the chats opened here
  // (the Main Bot, then Jasper) also read their full lists for the tab strip.
  const others = load.filter((c) => !['default', 'jasper'].includes(c.profile))
  expect(others.every((c) => c.params.scope === 'stored' && !c.params.cursor)).toBe(true)
  expect(new Set(others.map((c) => c.profile)).size).toBe(others.length)
  expect(load.length).toBeLessThanOrEqual(12)
  await expect(page.locator('.bot-children')).toHaveCount(0)
  change(server)
  await page.waitForTimeout(3000)
  const after = lists(server).slice(start + load.length)
  expect(after.length).toBeLessThanOrEqual(4)
  expect(after.filter((c) => c.profile !== 'jasper')).toEqual([])
  const settled = lists(server).length
  await page.waitForTimeout(5000)
  expect(lists(server)).toHaveLength(settled)
})

// Holds every saved-chat list read until released.
function hold(server: Fixture) {
  const answer = server.answer.bind(server)
  const waiting: (() => void)[] = []
  server.answer = (profile, method, params) =>
    method === 'session.list' && !params.title && params.scope !== 'live'
      ? new Promise((done) => waiting.push(() => done(answer(profile, method, params))))
      : answer(profile, method, params)
  return { waiting, release: () => { server.answer = answer; waiting.splice(0).forEach((run) => run()) } }
}

test('a chat opens at once while pin reads hang, two at a time and without an error', async ({ hq: { page, server, app } }) => {
  server.pinnedSessions.add('jasper-side1')
  tenBots(server)
  // The first window's own reads must be over before the counting starts.
  await page.reload()
  await jasper(page)
  await expect(under(page)).toContainText('Sample 1')
  await page.waitForTimeout(3000)
  const held = hold(server)
  // A directory read without a scope is the pin fallback's alone.
  await app.evaluate(({ ipcMain }) => {
    const handlers = (ipcMain as unknown as { _invokeHandlers: Map<string, Function> })._invokeHandlers
    const inner = handlers.get('hq:call')!
    ;(globalThis as { pinReads?: number }).pinReads = 0
    handlers.set('hq:call', (event: unknown, key: string, q: { scope?: string }) => {
      if (key === 'sessions' && !q.scope) (globalThis as { pinReads?: number }).pinReads!++
      return inner(event, key, q)
    })
  })
  await page.reload()
  await jasper(page)
  // After 1.5 s a slow read is answered from the saved copy, which frees its slot.
  await page.waitForTimeout(800)
  expect(await app.evaluate(() => (globalThis as { pinReads?: number }).pinReads)).toBe(2)
  expect(held.waiting.length).toBeGreaterThan(0)
  await expect(page.locator('#bot-list [role="alert"]')).toHaveCount(0)
  held.release()
  await expect(under(page)).toContainText('Sample 1')
})

test('a slow or failed read keeps the pins already shown, and a pin from another device appears on refresh', async ({ hq: { page, server } }) => {
  server.pinnedSessions.add('jasper-side1')
  tenBots(server)
  await page.reload()
  await jasper(page)
  await expect(under(page)).toContainText('Sample 1')
  const answer = server.answer.bind(server)
  server.answer = (profile, method, params) => {
    if (method === 'session.list' && !params.title) throw Error('Session service unavailable')
    return answer(profile, method, params)
  }
  change(server)
  await page.waitForTimeout(2000)
  await expect(under(page)).toContainText('Sample 1')
  await expect(page.locator('#bot-list [role="alert"]')).toHaveCount(0)
  server.answer = answer
  server.pinnedSessions.add('jasper-side2')
  change(server)
  await expect(under(page)).toContainText('Sample 2')
  server.pinnedSessions.delete('jasper-side1')
  change(server)
  await expect(under(page)).not.toContainText('Sample 1')
})

test('another account or a signed-out gateway never shows the previous pins', async ({ hq: { page, server } }) => {
  chat(server, 'jasper-poster', 'Poster review')
  server.pinnedSessions.add('jasper-poster')
  await jasper(page)
  await page.reload()
  await jasper(page)
  await expect(under(page)).toContainText('Poster review')
  const held = hold(server)
  server.pinnedSessions.delete('jasper-poster')
  server.send('jasper', 'jasper-main', 'accounts.changed', {})
  await expect(under(page)).toHaveCount(0)
  held.release()
  await page.waitForTimeout(1500)
  await expect(under(page)).toHaveCount(0)
})
