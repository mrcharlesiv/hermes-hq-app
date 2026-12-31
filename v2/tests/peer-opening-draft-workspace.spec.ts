import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'
import type { ElectronApplication, Page } from '@playwright/test'

const local = process.platform === 'darwin' ? 'This Mac' : 'This computer'
test.use({ withAgent: true, visualReferences: true })

const sent = (f: Fixture) => f.calls.filter(c => c.method === 'prompt.submit')
  .map(c => [c.profile, c.params.session_id, c.params.text])

async function pair(app: ElectronApplication, main: Page, server: Fixture, studio: Fixture, reverse: boolean) {
  for (const f of [server, studio]) f.profiles.find(p => p.name === 'jasper')!.canonical_session = { id: 'jasper-main', last_active: 500 }
  await main.reload()
  await jasper(main)
  await installStudio(app, studio)
  await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
  const opened = app.waitForEvent('window')
  await main.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
  const remote = await opened
  await jasper(remote)
  const page = reverse ? remote : main, owner = reverse ? main : remote
  await page.locator('#composer').fill('Different host draft')
  const tabs = await page.evaluate(async () => {
    await window.hq.call('gatewayTabs', { enabled: true })
    return window.hq.call('gatewayTabs', { presentation: true })
  })
  expect(!!tabs.id).toBe(reverse)
  const row = (studio: boolean) => page.locator('#bot-list').getByRole('button', { name: `Jasper · ${studio ? 'Studio' : local}`, exact: true })
  return { page, owner, peer: row(!reverse), home: row(reverse), source: reverse ? server : studio,
    other: reverse ? studio : server, box: page.locator('#linked-composer'), send: page.locator('.composer:visible [aria-label="Send message"]') }
}

for (const reverse of [false, true]) for (const timing of ['after', 'rejected', 'failure']) {
  const brokenRead = timing === 'failure'
  const host = reverse ? 'Studio' : local
  test(`peer draft: ${host}, warm, ${timing} opening event`, async ({ hq: { app, page: main, server } }) => {
    test.setTimeout(60000)
    const studio = new Fixture()
    try {
      const { page, peer, home, source, other, box, send } = await pair(app, main, server, studio, reverse)
      // This version offers a draft only after a verified first visit.
      await peer.click()
      await box.fill('Old draft')
      await expect(send).toBeEnabled()
      await home.click()
      await expect(page.locator('#composer')).toHaveValue('Different host draft')
      // A broken resume rejects the read itself. In the other orders main has
      // the thread, but the renderer is still waiting for the open reply.
      let held = false, release!: () => void
      const gate = new Promise<void>(resolve => { release = resolve })
      const resumes = () => source.calls.filter(c => c.profile === 'jasper' && c.method === 'session.resume').length
      const initial = resumes()
      const answer = source.answer.bind(source)
      source.answer = (profile, method, params) => {
        if (brokenRead && !held && profile === 'jasper' && method === 'session.resume') {
          held = true
          return gate.then(() => answer(profile, method, params))
        }
        return answer(profile, method, params)
      }
      await app.evaluate(({ ipcMain }, timing) => {
        const handlers = (ipcMain as any)._invokeHandlers, call = handlers.get('hq:call')
        const state = (globalThis as any).draftProbe = { events: [] as string[], opens: 0, release: undefined as undefined | (() => void) }
        handlers.set('hq:call', async (event: any, key: string, q: any) => {
          if (key !== 'linkedChat' || q.action !== 'open') return call(event, key, q)
          if (++state.opens === 1) {
            const wc = event.sender, send = wc.send.bind(wc)
            wc.send = (channel: string, data: any, ...rest: any[]) => {
              if (channel === 'hq:event' && data?.kind === 'linkedChat') {
                const v = data.view
                state.events.push(v.opening ? v.openingDraft ? 'draft' : 'withdraw' : v.moved ? 'move' : v.disconnected ? 'lost' : 'live')
              }
              return send(channel, data, ...rest)
            }
          }
          try {
            const result = await call(event, key, q)
            if (timing !== 'failure' && state.opens === 1) await new Promise<void>(resolve => { state.release = resolve })
            if (timing === 'rejected' && state.opens === 1) throw Error('Lost open reply')
            state.events.push(result?.openRefused ?? 'opened')
            return result
          } catch (e) { state.events.push('failed'); throw e }
        })
      }, timing)
      const trace = () => app.evaluate(() => (globalThis as any).draftProbe.events as string[])
      await peer.click()
      await expect(box).toBeEditable()
      if (!brokenRead) {
        await expect.poll(() => app.evaluate(() => !!(globalThis as any).draftProbe.release)).toBe(true)
        expect(await trace()).toContain('draft')
      } else {
        await expect.poll(() => held).toBe(true)
        expect(await trace()).toContain('draft')
      }
      const prefix = `For ${reverse ? local : 'Studio'}: `, text = prefix + 'last!'
      await box.fill(prefix)
      await expect(send).toBeDisabled()
      await page.evaluate(text => {
        const samples: string[] = []
        ;(window as any).draftSamples = samples
        const sample = () => {
          const box = document.querySelector<HTMLTextAreaElement>('#linked-composer')
          if (!document.hidden) samples.push(box?.checkVisibility() ? box.value : 'missing')
          if ((window as any).draftSamples === samples) requestAnimationFrame(sample)
        }
        document.addEventListener('input', e => {
          if ((e.target as HTMLTextAreaElement).value === text) sample()
        })
      }, text)
      await box.pressSequentially('last!')
      // This branch redacts a whole gateway that's offline. Drop just the
      // linked client, leaving the owning window online and attested.
      source.sockets.get('jasper')!.terminate()
      if (brokenRead) release()
      await expect.poll(trace).toContain(brokenRead ? 'failed' : 'lost')
      await expect(box).toBeDisabled()
      await expect(box).toBeVisible()
      const saved = await page.evaluate(() => JSON.parse(localStorage.getItem('hq.linkedDrafts.v1') || '[]')
        .map(([key, draft]: [string, { text: string }]) => [key.startsWith('hq.ownerDraft:'), draft.text]))
      expect(saved).toEqual([[true, text]])
      expect.soft(await box.inputValue()).toBe(text)
      await expect(send).toBeDisabled()
      expect(sent(source)).toEqual([])
      expect(sent(other)).toEqual([])
      if (!brokenRead) {
        await app.evaluate(() => (globalThis as any).draftProbe.release())
        await expect.poll(trace).toContain(timing === 'rejected' ? 'failed' : 'opened')
        await page.evaluate(() => new Promise<void>(ok => requestAnimationFrame(() => requestAnimationFrame(() => ok()))))
        await expect(box).toBeDisabled({ timeout: 500 })
      }
      if (brokenRead) await page.getByRole('button', { name: 'Try again', exact: true }).click({ timeout: 3000 })
      if (!brokenRead) await page.locator('.linked-status').getByRole('button', { name: 'Reconnect' }).click({ timeout: 2500 })
      await expect(box).toBeEditable({ timeout: 10000 })
      await expect(box).toHaveValue(text)
      await expect(send).toBeEnabled({ timeout: 10000 })
      const frames = await page.evaluate(() => {
        const frames = (window as any).draftSamples as string[]
        delete (window as any).draftSamples
        return [...new Set(frames)]
      })
      expect(await app.evaluate(() => (globalThis as any).draftProbe.opens)).toBe(2)
      expect(resumes() - initial).toBe(2)
      expect.soft(frames).toEqual([text])
      await box.press('End')
      await box.pressSequentially(' ok')
      await send.click()
      await expect.poll(() => sent(source)).toEqual([['jasper', 'jasper-main', text + ' ok']])
      await expect(box).toHaveValue('')
      expect(sent(other)).toEqual([])
      expect(sent(source)).toHaveLength(1)
    } finally {
      for (const socket of studio.gateway.clients) socket.terminate()
      studio.gateway.close()
    }
  })
}

// Deliver a real open snapshot as a push first. A late successful reply to
// the same token must not restore words withdrawn by a newer event.
for (const reason of ['account', 'session', 'moved', 'blocked', 'locked', 'locked reply', 'missing', 'sign-out']) {
  test(`peer draft: withdraw on ${reason}`, async ({ hq: { app, page: main, server } }) => {
    const studio = new Fixture()
    try {
      const { page, owner, peer, home, box, send } = await pair(app, main, server, studio, false)
      await peer.click()
      await box.fill('Private draft')
      await expect(send).toBeEnabled()
      await home.click()
      await expect(page.locator('#composer')).toHaveValue('Different host draft')
      await app.evaluate(({ ipcMain }, reason) => {
        const handlers = (ipcMain as any)._invokeHandlers, call = handlers.get('hq:call')
        handlers.set('hq:call', async (event: any, key: string, q: any) => {
          const result = await call(event, key, q)
          if (key !== 'linkedChat' || q.action !== 'open') return result
          const view = { ...result, rows: [], writable: false, disconnected: true }
          if (reason === 'account' || reason === 'session') view.owner = { ...result.owner, [reason]: 'replacement' }
          if (reason === 'missing') delete view.owner
          if (['account', 'session', 'missing'].includes(reason)) view.rows = result.rows
          if (reason === 'moved') view.moved = true
          if (reason === 'locked' || reason === 'locked reply') view.blocked = 'This chat is read-only.'
          if (reason === 'blocked') { view.blocked = 'This chat is read-only.'; view.disconnected = false }
          await new Promise<void>(resolve => {
            ;(globalThis as any).withdraw = () => {
              if (reason !== 'sign-out' && reason !== 'locked reply') event.sender.send('hq:event', { kind: 'linkedChat', token: q.token, view })
              resolve()
            }
          })
          return reason === 'locked reply' ? view : result
        })
      }, reason)
      await peer.click()
      await expect(box).toHaveValue('Private draft')
      await expect(send).toBeDisabled()
      await expect.poll(() => app.evaluate(() => !!(globalThis as any).withdraw)).toBe(true)
      if (reason === 'sign-out') {
        await owner.evaluate(() => window.hq.call('gatewaySignOut', undefined)).catch(e => { if (!owner.isClosed()) throw e })
        await expect(peer).toHaveCount(0)
      }
      await app.evaluate(() => (globalThis as any).withdraw())
      await page.evaluate(() => new Promise<void>(ok => requestAnimationFrame(() => requestAnimationFrame(() => ok()))))
      expect(await box.evaluateAll(boxes => boxes.map(box => (box as HTMLTextAreaElement).value))).not.toContain('Private draft')
      await expect(page.locator('.all-gateway-chat .message')).toHaveCount(0, { timeout: 500 })
      expect(sent(studio)).toEqual([])
      expect(sent(server)).toEqual([])
    } finally {
      for (const socket of studio.gateway.clients) socket.terminate()
      studio.gateway.close()
    }
  })
}
