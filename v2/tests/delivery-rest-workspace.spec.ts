import { expect, jasper, test } from './support/fixture'
import type { Page } from '@playwright/test'
import { createHash } from 'node:crypto'

async function search(page: Page, query: string) {
  await page.getByRole('button', { name: 'Search', exact: true }).click()
  const box = page.getByRole('dialog', { name: 'Search' }).getByRole('combobox')
  await box.fill(query)
  await box.press('Enter')
}

test.use({ withAgent: true, visualReferences: true })

test('a lost hosted-group receipt is settled by its exact namespaced event without another send', async ({ hq: { page, server, resize } }, info) => {
  await jasper(page)
  const room = { room_id: 'studio-delivery', name: 'Studio delivery', revision: 1, latest_seq: 0,
    members: [{ profile: 'default', member_id: 'seat-a', handle: 'hermes', display_name: 'HQ' },
      { profile: 'jasper', member_id: 'seat-b', handle: 'jasper', display_name: 'Jasper' }] }
  server.rooms.push(room)
  server.roomLogs.set(room.room_id, [])
  server.roomDrivers.set(room.room_id, { routing_modes: ['everyone'], pending_actions: [], working: false, blocked: false })
  server.send('default', '', 'groups.changed', { room_ids: [room.room_id] })
  await page.getByTitle(room.name, { exact: true }).click()
  await expect(page.locator('.chat-name')).toHaveText(room.name)
  const real = server.answer.bind(server)
  server.answer = (profile, method, params) => {
    const result = real(profile, method, params)
    if (method === 'groups.send') {
      const log = server.roomLogs.get(room.room_id)!
      log.find(e => e.event_id === params.event_id)!.event_id = 'user:' + createHash('sha256').update(params.event_id).digest('hex')
      throw Error('Connection closed after submission')
    }
    return result
  }
  await page.locator('#composer').fill('Review the studio sketch')
  await page.locator('#composer').press('Enter')
  await expect.poll(() => server.calls.filter(c => c.method === 'groups.send').length).toBe(1)
  await expect.poll(() => page.evaluate(() => window.hq.call('recoveryList', undefined)), { timeout: 20000 }).toEqual([])
  await expect(page.locator('.delivery')).toHaveCount(0)
  await expect(page.locator('.chat .message.user').filter({ hasText: 'Review the studio sketch' })).toHaveCount(1)
  expect(server.roomLogs.get(room.room_id)!.filter(e => e.kind === 'message.user')).toHaveLength(1)
  expect(server.calls.filter(c => c.method === 'groups.send')).toHaveLength(1)
  await expect(page.getByText('Connection closed after submission', { exact: true })).toBeHidden({ timeout: 15000 })
  await resize(520, 500)
  for (const theme of ['light', 'dark']) {
    await page.evaluate(t => { document.documentElement.dataset.theme = t }, theme)
    await page.locator('.chat').screenshot({ path: info.outputPath(`group-settled-${theme}.png`), scale: 'css' })
  }
})

test('an uncertain decision is read-only and never enters ordinary send settlement', async ({ hq: { app, page, server, resize } }, info) => {
  await jasper(page)
  await app.evaluate(({ ipcMain }) => {
    const handlers = (ipcMain as any)._invokeHandlers
    const real = handlers.get('hq:call')
    const reads: unknown[] = []
    Object.assign(globalThis, { decisionDeliveryReads: reads })
    handlers.set('hq:call', async (event: unknown, key: string, q: any) => {
      if (key === 'recoveryCheck') reads.push(q)
      const value = await real(event, key, q)
      if (key === 'open' && q.profile === 'jasper') return { ...value, rows: [...value.rows, {
        id: 'answer:uncertain-choice', role: 'user', text: 'Keep the paper sample', time: 2000,
        decision: { id: 'fictional-card', choice: 'keep' }, delivery: 'unknown', protectedTurn: true,
      }] }
      return value
    })
  })
  await page.reload()
  const status = page.locator('.delivery')
  await expect(status).toContainText('We couldn’t tell whether your answer arrived.')
  await expect(status.getByRole('button')).toHaveCount(0)
  await resize(520, 500)
  for (const theme of ['light', 'dark']) {
    await page.evaluate(t => { document.documentElement.dataset.theme = t }, theme)
    await status.screenshot({ path: info.outputPath(`decision-neutral-${theme}.png`), scale: 'css' })
  }
  await page.clock.install()
  await page.clock.fastForward(120000)
  expect(await app.evaluate(() => (globalThis as any).decisionDeliveryReads)).toEqual([])
  expect(server.calls.filter(c => ['prompt.submit', 'approval.respond', 'clarify.respond'].includes(c.method))).toHaveLength(0)
})

test('older journal entries are checked read-only and unresolved copies need only Dismiss', async ({ hq: { app, page, server, resize } }, info) => {
  await jasper(page)
  await app.evaluate(({ ipcMain }) => {
    const handlers = (ipcMain as any)._invokeHandlers
    const real = handlers.get('hq:call')
    let rows = [
      { id: 'legacy-accepted', profile: 'jasper', sid: 'jasper-main', text: 'Older delivered note', files: [], time: 1000 },
      { id: 'legacy-unknown', profile: 'jasper', sid: 'jasper-main', text: 'Older uncertain note', files: [], time: 2000 },
    ]
    const checks: unknown[] = []
    Object.assign(globalThis, { deliveryRestChecks: checks })
    handlers.set('hq:call', (event: unknown, key: string, q: any) => {
      if (key === 'recoveryList') return rows
      if (key === 'recoveryCheck') {
        checks.push(q)
        if (q.id === 'legacy-accepted') {
          rows = rows.filter(r => r.id !== q.id)
          return 'accepted'
        }
        return 'uncertain'
      }
      if (key === 'recoveryRemove') { rows = rows.filter(r => r.id !== q.id); return }
      return real(event, key, q)
    })
  })
  await search(page, 'Unconfirmed messages')
  const dialog = page.getByRole('dialog')
  await expect(dialog).not.toContainText('Older delivered note')
  await expect(dialog).toContainText('Older uncertain note')
  await expect(dialog).toContainText('We couldn’t tell whether your message arrived.')
  await expect(dialog.getByText('Check delivery', { exact: true })).toHaveCount(0)
  expect(await app.evaluate(() => (globalThis as any).deliveryRestChecks)).toEqual([
    { profile: 'jasper', id: 'legacy-accepted' }, { profile: 'jasper', id: 'legacy-unknown' },
  ])
  await resize(520, 500)
  for (const theme of ['light', 'dark']) {
    await page.evaluate(t => { document.documentElement.dataset.theme = t }, theme)
    await dialog.screenshot({ path: info.outputPath(`older-journal-${theme}.png`), scale: 'css' })
  }
  await dialog.getByText('Dismiss', { exact: true }).click()
  await dialog.getByText('Remove copy', { exact: true }).click()
  await expect(dialog).toContainText('No messages awaiting review.')
  expect(server.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(0)
})

for (const missing of [false, true]) test(`an older journal opens as a neutral read-only bubble, not an editable second draft (missing file: ${missing})`, async ({ hq: { app, page, server, resize } }, info) => {
  await jasper(page)
  await app.evaluate(({ ipcMain }, missing) => {
    const handlers = (ipcMain as any)._invokeHandlers
    const real = handlers.get('hq:call')
    handlers.set('hq:call', (event: unknown, key: string, q: any) => {
      if (key === 'recoveryReview' && q.profile === 'jasper') return { accepted: [], waiting: [{
        payload: { id: 'older', profile: 'jasper', sid: 'jasper-main', text: 'Older uncertain note', files: missing ? [{ id: 'missing:old', name: 'old.txt', missing: true, mime: 'text/plain', bytes: 0 }] : [] }, time: 2000,
      }] }
      return real(event, key, q)
    })
  }, missing)
  await page.reload()
  const status = page.locator('.delivery')
  await expect(status).toContainText('We couldn’t tell whether your message arrived.')
  await expect(status.getByRole('button')).toHaveCount(1)
  await expect(page.locator('#composer')).toHaveValue('')
  await resize(520, 500)
  for (const theme of ['light', 'dark']) {
    await page.evaluate(t => { document.documentElement.dataset.theme = t }, theme)
    await status.screenshot({ path: info.outputPath(`older-bubble-${theme}.png`), scale: 'css' })
  }
  expect(server.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(0)
  await status.getByRole('button', { name: 'Dismiss' }).click()
  await expect(status).toHaveCount(0)
})
