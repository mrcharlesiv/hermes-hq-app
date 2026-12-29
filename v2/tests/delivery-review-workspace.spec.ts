import { expect, jasper, test } from './support/fixture'

test.use({ withAgent: true, visualReferences: true })

for (const outcome of ['unstaged', 'rejected-ipc', 'changed-session'] as const) test(`review: ${outcome} ${outcome === 'changed-session' ? 'keeps the existing queue pause' : 'keeps confirming and releases waiting messages in order'}`, async ({ hq: { app, page, server, resize } }, info) => {
  test.setTimeout(155000)
  await jasper(page)
  server.interruptSubmit = outcome === 'changed-session' ? 'before' : 'unidentified'
  server.authority.bare = true
  await app.evaluate(({ ipcMain }, outcome) => {
    const handlers = (ipcMain as any)._invokeHandlers, real = handlers.get('hq:call')
    let first = true
    Object.assign(globalThis, { reviewDraftReads: 0, reviewNewSession: false, reviewQueueTrace: [] })
    handlers.set('hq:call', async (event: unknown, key: string, q: any) => {
      if (['open', 'outbox', 'outboxDraft'].includes(key)) (globalThis as any).reviewQueueTrace.push([key, q?.action, q?.sid])
      if (key === 'outboxDraft') (globalThis as any).reviewDraftReads++
      if (key === 'open' && q.profile === 'jasper' && (globalThis as any).reviewNewSession)
        return { ...await real(event, key, q), sid: 'replacement-main', rows: [] }
      if (key === 'send' && first) {
        first = false
        ;(globalThis as any).reviewSendId = q.id
        await new Promise<void>(resolve => { (globalThis as any).releaseReviewSend = resolve })
        const result = await real(event, key, q)
        if (outcome === 'rejected-ipc') throw Error('Connection closed after submission')
        return { ...result, failure: undefined }
      }
      return real(event, key, q)
    })
  }, outcome)
  const box = page.locator('#composer')
  for (const words of ['Uncertain paper note', 'Second paper note', 'Third paper note']) {
    await box.fill(words)
    await box.press('Enter')
    await expect(box).toHaveValue('')
  }
  await expect(page.getByRole('region', { name: 'Queued messages' })).toContainText('Third paper note')
  await app.evaluate(() => (globalThis as any).releaseReviewSend())
  const delivery = page.locator('.delivery').first()
  await expect(delivery).toContainText('Confirming delivery…')
  await expect(delivery.getByRole('button', { name: 'Edit', exact: true })).toHaveCount(0)
  server.interruptSubmit = undefined
  if (outcome === 'changed-session') {
    await app.evaluate(() => { (globalThis as any).reviewNewSession = true })
    server.send('jasper', 'jasper-main', 'session.replay_gap', {})
    await expect(page.getByRole('region', { name: 'Queued messages' }).getByRole('status')).toContainText('Queue Paused')
    console.log('REVIEW_QUEUE_TRACE', JSON.stringify(await app.evaluate(() => (globalThis as any).reviewQueueTrace)))
    expect(await app.evaluate(() => (globalThis as any).reviewDraftReads)).toBe(0)
    expect(server.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(1)
    return
  }
  await resize(520, 500)
  for (const theme of ['light', 'dark']) {
    await page.evaluate(t => { document.documentElement.dataset.theme = t }, theme)
    await delivery.screenshot({ path: info.outputPath(`confirming-${theme}.png`), scale: 'css' })
  }
  await expect(delivery).toContainText('We couldn’t tell whether your message arrived.', { timeout: 130000 })
  await expect(delivery.getByRole('button')).toHaveText('Dismiss')
  await expect.poll(() => server.calls.filter(c => c.method === 'prompt.submit').map(c => c.params.text), { timeout: 15000 }).toEqual([...Array(6).fill('Uncertain paper note'), 'Second paper note', 'Third paper note'])
  expect(server.authority.executions).toBe(3)
  await expect(page.getByRole('region', { name: 'Queued messages' })).toHaveCount(0)
  for (const theme of ['light', 'dark']) {
    await page.evaluate(t => { document.documentElement.dataset.theme = t }, theme)
    await delivery.screenshot({ path: info.outputPath(`exhausted-${theme}.png`), scale: 'css' })
  }
  const id = await app.evaluate(() => (globalThis as any).reviewSendId)
  const rows = server.threads.get('jasper-main')!
  rows.find(r => r.role === 'user' && r.text === 'Uncertain paper note')!.input_id = id
  const reads = server.calls.filter(c => c.method === 'session.resume').length
  server.send('jasper', 'jasper-main', 'session.replay_gap', {})
  await expect.poll(() => server.calls.filter(c => c.method === 'session.resume').length).toBeGreaterThan(reads)
  await expect(page.locator('.chat .message.user').filter({ hasText: 'Uncertain paper note' })).toHaveCount(1)
  await expect(delivery).toHaveCount(0)
  expect(new Set(server.calls.filter(c => c.method === 'prompt.submit').map(c => c.params.input_id)).size).toBe(3)
  await expect.poll(() => server.calls.filter(c => c.method === 'prompt.submit').length).toBe(8)
})


test('review: a local decision recovery copy can be dismissed at its bubble without sending', async ({ hq: { app, page, server, resize } }, info) => {
  server.threads.get('jasper-main')!.push({ role: 'tool', row_id: 772, name: 'draft_message', tool_call_id: 'review-note', args: { app: 'Mail', to: 'June', body: 'Review the paper sample' }, text: '{"ok":true}' })
  await app.evaluate(({ ipcMain }) => {
    const handlers = (ipcMain as any)._invokeHandlers, real = handlers.get('hq:call')
    let pending = true
    Object.assign(globalThis, { decisionRemovals: 0 })
    handlers.set('hq:call', async (event: unknown, key: string, q: any) => {
      if (key === 'answerCard' && pending) throw Error('We couldn’t tell whether your answer arrived. Dismiss this to answer again; nothing is sent when you dismiss it.')
      if (key === 'recoveryList') return pending ? [{ id: 'local-review-decision', profile: 'jasper', sid: 'jasper-main', cardSource: 'call:review-note', text: 'Send the paper sample', files: [], time: 2000 }] : []
      if (key === 'recoveryRemove' && q.id === 'local-review-decision') { pending = false; (globalThis as any).decisionRemovals++; return }
      return real(event, key, q)
    })
  })
  await page.getByTitle('Jasper', { exact: true }).click()
  const card = page.getByRole('article', { name: 'Mail draft' })
  await card.getByRole('button', { name: 'Edit draft' }).click()
  await card.getByRole('button', { name: 'Send', exact: true }).click()
  const status = page.locator('.delivery').filter({ hasText: 'answer arrived' })
  await expect(status).toContainText('Dismiss')
  await resize(520, 500)
  for (const theme of ['light', 'dark']) {
    await page.evaluate(t => { document.documentElement.dataset.theme = t }, theme)
    await status.screenshot({ path: info.outputPath(`decision-dismiss-${theme}.png`), scale: 'css' })
  }
  await status.getByRole('button', { name: 'Dismiss', exact: true }).click()
  await expect(status).toHaveCount(0)
  expect(await app.evaluate(() => (globalThis as any).decisionRemovals)).toBe(1)
  expect(server.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(0)
  await card.getByRole('button', { name: 'Edit draft' }).click()
  await card.getByRole('button', { name: 'Send', exact: true }).click()
  await expect.poll(() => server.calls.filter(c => c.method === 'prompt.submit').length).toBe(1)
})
