import { isDeepStrictEqual } from 'node:util'
import type { Locator, Page } from '@playwright/test'
import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'
import { expected, scenario, type Step } from './support/equal'

const credentials = /fixture-(access|refresh|code)|authorization|bearer |cookie[=:]|[?&]ticket=/i
const steps = Object.keys(scenario) as Step[]
const controls = (root: Locator) => root.locator('button:visible, textarea:visible, [role^=menuitem]:visible').evaluateAll(nodes =>
  nodes.map(node => [node.getAttribute('role') ?? node.localName,
    node.getAttribute('aria-label') || node.getAttribute('title') || (node as HTMLElement).innerText.trim(),
    node.matches(':disabled,[aria-disabled=true]') ? 'disabled' : 'enabled', node.getAttribute('aria-checked')].filter(Boolean).join(':')))
const active = (p: Page) => p.evaluate(() => {
  const el = document.activeElement
  return [el?.localName, el?.getAttribute('aria-label') || el?.getAttribute('title') || '']
})
const frame = (p: Page) => p.evaluate(() => new Promise<void>(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
const tabs = (p: Page) => p.evaluate(() => window.hq.call('gatewayTabs', {}))

test.skip(process.platform !== 'darwin', 'Mac All Gateways')
for (const target of ['mac', 'studio']) test(`EQUAL: Atlas on ${target} as own and peer`, async ({ hq: { server, page, app } }, info) => {
  test.setTimeout(90000)
  const studio = new Fixture()
  const local = target === 'mac'
  const owner = local ? server : studio, other = local ? studio : server
  const mark = local ? 'AmberQuartz' : 'GreenOpal', foreign = local ? 'GreenOpal' : 'AmberQuartz'
  const label = 'Atlas · ' + (local ? 'This Mac' : 'Studio')
  const now = Date.now() / 1000
  let release = () => {}
  try {
    await jasper(page)
    for (const fixture of [server, studio]) {
      const word = fixture === owner ? mark : foreign
      Object.assign(fixture.profiles.find(b => b.name === 'atlas')!, { canonical_session: { id: 'atlas-main' } })
      const rows = fixture.threads.get('atlas-main')!
      for (let n = 0; n < 36; n++) {
        const text = n === 35 ? `**${word}** [notes](https://example.invalid)` : `Notebook ${n}`
        rows.push({ text, content: text, row_id: n + 2, timestamp: now - 36 + n, role: n % 2 ? 'assistant' : 'user' })
      }
    }
    await installStudio(app, studio)
    await app.evaluate((_, { base, excluded, localWord }) => {
      const state = globalThis as typeof globalThis & { studioAttempts: number; badRequest: string[] }
      state.studioAttempts = 1
      state.badRequest = []
      const request = globalThis.fetch
      globalThis.fetch = async (input, init) => {
        const url = new URL(input instanceof Request ? input.url : input)
        const method = init?.method ?? (input instanceof Request ? input.method : 'GET')
        const here = url.hostname === '127.0.0.1'
        const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined))
        const wire = url.href + String(init?.body) + JSON.stringify(Array.from(headers.entries()))
        if ((!here && url.origin !== base) || wire.includes(here ? excluded : localWord) ||
            (here && /fixture-(access|refresh|code)/.test(wire)) ||
            (method !== 'GET' && (here || !['/auth/native/token', '/api/auth/ws-ticket'].includes(url.pathname))))
          state.badRequest.push(method)
        return request(input, init)
      }
    }, { base, excluded: 'GreenOpal', localWord: 'AmberQuartz' })
    const opened = app.waitForEvent('window')
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    const remote = await opened
    await app.evaluate(({ BrowserWindow }) => { for (const w of BrowserWindow.getAllWindows()) w.setContentSize(1432, 960) })
    await jasper(remote)
    const id = (await tabs(remote)).id
    expect(id).toBeTruthy()
    expect((await tabs(page)).id).toBe('')
    for (const p of [page, remote]) {
      await p.emulateMedia({ reducedMotion: 'reduce' })
      await p.evaluate(() => {
        const prefs = JSON.parse(localStorage.getItem('hq.settings') ?? '{}')
        localStorage.setItem('hq.settings', JSON.stringify({ ...prefs, appearance: { ...prefs.appearance, 'hqn.suggestNextMessage': true }, recognition: 'clip', gatewayTranscription: true, last: 'jasper' }))
      })
      await p.reload()
      await expect(p.locator('#composer')).toBeEnabled()
    }
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    for (const p of [page, remote]) {
      await p.locator('.side-top .page-heading button').click()
      await p.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    }
    const answer = owner.answer.bind(owner)
    let held: Promise<void> | undefined
    owner.answer = (profile, method, params) => {
      const result = answer(profile, method, params)
      return held && profile === 'atlas' && ['session.resume', 'session.transcript'].includes(method) ? held.then(() => result) : result
    }
    const reads = new Set(['bot_delivery.list', 'client.capabilities', 'display.status', 'groups.list',
      'mcp.servers.list', 'model.options', 'process.list', 'profiles.list', 'provider.auth.status',
      'runtime.describe', 'session.active_list', 'session.control.read', 'session.list', 'session.stats',
      'session.transcript', 'subagent.list'])
    const check = () => {
      for (const [fixture, excluded] of [[owner, foreign], [other, mark]] as const) {
        const wire = JSON.stringify(fixture.calls)
        expect(wire.includes(excluded) || credentials.test(wire), 'foreign payload or credentials on wire').toBe(false)
      }
      const unexpected = other.calls.filter(({ method, params, profile }) => {
        if (method === 'cron.manage' || method === 'plugins.manage') return params.action !== 'list'
        if (method === 'session.resume') return !['jasper', 'default'].includes(profile)
        return !reads.has(method)
      })
      expect(unexpected.map(c => c.method), 'foreign write or attach').toEqual([])
      expect(app.windows()).toHaveLength(2)
    }
    const snapshots: Record<string, Record<Step, unknown>> = {}
    const sends: Array<() => Promise<void>> = []
    for (const p of [page, remote]) {
      await p.bringToFront()
      const own = (await tabs(p)).id === (local ? '' : id)
      const role = own ? 'own' : 'peer'
      const row = (name: string) => p.locator('#bot-list').getByRole('button', { name, exact: true })
      const atlas = row(label), card = atlas.locator('..')
      const name = p.locator('.chat-name:visible')
      const log = p.locator('[role=log].transcript:visible')
      const message = log.locator('.message').filter({ hasText: mark }).last()
      const field = p.locator('.composer textarea:visible').first()
      const send = p.getByRole('button', { name: 'Send message', exact: true })
      const menu = async (trigger: Locator, right = false) => {
        await trigger.click({ button: right ? 'right' : 'left' })
        const list = p.getByRole('menu').last()
        await expect(list).toBeVisible()
        const items = await controls(list)
        expect(items.length).toBeGreaterThan(1)
        await p.keyboard.press('Escape')
        await expect(list).not.toBeVisible()
        return items
      }
      await expect(atlas).toBeVisible()
      const unread = async () => card.evaluate(el => el.classList.contains('unread'))
      const markUnread = async () => {
        await atlas.click({ button: 'right' })
        const item = p.getByRole('menuitem', { name: 'Mark as unread', exact: true })
        if (await item.isVisible()) await item.click()
        else await p.keyboard.press('Escape')
        await expect.poll(unread).toBe(true)
      }
      if (await unread()) {
        await atlas.click({ button: 'right' })
        const read = p.getByRole('menuitem', { name: 'Mark as read', exact: true })
        // A pending presence update from the first drive can clear this
        // menu while Playwright waits for a stable click target.
        await read.evaluateAll(items => (items[0] as HTMLElement | undefined)?.click())
        if (await p.getByRole('menu').isVisible()) await p.keyboard.press('Escape')
        await expect.poll(unread).toBe(false)
      }
      const rowMenu = await menu(atlas, true)
      const before = owner.calls.length
      await atlas.click()
      await expect(name).toHaveText(label)
      await expect(message.locator('strong')).toHaveText(mark)
      await expect(message).not.toHaveAttribute('aria-busy', 'true')
      await expect(field).toBeEditable()
      await expect(field).toHaveValue('')
      await expect.poll(unread).toBe(false)
      const header = p.locator('.chat-header:visible').first()
      const bar = p.locator('.composer:visible').first()
      const toolbar = await controls(header), composer = await controls(bar)
      const layout = await Promise.all([header, log, field].map(item => item.evaluate(el => {
        const { x, y, width, height } = el.getBoundingClientRect()
        return [x, y, width, height].map(Math.round)
      })))
      const chatMenu = await menu(header.getByRole('button', { name: 'Chat actions', exact: true }))
      const options = await menu(bar.getByRole('button', { name: 'Composer actions', exact: true }))
      const focus = await active(p)
      const text = await log.locator('.message').allInnerTexts()
      expect(text.join(' ')).not.toContain(foreign)
      expect(text.join(' ')).toContain(mark)
      const preview = await atlas.locator('small').innerText()
      const draft = `Draft ${mark}`
      await field.fill(draft)
      await expect(send).toBeEnabled()
      const strip = await p.locator('.chat-tab:visible').allInnerTexts()
      const scroll = await log.evaluate(el => el.scrollTop = Math.floor(el.scrollHeight / 2))
      await frame(p)
      expect(scroll).toBeGreaterThan(100)
      const away = 'Jasper · ' + (p === page ? 'This Mac' : 'Studio')
      await row(away).click()
      await expect(name).toHaveText(away)
      await expect(field).toHaveValue('')
      await expect(message).not.toBeVisible()
      await markUnread()
      const indicator = await atlas.locator('small').innerText()
      const manual = await unread()
      // Presence and automatic read acknowledgements use different timers.
      // Start the held-open observation only after the manual round trip.
      await atlas.click({ button: 'right' })
      await p.getByRole('menuitem', { name: 'Mark as read', exact: true }).click()
      await expect.poll(unread).toBe(false)
      check()
      const start = owner.calls.length
      held = new Promise<void>(resolve => { release = resolve })
      await atlas.click()
      await expect(name).toHaveText(label)
      await expect(message).toBeVisible({ timeout: 2000 })
      await expect.poll(() => owner.calls.slice(start).some(c => c.profile === 'atlas' && c.method === 'session.resume')).toBe(true)
      await frame(p)
      const loading = { busy: await message.getAttribute('aria-busy') === 'true', editable: await field.isEditable(), send: await send.isEnabled(),
        links: await message.locator('a').count(), spinner: await p.locator('.empty-state:visible').count() }
      const during = await unread()
      expect(await field.inputValue()).toBe(draft)
      held = undefined
      release()
      await expect(message).not.toHaveAttribute('aria-busy', 'true')
      await expect(send).toBeEnabled()
      await frame(p)
      const recovered = await field.inputValue()
      expect(recovered).toBe(draft)
      const position = await log.evaluate(el => el.scrollTop)
      const requests = (a: number, b?: number) => owner.calls.slice(a, b).filter(c => c.profile === 'atlas' &&
        (c.method === 'session.resume' || c.method === 'session.transcript' && c.params.limit === 90)).map(c => c.method)
      // The speculative cold page can share the authoritative read. Compare
      // first occurrence order, and count every resume and warm page exactly.
      const cold = requests(before, start)
      expect(cold.filter(m => m === 'session.resume')).toHaveLength(1)
      expect(cold.length).toBeLessThanOrEqual(3)
      const calls = [[...new Set(cold)], requests(start)]
      for (const part of calls) expect(part.filter(m => m === 'session.resume')).toHaveLength(1)
      snapshots[role] = {
        '01.scope': [(await tabs(p)).presentation, await name.innerText(), app.windows().length], '05.preview': preview,
        '06.draft': indicator, '09.row': rowMenu, '20.text': text.map(t => t.replace(/^\d+:\d+\n+/, '')),
        '20.time': text.filter(t => /^\d+:\d+\n/.test(t)).length, '20.log': await log.getAttribute('aria-label'),
        '21.scroll': Math.abs(scroll - position) < 2,
        '21.loading': loading, '21.requests': calls, '22.toolbar': toolbar, '22.menu': chatMenu, '22.layout': layout,
        '25.tabs': strip, '29.draft': recovered, '30.composer': composer, '30.menu': options, '30.suggestion': null, '34.send': null,
        '55.focus': focus, '79.unread': manual, '80.read': [during, await unread()],
      }
      check()
      sends.push(async () => {
        const payload = `${mark} mail ${role}`
        await expect(name).toHaveText(label)
        await field.fill(payload)
        const count = owner.calls.length
        await send.click()
        const submissions = () => owner.calls.slice(count).filter(c => c.method === 'prompt.submit')
        await expect.poll(() => submissions().length).toBe(1)
        const [{ profile, method, params }] = submissions()
        expect([profile, params.session_id, params.text]).toEqual(['atlas', 'atlas-main', payload])
        snapshots[role]['34.send'] = [profile, method, params.session_id, Object.keys(params).sort()]
        owner.complete('atlas', 'Received', 'atlas-main')
        await expect(field).toHaveValue('')
        check()
      })
    }
    // With the preference on, feed the same completed turn and offer to
    // both subscribers, after the draft and scroll observations are complete.
    for (const p of [page, remote]) await p.locator('.composer textarea:visible').first().fill('')
    owner.sockets.get = () => ({ readyState: 1, send: (data: string) => {
      for (const c of owner.gateway.clients) if (c.readyState === 1) c.send(data)
    } }) as never
    const turn_id = 'offer-turn'
    owner.send('atlas', 'atlas-main', 'message.start', { turn_id })
    owner.complete('atlas', 'There are three samples.')
    owner.send('atlas', 'atlas-main', 'prompt.suggestion', { turn_id, text: 'Order the first sample' })
    for (const [role, p] of [['own', local ? page : remote], ['peer', local ? remote : page]] as const) {
      await expect(p.locator('.transcript:visible')).toContainText('There are three samples.')
      const offer = p.locator('.prompt-suggestion:visible')
      if (role === 'own') await expect(offer).toContainText('Order the first sample')
      await frame(p)
      snapshots[role]['30.suggestion'] = await offer.isVisible()
    }
    expect(owner.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(0)
    for (const send of sends) await send()
    expect(owner.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(2)
    check()
    expect(credentials.test(JSON.stringify(snapshots))).toBe(false)
    const { own, peer } = snapshots
    const diff = steps.filter(k => !isDeepStrictEqual(own[k], peer[k])).map(k => [k, own[k], peer[k]])
    await info.attach('comparison', { body: JSON.stringify({ snapshots, diff }, null, 2), contentType: 'application/json' })
    console.log('EQUAL', target, diff.map(([key]) => key).join(', '))
    expect(await app.evaluate(() => (globalThis as typeof globalThis & { badRequest: string[] }).badRequest)).toEqual([])
    expect(diff).toEqual(expected[target].map(([key, , a, b]) => [key, a, b]))
  } finally {
    release()
    for (const client of studio.gateway.clients) client.terminate()
    studio.gateway.close()
  }
})
