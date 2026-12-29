import { test, expect, Fixture, jasper } from './support/fixture'
import { base, installStudio } from './support/studio'
import { beginFrames, readFrames } from './support/smooth-chat-frames'

test.skip(process.platform !== 'darwin', 'Mac All Gateways presentation')

function announce(f: Fixture, profiles: string[], seq: number, label: string, internal = false) {
  const changes = profiles.map(profile => {
    const id = profile + '-main', rows = f.threads.get(id)!, timestamp = Date.now() / 1000
    const text = label + ' ' + profile + '. ' + 'The garden is ready. '.repeat(12) + 'Last words ' + label
    rows.push({ role: 'assistant', text, content: text, timestamp, row_id: rows.length + 1 })
    const preview = internal ? '[SILENT]' : text.slice(0, 40)
    f.sessionPreviews.set(id, preview)
    f.profiles.find(b => b.name === profile)!.canonical_session = {
      id, resolved_id: id, message_count: rows.length, last_active: timestamp, preview,
    }
    return { profile, seq, session_ids: [id] }
  })
  const payload = { profiles, changes, broadcast_id: 'epoch:' + seq }
  for (const socket of f.gateway.clients) if (socket.readyState === 1)
    socket.send(JSON.stringify({ jsonrpc: '2.0', method: 'event', params: { type: 'sessions.changed', session_id: '', payload } }))
}

function counts(server: Fixture, start: number, phase: string) {
  const totals: Record<string, number> = {}
  for (const c of server.calls.slice(start)) totals[c.method] = (totals[c.method] ?? 0) + 1
  console.log(phase, JSON.stringify(totals))
  return totals
}

import { workingTurn } from './support/opening-turn'

test('permanently muted home Bot keeps its ordinary line on first fill and change', async ({ hq: { page, server } }) => {
  await jasper(page)
  await page.evaluate(() => {
    const prefs = JSON.parse(localStorage.getItem('hq.settings') || '{}')
    localStorage.setItem('hq.settings', JSON.stringify({ ...prefs, muted: ['tulip'] }))
  })
  await page.reload()
  await expect(page.locator('.chat-title')).toContainText('Jasper')
  const row = page.locator('#bot-list .bot-button[data-profile="tulip"]')
  await expect.soft(row).toContainText('shared folder')
  const start = server.calls.length
  announce(server, ['tulip'], 1, 'Muted')
  await expect(row).toContainText('Muted tulip')
  await page.waitForTimeout(1500)
  expect(server.calls.slice(start).filter(c => c.profile === 'tulip' && c.method === 'session.transcript')).toHaveLength(1)
})

test('screen lock plus suspend retains the home page and catches a change only on unlock', async ({ hq: { app, page, server } }) => {
  await jasper(page)
  const row = page.locator('#bot-list .bot-button[data-profile="tulip"]')
  await expect(row).toContainText('shared folder')
  const preview = () => page.evaluate(() => window.hq.call('preview', { profile: 'tulip' }))
  expect((await preview()).opening?.at(-1)?.text).toContain('shared folder')
  await app.evaluate(({ powerMonitor }) => { powerMonitor.emit('lock-screen'); powerMonitor.emit('suspend') })
  const start = server.calls.length
  const reads = () => server.calls.slice(start).filter(c => c.method === 'session.transcript' && c.profile === 'tulip').length
  try {
    await expect.soft(page.locator('html')).toHaveAttribute('data-window-hidden', '')
    expect.soft(await preview().then(() => 'deferred', () => 'failed')).toBe('deferred')
    announce(server, ['tulip'], 1, 'Awake')
    await app.evaluate(({ powerMonitor }) => { powerMonitor.emit('resume') })
    await page.waitForTimeout(1600)
    expect(reads()).toBe(0)
    await expect(row).toContainText('shared folder')
  } finally { await app.evaluate(({ powerMonitor }) => { powerMonitor.emit('unlock-screen') }) }
  await expect(row).toContainText('Awake tulip')
  await page.waitForTimeout(1500)
  expect(reads()).toBe(1)
  expect((await preview()).opening?.at(-1)?.text).toContain('Last words Awake')
})

for (const variant of ['ordinary', '60', '150', 'Bot 60', 'Bot 150', 'slow neighbour', 'unlock'])
for (const reverse of (variant === 'ordinary' ? [false, true] : [false])) for (const peer of [false, true]) {
  const remoteSource = reverse !== peer
  const source = remoteSource ? 'Studio' : 'This Mac'
  test(`first frame 1.5 s after a ${peer ? 'peer' : 'home'} reply on ${source}${variant === 'ordinary' ? '' : ' / ' + variant}`, async ({ hq: { app, page, server } }) => {
    const studio = new Fixture()
    await installStudio(app, studio, false)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find(w => w !== page)!, viewer = reverse ? remote : page
    const f = remoteSource ? studio : server
    try {
      await jasper(page)
      await jasper(remote)
      await viewer.bringToFront()
      await viewer.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
      await viewer.locator('.side-top .page-heading button').click()
      await viewer.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
      const bot = (name: string) => viewer.locator('#bot-list').getByRole('button', { name: name + ' · ' + source, exact: true })
      const row = bot('Tulip')
      await row.click()
      await expect(viewer.locator('.message').last()).toContainText('shared folder')
      const composer = viewer.locator(peer ? '#linked-composer' : '#composer')
      await expect(composer).toBeEditable()
      await bot('Orbit').click()
      await expect(viewer.locator('.message').last()).toContainText('reading list')
      if (variant === 'slow neighbour') {
        const slow = f === server ? studio : server
        const answer = slow.answer.bind(slow)
        const blocked = new Set<string>()
        slow.answer = (id, method, params) => {
          const result = answer(id, method, params)
          if (method !== 'session.transcript') return result
          blocked.add(id)
          return new Promise(resolve => setTimeout(() => resolve(result), 15000))
        }
        announce(slow, ['tulip', 'orbit'], 1, 'Slow')
        await expect.poll(() => blocked.size).toBeGreaterThanOrEqual(2)
      }
      const internal = variant.startsWith('Bot '), length = Number(variant.replace('Bot ', ''))
      if (length) {
        const rows = f.threads.get('tulip-main')!
        const timestamp = Date.now() / 1000
        for (const r of workingTurn(length, internal).slice(0, -1))
          rows.push({ ...r, timestamp, row_id: rows.length + 1 })
      }
      const before = f.calls.length
      const began = Date.now()
      announce(f, ['tulip'], 1, source, internal)
      if (internal) {
        await expect.poll(() => f.calls.slice(before).filter(c => c.method === 'session.transcript' && c.profile === 'tulip').length)
          .toBe(length === 60 ? 2 : 3)
        await expect(row.locator('small')).toContainText('shared folder')
      } else await expect(row.locator('small')).toContainText(source + ' tulip')
      console.log('LINE MS', variant, source, Date.now() - began)
      if (variant === 'slow neighbour') expect(Date.now() - began).toBeLessThan(3500)
      if (variant === 'unlock') await app.evaluate(({ powerMonitor: power }) => {
        power.emit('lock-screen'); power.emit('user-did-resign-active'); power.emit('suspend')
        power.emit('resume'); power.emit('unlock-screen'); power.emit('user-did-become-active')
      })
      await viewer.waitForTimeout(1500)
      const after = counts(f, before, 'REPLY')
      if (variant === 'unlock') {
        const history = f.calls.slice(before).filter(c => ['session.resume', 'session.transcript'].includes(c.method))
        console.log('WAKE', history.map(c => [c.method, c.profile, c.params.limit]))
        expect(history.filter(c => c.profile === 'tulip').map(c => c.method)).toEqual(['session.transcript'])
      } else expect(after['session.resume'] ?? 0).toBe(0)
      const boundary = f.calls.length
      // The next sample is the very first frame after the click, not the
      // first matching frame. Hold resume past it, even on a fast loopback.
      const answer = f.answer.bind(f)
      f.answer = (profile, method, params) => {
        const result = answer(profile, method, params)
        return profile === 'tulip' && method === 'session.resume'
          ? new Promise(resolve => setTimeout(() => resolve(result), 300)) : result
      }
      await beginFrames(viewer)
      const index = await row.evaluate(el => new Promise<number>(resolve => requestAnimationFrame(() => {
        const n = (globalThis as any).smoothCapture.frames.length
        ;(el as HTMLElement).click()
        resolve(n)
      })))
      if (!internal) await expect(viewer.locator('.message').last()).toContainText('Last words ' + source)
      await expect(composer).toBeEditable()
      const joins = () => f.calls.slice(boundary).filter(c => c.method === 'session.resume' && c.profile === 'tulip')
      await expect.poll(() => joins().length).toBeGreaterThan(0)
      await viewer.waitForTimeout(length ? 850 : 425)
      await viewer.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
      const frames = (await readFrames(viewer)).slice(index).filter(x => !x.hidden && !x.boundary)
      const opened = counts(f, boundary, 'OPEN')
      if (length) {
        expect.soft(after['session.transcript']).toBe(length === 60 ? 2 : 3)
        // Missing tool details need the existing checkpointed full snapshot,
        // distinct from the initial attach and never part of a preview read.
        // The canonical wire omits false and requests display_projection.
        expect.soft(joins().map(c => [c.params.omit_messages, c.params.display_projection]))
          .toEqual([[true, undefined], [undefined, true]])
        expect.soft(opened['session.transcript']).toBe(length === 60 ? 1 : 2)
      } else {
        expect.soft(opened['session.transcript']).toBe(1)
        expect.soft(opened['session.resume']).toBe(1)
      }
      console.log('FRAMES', JSON.stringify(frames.slice(0, 15).map(x => [x.at, x.chat.slice(-30), x.loading])))
      expect(frames.length).toBeGreaterThan(0)
      if (internal) {
        expect(frames[0].chat).toContain('shared folder')
        // Prove the authoritative handoff happened, not just a long inert
        // phase. This exchange belongs under the closed Herald disclosure.
        await expect(viewer.locator('details.activity-group:not([open]) > summary')).toContainText('With Herald')
        expect(frames.every(x => !x.loading && x.chat.includes('shared folder') && !x.chat.includes('Last words ') &&
          x.rows.every(r => !r.text.includes('The garden is ready.')))).toBe(true)
        return
      }
      expect(frames[0].chat).toContain('Last words ' + source)
      expect(frames.every(x => !x.loading && x.chat.includes('Last words ' + source))).toBe(true)
      await composer.fill('Draft for Tulip')
      await bot('Orbit').click()
      await expect(viewer.locator('.message').last()).toContainText('reading list')
      await row.click()
      await expect(composer).toHaveValue('Draft for Tulip')
      await expect(viewer.locator('.message').last()).toContainText('Last words ' + source)
      // An opening may let the person edit a draft before attach; sending
      // still waits for the real chat and its delivery journal.
      await expect.poll(() => joins().filter(c => c.params.omit_messages).length).toBe(2)
      await viewer.waitForTimeout(length ? 850 : 425)
      await composer.press('Enter')
      const sends = () => f.calls.slice(boundary).filter(c => c.method === 'prompt.submit')
      await expect.poll(() => sends().length).toBe(1)
      await expect(composer).toHaveValue('')
      expect(sends().map(c => c.profile)).toEqual(['tulip'])
    } finally {
      for (const socket of studio.gateway.clients) socket.terminate()
      studio.gateway.close()
    }
  })
}

test('a live reply stays unread with its notification through the background read until actually opened', async ({ hq: { app, page, server } }) => {
  await app.evaluate(({ Notification }) => {
    const shown = (globalThis as any).openingAlerts = new Set()
    Notification.isSupported = () => true
    Notification.prototype.show = function () { shown.add(this) }
    Notification.prototype.close = function () { shown.delete(this); this.emit('close') }
  })
  await jasper(page)
  await page.evaluate(() => {
    const prefs = JSON.parse(localStorage.getItem('hq.settings') || '{}')
    localStorage.setItem('hq.settings', JSON.stringify({ ...prefs, replyPeek: false }))
  })
  await page.reload()
  await expect(page.locator('.chat-title')).toContainText('Jasper')
  const input = page.locator('#composer')
  await input.fill('hold the reply')
  await input.press('Enter')
  await expect.poll(() => server.active.has('jasper-main')).toBe(true)
  const row = page.locator('#bot-list .bot-button[data-profile="jasper"]')
  await page.locator('#bot-list .bot-button[data-profile="orbit"]').click()
  await expect(page.locator('.chat-title')).toContainText('Orbit')
  const active = () => app.evaluate(() => (globalThis as any).openingAlerts.size)
  server.complete('jasper', 'The garden is ready.')
  await expect.poll(active).toBe(1)
  await expect(row).toContainText('Unread activity')
  const start = server.calls.length
  const payload = { profiles: ['jasper'], changes: [{ profile: 'jasper', seq: 1, session_ids: ['jasper-main'] }], broadcast_id: 'epoch:1' }
  for (const socket of server.gateway.clients) if (socket.readyState === 1)
    socket.send(JSON.stringify({ jsonrpc: '2.0', method: 'event', params: { type: 'sessions.changed', session_id: '', payload } }))
  await expect.poll(() => server.calls.slice(start).filter(c => c.profile === 'jasper' && c.method === 'session.transcript').length).toBe(1)
  await page.waitForTimeout(1500)
  expect(await active()).toBe(1)
  await expect(row).toContainText('Unread activity')
  await row.click()
  await expect(page.locator('.message').last()).toContainText('The garden is ready.')
  await expect(row).not.toContainText('Unread activity')
  await expect.poll(active).toBe(0)
})

test('ten finished replies, a minute idle, then an open', async ({ hq: { page, server } }) => {
  test.setTimeout(110000)
  await jasper(page)
  await page.waitForTimeout(3000)
  const profiles = server.profiles.map(b => b.name).filter(id => id !== 'jasper')
  expect(profiles).toHaveLength(10)
  let at = server.calls.length
  announce(server, profiles, 1, 'Garden')
  await page.waitForTimeout(5500)
  const busy = counts(server, at, 'TEN')
  expect.soft(busy['session.transcript'] ?? 0).toBeLessThanOrEqual(10)
  at = server.calls.length
  await page.waitForTimeout(60000)
  counts(server, at, 'IDLE')
  at = server.calls.length
  await page.locator('#bot-list [data-profile="tulip"]').first().click()
  await expect(page.locator('.message').last()).toContainText('Last words Garden')
  await expect(page.locator('#composer')).toBeEditable()
  counts(server, at, 'AFTER')
})
