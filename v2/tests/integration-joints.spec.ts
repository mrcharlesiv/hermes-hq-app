import { setTimeout as delay } from 'node:timers/promises'
import { test, expect, jasper, Fixture } from './support/fixture'
import { base, installStudio } from './support/studio'
import type { ElectronApplication, Page } from '@playwright/test'

const peers: Fixture[] = []
async function enterCombined(app: ElectronApplication, page: Page) {
  const studio = new Fixture(); peers.push(studio)
  await installStudio(app, studio)
  await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
  await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio', stayInPicker: true }), base)
  await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
  await page.locator('.side-top .page-heading button').click()
  await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
}
test.afterEach(() => {
  for (const peer of peers.splice(0)) {
    for (const socket of peer.gateway.clients) socket.terminate()
    peer.gateway.close()
  }
})

test.use({ withAgent: true })

for (const combined of [false, true]) test(`integration: deferred previews do not lose personal unread or admit Bot replies (${combined ? 'combined' : 'single'})`, async ({ hq: { page, server, app } }) => {
  await jasper(page)
  if (combined) {
    await enterCombined(app, page)
    await page.getByRole('button', { name: 'Milo · This Mac', exact: true }).click()
  } else await page.locator('#bot-list .bot-button[data-profile="milo"]').click()
  await expect(page.locator('.chat-title')).toContainText('Milo')
  const row = combined ? page.getByRole('button', { name: 'Jasper · This Mac', exact: true }) : page.locator('#bot-list .bot-button[data-profile="jasper"]').first()
  const unread = async () => combined ? /\bunread\b/.test(await row.locator('..').getAttribute('class') ?? '') : await row.locator('.unread-dot').count() > 0
  await expect.poll(unread).toBe(false)
  await app.evaluate(({ ipcMain }) => {
    const handlers = (ipcMain as any)._invokeHandlers, call = handlers.get('hq:call')
    handlers.set('hq:call', (event: unknown, key: string, value: any) => key === 'preview' && value?.profile === 'jasper'
      ? new Promise(() => {}) : call(event, key, value))
  })
  const emit = (run: string, rowId: number, text: string, withheld: boolean) => {
    server.threads.get('jasper-main')!.push({ role: 'assistant', row_id: rowId, admission_id: run, text, timestamp: Date.now() / 1000,
      ...(withheld ? { display_metadata: { bot_reply_withheld: true, silence_admission_id: run } } : {}) })
    server.send('jasper', 'jasper-main', 'message.start', {}, run)
    server.send('jasper', 'jasper-main', 'message.delta', { text, offset: 0, segment: 1 }, run)
    server.send('jasper', 'jasper-main', 'message.complete', { status: 'completed', persisted_turn: { final_assistant_row_id: rowId } }, run)
  }
  emit('internal-proof', 801, 'Internal routing sample', true)
  await expect.poll(() => server.calls.filter(call => call.method === 'session.transcript' && call.params.limit === 48).length).toBeGreaterThan(0)
  await delay(250)
  await expect.poll(unread).toBe(false)
  emit('personal-proof', 802, 'The paper samples are ready.', false)
  await expect.poll(unread, { timeout: 5000 }).toBe(true)
  await expect(page.locator('.chat-title')).toContainText('Milo')
})

for (const scenario of ['idle', 'waiting', 'stopping'] as const) test(`integration: one minute with ${scenario} has no second read loop`, async ({ hq: { page, server, app } }) => {
  test.setTimeout(110000)
  server.profiles = server.profiles.filter(bot => ['default', 'jasper', 'milo', 'atlas'].includes(bot.name))
  await page.reload(); await jasper(page)
  await enterCombined(app, page)
  await app.evaluate(({ ipcMain }) => {
    const handlers = (ipcMain as any)._invokeHandlers, call = handlers.get('hq:call')
    ;(globalThis as any).integrationCalls = []
    handlers.set('hq:call', (event: unknown, key: string, value: any) => {
      if (['sessions', 'preview', 'open'].includes(key)) (globalThis as any).integrationCalls.push({ key, at: Date.now() })
      return call(event, key, value)
    })
  })
  await delay(1500)
  const wire: { method: string; at: number }[] = []
  const answer = server.answer.bind(server)
  let dropped = false, gated = false, release!: () => void
  const gate = new Promise<void>(resolve => { release = resolve })
  server.answer = (profile, method, params) => {
    wire.push({ method, at: Date.now() })
    if (scenario === 'waiting' && method === 'image.attach_bytes' && !dropped) {
      dropped = true; server.sockets.get(profile)!.terminate()
      return new Promise(() => {})
    }
    if (gated && profile === 'jasper' && method === 'session.resume') return gate.then(() => answer(profile, method, params))
    if (scenario === 'stopping' && method === 'session.interrupt') return { ok: true }
    return answer(profile, method, params)
  }
  const started = Date.now()
  try {
    if (scenario === 'waiting') {
      const draft = page.locator('#composer')
      await draft.fill('Review the paper sample')
      await draft.evaluate(el => {
        const canvas = document.createElement('canvas'); canvas.width = canvas.height = 2
        const bytes = Uint8Array.from(atob(canvas.toDataURL().split(',')[1]), c => c.charCodeAt(0))
        const data = new DataTransfer(); data.items.add(new File([bytes], 'sample.png', { type: 'image/png' }))
        el.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
      })
      await expect(page.locator('.attachment-tray .file-chip')).toHaveCount(1)
      await draft.press('Enter')
      await expect(page.locator('.delivery')).toContainText('Waiting for connection', { timeout: 25000 })
      await page.getByRole('button', { name: 'Milo · This Mac', exact: true }).click()
      gated = true
      await page.getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
      expect(server.calls.filter(call => call.method === 'prompt.submit')).toHaveLength(0)
      gated = false; release()
      await expect.poll(() => server.calls.filter(call => call.method === 'prompt.submit').length, { timeout: 20000 }).toBe(1)
      await expect(page.locator('.delivery')).toHaveCount(0)
    }
    if (scenario === 'stopping') {
      server.active.set('jasper-main', 'hidden-proof')
      server.send('jasper', 'jasper-main', 'message.start', { display_kind: 'hidden' }, 'hidden-proof')
      await expect(page.getByRole('button', { name: 'Stop reply' })).toBeVisible()
      await page.locator('#composer').fill('Review the queued paper')
      await page.locator('#composer').press('Enter')
      await expect(page.locator('.queue')).toHaveCount(1)
      await page.locator('.queue').getByRole('button', { name: 'Stop and Send' }).click()
      await expect(page.locator('.queue').getByRole('button', { name: 'Stopping…' })).toBeDisabled()
    }
    for (let seq = 1; seq <= 12; seq++) {
      await delay(Math.max(0, started + seq * 5000 - Date.now()))
      const payload = { profiles: ['atlas'], changes: [{ profile: 'atlas', seq, session_ids: ['atlas-main'] }], broadcast_id: `integration:${seq}` }
      for (const socket of server.gateway.clients) if (scenario !== 'idle' && socket.readyState === 1)
        socket.send(JSON.stringify({ jsonrpc: '2.0', method: 'event', params: { type: 'sessions.changed', session_id: '', payload } }))
    }
    const ended = started + 60000
    const ipc = await app.evaluate(() => (globalThis as any).integrationCalls as { key: string; at: number }[])
    const count = (method: string) => wire.filter(call => call.method === method && call.at >= started && call.at < ended).length
    const preview = ipc.filter(call => call.key === 'preview' && call.at >= started && call.at < ended).length
    console.log('INTEGRATION_MINUTE', JSON.stringify({ scenario, ms: 60000, list: count('session.list'), preview, resume: count('session.resume') }))
    expect(count('session.list')).toBeLessThanOrEqual(60)
    expect(preview).toBeLessThanOrEqual(24)
    expect(count('session.resume')).toBeLessThanOrEqual(12)
    if (scenario === 'waiting') expect(server.calls.filter(call => call.method === 'prompt.submit')).toHaveLength(1)
    if (scenario === 'stopping') expect(server.calls.filter(call => call.method === 'prompt.submit')).toHaveLength(1)
  } finally { gated = false; release(); server.answer = answer }
})
