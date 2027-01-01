// A window that saved a compacted chat under the id of its newest segment (the
// id the session list gave before lists named local chats by their root) must
// keep one tab, the pin and the draft once the list reports the root.
import type { ElectronApplication, Page } from '@playwright/test'
import { test, expect, Fixture, jasper, otherChats } from './support/fixture'
import { base, installStudio } from './support/studio'

test.skip(process.platform !== 'darwin', 'Title bar tabs belong to the Mac window')
test.use({ withWorkspace: true })

const tip = 'jasper-notes-2', root = 'local-jasper-notes', title = 'Study notes'
const top = (page: Page) => page.getByRole('tablist', { name: 'Open chats' }).getByRole('tab').filter({ hasText: title })
const strip = (page: Page) => page.locator('.chat-tabs .chat-track button[data-chat]').filter({ hasText: title })
const under = (page: Page) => page.getByRole('group', { name: 'Chats under Jasper' })
const drafts = (page: Page) => page.evaluate(() => Object.fromEntries(Object.keys(localStorage)
  .filter(key => key.startsWith('hq.draft:jasper::') && localStorage.getItem(key) !== '""').map(key => [key.slice(17), JSON.parse(localStorage.getItem(key)!)])))

// One Studio gateway whose list names the chat by its segment until `update`.
// A gateway may still resume the segment id, or answer it with the root.
async function scene(app: ElectronApplication, page: Page, answer: 'the segment' | 'the root', shared = false) {
  const studio = new Fixture()
  studio.threads.set(tip, [{ role: 'user', row_id: 1, text: 'Plan the notes' }, { role: 'assistant', row_id: 2, text: 'The notes are planned.' }])
  studio.titles.set(tip, title)
  let updated = false
  const inner = studio.answer.bind(studio)
  const byRoot = (value: unknown) => JSON.parse(JSON.stringify(value).split(tip).join(root))
  studio.answer = (profile, method, p) => {
    if (profile !== 'jasper' || !updated) return inner(profile, method, p)
    if (method === 'session.list')
      return byRoot(inner(profile, method, typeof p.query === 'string' ? { ...p, query: p.query.split(root).join(tip) } : p))
    if (p.session_id === root) return byRoot(inner(profile, method, { ...p, session_id: tip }))
    if (p.session_id === tip && answer === 'the root' && (method === 'session.resume' || method === 'session.transcript'))
      return byRoot(inner(profile, method, p))
    return inner(profile, method, p)
  }
  await installStudio(app, studio)
  await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
  await app.evaluate((_electron, data) => {
    const g = globalThis as any, before = globalThis.fetch
    g.compacted = { lineage: false, pinned: false, reads: 0 }
    globalThis.fetch = async (input: any, init?: any) => {
      const url = new URL(input instanceof Request ? input.url : input)
      const all = url.pathname === '/api/profiles/sessions'
      if (url.origin !== data.base || !all && url.pathname !== '/api/sessions') return before(input, init)
      const profile = url.searchParams.get('profile') ?? 'default'
      const offset = Number(url.searchParams.get('offset') ?? 0)
      const sessions = [
        { id: 'jasper-main', title: 'Bot Chat', profile: 'jasper', source: 'gui', message_count: 5, started_at: 1_800_000_000, last_active: 1_800_000_500, pinned: false, unread: false },
        { id: data.tip, title: data.title, profile: 'jasper', source: 'gui', message_count: 2, started_at: 1_800_000_100, last_active: 1_800_000_400,
          pinned: g.compacted.pinned, unread: false, ...(g.compacted.lineage ? { _lineage_root_id: data.root } : {}) },
      ].filter((row) => all && profile === 'all' || row.profile === profile)
      if (g.compacted.lineage && sessions.some(row => row.id === data.tip)) g.compacted.reads++
      return Response.json({ total: sessions.length, offset, sessions: sessions.slice(offset) })
    }
  }, { base, tip, root, title })
  await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
  await expect.poll(() => app.windows().length).toBe(2)
  const remote = app.windows().find((w) => w !== page)!
  if (shared) await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
  await jasper(remote)
  return {
    studio, remote, input: remote.locator('#composer'),
    pinned: () => app.evaluate((_electron, now) => { (globalThis as any).compacted.pinned = now }, studio.pinnedSessions.has(tip)),
    // Saved before the update: the list names the chat by its newest segment.
    async save(text = 'Old draft') {
      await remote.getByRole('button', { name: 'Other chats with Jasper' }).click()
      await otherChats(remote).getByRole('button', { name: new RegExp(title) }).first().click()
      await expect(remote.locator('.message')).toHaveCount(2)
      await remote.locator('#composer').fill(text)
    },
    async pin() {
      await strip(remote).click({ button: 'right' })
      await remote.getByRole('menuitem', { name: 'Pin chat', exact: true }).click()
      await expect.poll(() => studio.pinnedSessions.has(tip)).toBe(true)
      await app.evaluate(() => { (globalThis as any).compacted.pinned = true })
    },
    async leave() {
      await remote.locator('.chat-tabs button[data-chat=""]').click()
      await expect(remote.locator('.message')).not.toHaveCount(2)
    },
    // After the update the gateway's own lineage names the same chat by its root.
    async update() {
      updated = true
      await app.evaluate(() => { (globalThis as any).compacted.lineage = true })
    },
    close() {
      for (const socket of studio.gateway.clients) socket.terminate()
      studio.gateway.close()
    },
  }
}

for (const answer of ['the segment', 'the root'] as const)
  test('a compacted chat saved under its segment keeps one tab, its pin and its draft when resuming the segment answers ' + answer, async ({ hq: { app, page } }) => {
    test.setTimeout(120000)
    const s = await scene(app, page, answer)
    const { studio, remote, input } = s
    try {
      await s.save()
      await s.pin()
      await s.leave()
      await expect(top(remote)).toHaveCount(1)
      await expect(strip(remote)).toHaveCount(1)

      await s.update()
      await remote.reload()
      await jasper(remote)
      await expect(under(remote).getByRole('button', { name: new RegExp(title) })).toHaveCount(1)
      await expect.soft(strip(remote), 'one tab in the Bot\'s chat strip').toHaveCount(1)
      await expect.soft(top(remote), 'one top tab').toHaveCount(1)
      await under(remote).getByRole('button', { name: new RegExp(title) }).click()
      await expect(remote.locator('.message')).toHaveCount(2)
      await expect(remote.getByText('Couldn’t open this chat')).toHaveCount(0)
      await expect.soft(input, 'the draft follows the chat').toHaveValue('Old draft')
      await expect.soft(strip(remote), 'one tab in the Bot\'s chat strip after opening').toHaveCount(1)
      await expect.soft(top(remote), 'one top tab after opening').toHaveCount(1)

      // The pin is removed once, for the chat and for every saved copy of it.
      await under(remote).getByRole('button', { name: new RegExp(title) }).click({ button: 'right' })
      await remote.getByRole('menuitem', { name: 'Unpin chat', exact: true }).click()
      await expect.poll(() => studio.pinnedSessions.size).toBe(0)
      await s.pinned()
      await remote.reload()
      await expect(remote.locator('.chat-tabs')).toBeVisible()
      await expect(under(remote)).toHaveCount(0)
      await expect.soft(remote.locator('.chat-tabs .tab-pin'), 'no pin left on a tab').toHaveCount(0)
    } finally {
      s.close()
    }
  })

test('a draft under each id stays in the one composer, and a segment that no list reports is left alone', async ({ hq: { app, page } }) => {
  test.setTimeout(120000)
  const s = await scene(app, page, 'the root')
  const { remote, input } = s
  try {
    await s.save()
    await s.pin()
    await s.leave()
    // Typed in the second tab that the update showed before this fix, and a draft of a segment nothing reports.
    await remote.evaluate(([own, loose]) => {
      localStorage.setItem('hq.draft:jasper::' + own, JSON.stringify('New draft'))
      localStorage.setItem('hq.draft:jasper::' + loose, JSON.stringify('Loose draft'))
    }, [root, 'jasper-gone-3'])
    await s.update()
    await remote.reload()
    await jasper(remote)
    await expect.poll(() => drafts(remote)).toEqual({ [root]: 'New draft\n\nOld draft', 'jasper-gone-3': 'Loose draft' })
    await expect(strip(remote)).toHaveCount(1)
    await expect(top(remote)).toHaveCount(1)
    await under(remote).getByRole('button', { name: new RegExp(title) }).click()
    await expect(remote.locator('.message')).toHaveCount(2)
    await expect(input).toHaveValue('New draft\n\nOld draft')
    // A second start changes nothing.
    await remote.reload()
    await jasper(remote)
    await expect(under(remote).getByRole('button', { name: new RegExp(title) })).toHaveCount(1)
    expect(await drafts(remote)).toEqual({ [root]: 'New draft\n\nOld draft', 'jasper-gone-3': 'Loose draft' })
    await expect(strip(remote)).toHaveCount(1)
    await expect(top(remote)).toHaveCount(1)
  } finally {
    s.close()
  }
})

test('an old tab that is on screen keeps its draft where it is and moves when the person leaves it', async ({ hq: { app, page } }) => {
  test.setTimeout(120000)
  const s = await scene(app, page, 'the segment')
  const { remote, input } = s
  try {
    await s.save()
    await s.update()
    // The Sessions list is read again while the old tab is still the open chat.
    await remote.getByRole('tab', { name: 'Activity', exact: true }).click()
    await remote.getByRole('tab', { name: 'Sessions', exact: true }).click()
    await otherChats(remote).getByRole('button', { name: 'Refresh sessions', exact: true }).click()
    // Reopening the drawer can reuse its pre-update cached list. Prove that
    // this observation comes after an actual answer carrying the new lineage.
    await expect.poll(() => app.evaluate(() => (globalThis as any).compacted.reads as number)).toBeGreaterThan(0)
    await expect(otherChats(remote).getByRole('button', { name: new RegExp(title) }).first()).toBeVisible()
    await remote.waitForTimeout(1200)
    expect(await drafts(remote)).toEqual({ [tip]: 'Old draft' })
    await expect(input).toHaveValue('Old draft')
    await expect(remote.locator('.message')).toHaveCount(2)
    await expect(strip(remote)).toHaveCount(1)
    await s.leave()
    await expect.poll(() => drafts(remote)).toEqual({ [root]: 'Old draft' })
    await expect(strip(remote)).toHaveCount(1)
    await expect(top(remote)).toHaveCount(1)
    await expect(remote.locator('.chat-tabs .chat-track button[data-chat="' + root + '"]')).toHaveCount(1)
    await strip(remote).click()
    await expect(remote.locator('.message')).toHaveCount(2)
    await expect(input).toHaveValue('Old draft')
    await expect(strip(remote)).toHaveCount(1)
    await expect(top(remote)).toHaveCount(1)
  } finally {
    s.close()
  }
})

test('with shared window tabs the chat moves in every window\'s book, and another gateway\'s chat with the same id stays', async ({ hq: { app, page } }) => {
  test.setTimeout(120000)
  const s = await scene(app, page, 'the root', true)
  const { remote } = s
  const book = (w: Page) => w.evaluate(() => window.hq.call('gatewayTabs', {}))
  const chats = (tabs: { gateway?: string; profile: string; sid?: string }[]) => tabs.filter(t => t.sid).map(t => [t.gateway ? 'studio' : 'local', t.profile, t.sid]).sort()
  try {
    await s.save()
    await s.pin()
    await s.leave()
    await expect.poll(async () => chats((await book(remote)).tabs)).toEqual([['studio', 'jasper', tip]])
    // This Mac's window, in All Gateways view, holds the same Studio chat and a chat of its own with the same id.
    await page.evaluate(() => window.hq.call('gatewayTabs', { presentation: true }))
    const mine = await book(page)
    const studioId = mine.gateways.find(g => g.name === 'Studio')!.id
    await page.evaluate(({ tabs, revision, studioId, tip, title }) => window.hq.call('gatewayTabs', { revision, history: [], index: -1,
      tabs: [...tabs, { gateway: '', profile: 'jasper', sid: tip, title: 'Local notes' }, { gateway: studioId, profile: 'jasper', sid: tip, title, pinned: true }] }),
    { tabs: mine.tabs, revision: mine.revision, studioId, tip, title })
    await expect.poll(async () => chats((await book(page)).tabs)).toEqual([['local', 'jasper', tip], ['studio', 'jasper', tip]])

    await s.update()
    await remote.reload()
    await jasper(remote)
    await expect.poll(async () => chats((await book(remote)).tabs)).toEqual([['studio', 'jasper', root]])
    await expect.poll(async () => chats((await book(page)).tabs)).toEqual([['local', 'jasper', tip], ['studio', 'jasper', root]])
    expect((await book(page)).tabs.find(t => t.sid === root)?.pinned).toBe(true)
    await expect(strip(remote)).toHaveCount(1)
    await expect(top(remote)).toHaveCount(1)
    await expect(top(page)).toHaveCount(1)
    await under(remote).getByRole('button', { name: new RegExp(title) }).click()
    await expect(remote.locator('.message')).toHaveCount(2)
    await expect(remote.locator('#composer')).toHaveValue('Old draft')
    await expect(top(remote)).toHaveCount(1)
    await expect(strip(remote)).toHaveCount(1)
  } finally {
    s.close()
  }
})

test('a chat with a file waiting in its old tab is left as it is until the file is gone', async ({ hq: { app, page } }) => {
  test.setTimeout(120000)
  const s = await scene(app, page, 'the segment')
  const { remote, input } = s
  const selections = () => remote.evaluate(async () => (await window.hq.call('draftIndex', undefined)).map(d => d.key))
  const sessions = async () => {
    const button = remote.getByRole('button', { name: 'Other chats with Jasper' })
    await button.click()
    await remote.waitForTimeout(300)
    if (!(await otherChats(remote).isVisible())) await button.click()
    await expect(otherChats(remote).getByRole('button', { name: new RegExp(title) }).first()).toBeVisible()
  }
  try {
    await s.save()
    await input.evaluate(el => {
      const data = new DataTransfer()
      data.items.add(new File(['Fictional notes'], 'notes.txt', { type: 'text/plain' }))
      el.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
    })
    await expect(remote.locator('.attachment-tray .file-chip')).toHaveCount(1)
    await expect.poll(selections).toEqual(['jasper::' + tip])
    await s.leave()
    await s.update()
    await remote.reload()
    await jasper(remote)
    await sessions()
    await remote.waitForTimeout(1500)
    // Nothing moved: the text and the file are still together under the old id.
    expect(await drafts(remote)).toEqual({ [tip]: 'Old draft' })
    expect(await selections()).toEqual(['jasper::' + tip])
    await expect(top(remote)).toHaveCount(1)
    await top(remote).click()
    await expect(input).toHaveValue('Old draft')
    await expect(remote.locator('.attachment-tray .file-chip')).toHaveCount(1)
    await remote.getByRole('button', { name: 'Remove notes.txt' }).click()
    await expect.poll(selections).toEqual([])
    await s.leave()
    await expect.poll(() => drafts(remote)).toEqual({ [root]: 'Old draft' })
    await expect(top(remote)).toHaveCount(1)
    await expect(strip(remote)).toHaveCount(1)
    expect(await selections()).toEqual([])
  } finally {
    s.close()
  }
})
