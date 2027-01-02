import { Fixture, jasper, test, expect } from './support/fixture'
import { base, installStudio } from './support/studio'
import { setTimeout as delay } from 'node:timers/promises'

test.skip(process.platform !== 'darwin', 'All Gateways workspace')
for (const scenario of ['pending', 'settled', 'disconnect']) for (const own of [true, false]) {
  test(`${scenario}: ${own ? 'own' : 'peer'} history stays visible with the right controls through revalidation`, async ({ hq: { server, page, app } }) => {
    const studio = new Fixture()
    const subject = own ? server : studio
    const name = own ? 'Atlas · This Mac' : 'Atlas · Studio'
    const text = own ? 'Paper notebook' : 'Glass table'
    let release!: () => void
    const wait = new Promise<void>(resolve => { release = resolve })
    let lookup!: () => void
    const pendingLookup = new Promise<void>(resolve => { lookup = resolve })
    try {
      await jasper(page)
      if (scenario === 'settled') {
        Object.assign(subject.profiles.find(b => b.name === 'atlas')!, { canonical_session: { id: 'atlas-main' } })
        if (own) { await page.reload(); await jasper(page) }
      }
      await installStudio(app, studio)
      await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
      await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
      // A warm-return budget starts with an available owner. A closed owner has
      // no limits to cache until the first visit opens its ordinary chat window.
      await expect.poll(() => app.windows().length).toBe(2)
      await jasper(app.windows().find(window => window !== page)!)
      await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
      await page.locator('.side-top .page-heading button').click()
      await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
      const row = (name: string) => page.locator('#bot-list').getByRole('button', { name, exact: true })
      await expect(row('Atlas · Studio')).toBeVisible()
      const click = async (label: string) => {
        await row(label).click()
        await expect(page.locator('.chat-name:visible')).toContainText(label)
      }
      let held = scenario === 'pending'
      let resumes = 0, pages = 0, delivered = 0
      const completed = scenario === 'settled' && own
      const content = scenario === 'settled' ? `**${text}** [notes](https://example.com)\n\n\`\`\`\nSample\n\`\`\`` : text
      const rows = subject.threads.get('atlas-main')!
      if (completed) for (let i = 0; i < 36; i++) rows.push({
        role: i % 2 ? 'assistant' : 'user', text: `Entry ${i}`, content: `Entry ${i}`,
        row_id: i + 2, timestamp: Date.now() / 1000 - 36 + i,
      })
      rows.push({ text: content, content, row_id: 40, role: 'assistant', timestamp: Date.now() / 1000 })
      const answer = subject.answer.bind(subject)
      subject.answer = (profile, method, params) => {
        const result = answer(profile, method, params)
        if (held && scenario === 'settled' && (method === 'profiles.list' || method === 'session.list'))
          return pendingLookup.then(() => result)
        if (profile !== 'atlas') return result
        if (method === 'session.resume') {
          resumes++
          if (held) return wait.then(() => result)
        }
        if (method === 'session.transcript' && params.limit === 90) {
          pages++
          // Returning to a completed conversation must paint the retained copy,
          // not merely win a race against a second transcript request.
          const gate = held && scenario !== 'pending' ? wait : delay(350)
          return gate.then(() => { delivered++; return result })
        }
        return result
      }
      const message = page.locator('.message:visible').filter({ hasText: text }).last()
      await click(name)
      if (held) await expect.poll(() => pages).toBe(1)
      else await expect(message).toBeVisible()
      const pane = page.getByRole('log', { name: 'Messages', exact: true })
      const composer = page.locator(own ? '#composer' : '#linked-composer')
      const send = page.getByRole('button', { name: 'Send message', exact: true })
      let position = 0
      if (scenario === 'settled') {
        await expect(message).not.toHaveAttribute('aria-busy', 'true')
        await composer.fill('Draft for Atlas')
        if (completed) {
          await expect(send).toBeEnabled()
          await expect(message.locator('strong')).toHaveText(text)
          position = await pane.evaluate(async el => {
            el.scrollTop = el.scrollHeight / 2
            await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
            return el.scrollTop
          })
          expect(position).toBeGreaterThan(100)
          expect(await pane.evaluate(el => el.scrollHeight - el.clientHeight - el.scrollTop)).toBeGreaterThan(100)
        }
      }
      await click('Jasper · This Mac')
      await expect(message).not.toBeVisible()
      if (scenario === 'disconnect') subject.sockets.get('atlas')?.terminate()
      await expect.poll(() => delivered).toBeGreaterThan(0)
      // Allow the baseline's delayed openingHistory event to reach the *other* chat.
      await delay(180)
      await expect(message).not.toBeVisible()
      if (scenario === 'settled') {
        await row(name).click({ button: 'right' })
        await page.getByRole('menuitem', { name: 'Mark as unread', exact: true }).click()
        await expect(row(name).locator('..')).toHaveClass(/unread/)
      }
      const seen = () => page.evaluate(() => JSON.parse(localStorage.getItem('hq.settings') ?? '{}').seen?.atlas)
      const previous = await seen()
      const before = subject.calls.length
      held = true
      const t = Date.now()
      await click(name)
      if (completed) {
        // Do not release even the first lookup until the real history and draft work.
        await expect.soft(message.locator('strong')).toHaveText(text, { timeout: 800 })
        await expect.soft(message.locator('a')).toHaveText('notes', { timeout: 800 })
        await expect.soft(send).toBeEnabled({ timeout: 800 })
        await expect.soft(row(name).locator('..')).not.toHaveClass(/unread/, { timeout: 800 })
        expect.soft(await pane.evaluate(el => el.scrollTop)).toBeCloseTo(position, 0)
        expect(delivered).toBe(1)
        lookup()
        await expect.poll(() => subject.calls.slice(before).some(c => c.profile === 'atlas' && c.method === 'session.resume')).toBe(true)
        await expect(message).not.toHaveAttribute('aria-busy', 'true', { timeout: 800 })
        release()
        await expect(composer).toHaveValue('Draft for Atlas')
        return
      }
      if (scenario === 'settled') {
        await expect.soft(message).toHaveAttribute('aria-busy', 'true', { timeout: 1000 })
        await expect.soft(message.locator('strong')).toHaveText(text, { timeout: 800 })
        await expect(composer).toBeEditable({ timeout: 800 })
        await expect(composer).toHaveValue('Draft for Atlas')
        await expect(send).toBeDisabled()
        await composer.evaluate((el: HTMLTextAreaElement) => el.setSelectionRange(el.value.length, el.value.length))
        await composer.pressSequentially(' updated')
        await composer.press('Enter')
        await expect(composer).toHaveValue('Draft for Atlas updated')
        lookup()
      }
      await expect.poll(() => resumes).toBeGreaterThanOrEqual(scenario === 'pending' ? 1 : 2)
      await expect.soft(message).toBeVisible({ timeout: 1300 })
      console.log(scenario, name, { resumes, pages, delivered, elapsed: Date.now() - t, visible: await message.isVisible(), busy: await page.locator('.message[aria-busy=true]:visible').count(), empty: await page.locator('.empty-state:visible').count() })
      await expect.soft(message).toHaveAttribute('aria-busy', 'true', { timeout: 200 })
      await expect(page.locator('.message:visible').filter({ hasText: own ? 'Glass table' : 'Paper notebook' })).toHaveCount(0)
      if (scenario === 'settled') {
        expect.soft(await seen()).toBe(previous)
        expect.soft(subject.calls.slice(before).filter(c => c.profile === 'atlas' &&
          ['display.status', 'model.options', 'setup.runtime_check'].includes(c.method)).map(c => c.method)).toEqual([])
        expect(await row(name).locator('..').getAttribute('class')).toContain('unread')
        // Both must show retained text, not wait for the revalidation page.
        expect(delivered).toBe(1)
      }
      await expect(message.locator('a,button')).toHaveCount(0)
      const editable = await composer.isVisible() && await composer.isEditable()
      if (editable && scenario !== 'settled') {
        await composer.fill('Draft for Atlas')
        await composer.press('Enter')
        await expect(composer).toHaveValue('Draft for Atlas')
      }
      expect(subject.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(0)
      release()
      await expect(message).toBeVisible()
      await expect(message).not.toHaveAttribute('aria-busy', 'true')
      if (scenario === 'settled') {
        await expect(composer).toHaveValue('Draft for Atlas updated')
        await expect(send).toBeEnabled()
        // A live alias can survive a stored-session change. The old draft
        // stays with its original owner even when the roster still matches.
        await click('Jasper · This Mac')
        subject.answer = (profile, method, params) => {
          const value = answer(profile, method, params)
          return profile === 'atlas' && method === 'session.resume' && value && typeof value === 'object'
            ? { ...value, stored_session_id: 'atlas-replacement' } : value
        }
        await click(name)
        await expect(message).toBeVisible()
        await expect(message).not.toHaveAttribute('aria-busy', 'true')
        await expect(composer).toHaveValue('')
        await expect(send).toBeDisabled()
        subject.answer = answer
        await click('Jasper · This Mac')
        await click(name)
        await expect(message).toBeVisible()
        await expect(message).not.toHaveAttribute('aria-busy', 'true')
        await expect(composer).toHaveValue('Draft for Atlas updated')
      }
    } finally {
      lookup()
      release()
      for (const socket of studio.gateway.clients) socket.terminate()
      studio.gateway.close()
    }
  })
}
