import { expect, test, jasper, type Session } from './support/fixture'
test.use({ withAgent: true })
const queue = (hq: Session) => hq.page.locator('.queue').getByRole('button', { name: 'Edit queued message' })
const intent = (hq: Session) => [...hq.server.queueReceipts.values()].map((q) => q.text)
async function type(hq: Session, text: string) {
  const box = hq.page.locator('#composer')
  await box.fill(text)
  await expect(hq.page.locator('.compose-bar .send')).toBeEnabled()
  await box.press('Enter')
  await expect(box).toHaveValue('')
}
async function begin(hq: Session) {
  await jasper(hq.page)
  await type(hq, 'hold while I check')
  await expect(hq.page.getByRole('button', { name: 'Stop reply' })).toBeVisible()
}
async function unchanged(hq: Session, key: 'Enter' | 'Escape') {
  await begin(hq)
  const box = hq.page.locator('#composer')
  await box.evaluate((target) => {
    const data = new DataTransfer()
    data.items.add(new File(['sample'], 'draft.txt', { type: 'text/plain' }))
    target.dispatchEvent(
      new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }),
    )
  })
  await expect(hq.page.locator('.attachment-tray')).toContainText('draft.txt')
  await type(hq, 'Review the file')
  await expect(queue(hq)).toHaveCount(1)
  await type(hq, 'Then write the summary')
  await expect(queue(hq)).toHaveCount(2)
  await queue(hq).first().click()
  const edit = hq.page.getByRole('textbox', { name: 'Queued message' })
  await expect(edit).toHaveValue('Review the file')
  await expect(hq.page.locator('.queued-edit').getByRole('button', { name: 'Save' })).toBeDisabled()
  const offset = hq.server.calls.length
  await edit.press(key)
  // Wait for a possible replacement cycle to finish. Escape should be a clean cancellation.
  await expect(edit).toHaveCount(0)
  await expect(queue(hq)).toHaveCount(2)
  await expect(queue(hq).first()).toBeEnabled()
  const actions = hq.server.calls
    .slice(offset)
    .map((c) => c.method)
    .filter((m) => ['prompt.cancel', 'file.attach', 'prompt.submit', 'prompt.replace_queued'].includes(m))
  expect(hq.server.queueReceipts.size).toBe(2)
  expect(actions).toEqual([])
}
test('control: Escape leaves an unchanged queued file alone', async ({ hq }) => unchanged(hq, 'Escape'))
test('Enter in unchanged edit with disabled Save must not cancel and resubmit the file', async ({ hq }) =>
  unchanged(hq, 'Enter'))

async function holdQueueEdit(hq: Session) {
  await begin(hq)
  await type(hq, 'First')
  await expect(queue(hq)).toHaveCount(1)
  await type(hq, 'Second')
  await expect(queue(hq)).toHaveCount(2)
  expect(intent(hq)).toEqual(['First', 'Second'])
  const answer = hq.server.answer.bind(hq.server)
  let release!: () => void
  const wait = new Promise<void>((done) => {
    release = done
  })
  // Deliver the immediate mutation and its session.info now. Delay only the RPC confirmation.
  hq.server.answer = (profile, method, params) => {
    const result = answer(profile, method, params)
    if (method === 'prompt.replace_queued' && params.text === 'First revised') return wait.then(() => result)
    return result
  }
  await queue(hq).first().click()
  const edit = hq.page.getByRole('textbox', { name: 'Queued message' })
  await edit.fill('First revised')
  await expect(hq.page.locator('.queue')).not.toContainText('end of the queue')
  await edit.press('Enter')
  await expect.poll(() => intent(hq)).toEqual(['Second', 'First revised'])
  return release
}

async function insertDuringEdit(hq: Session, concurrent: boolean) {
  const release = await holdQueueEdit(hq)
  try {
    if (concurrent) {
      await type(hq, 'Third')
      await expect(hq.page.locator('.outbox')).toContainText('Third')
      expect(intent(hq)).toEqual(['Second', 'First revised'])
    }
  } finally {
    release()
  }
  await expect.poll(() => hq.server.calls.filter((c) => c.method === 'prompt.replace_queued').length).toBe(2)
  await expect(queue(hq).first()).toBeEnabled()
  if (!concurrent) await type(hq, 'Third')
  await expect(queue(hq)).toHaveCount(3)
  await expect(hq.page.locator('.outbox')).toHaveCount(0)
  await expect(hq.page.locator('.queue > div > .ellipsis')).toContainText([
    'First revised',
    'Second',
    'Third',
  ])
  expect(intent(hq)).toEqual(['First revised', 'Second', 'Third'])
}
test('control: sequential queue edit preserves message order', async ({ hq }) => insertDuringEdit(hq, false))
test('sending during a queue edit must not jump over an earlier message', async ({ hq }) =>
  insertDuringEdit(hq, true))

test('a delayed outbox save retires just the queued file and link from an edited draft', async ({ hq }) => {
  const { app, page, server } = hq
  const draft = page.locator('#composer')
  const savedFiles = () => page.evaluate(async () =>
    (await window.hq.call('draftIndex', undefined)).flatMap((d) => d.labels.map((f) => f.name)))
  const uploads = () => server.calls.filter((c) => c.method === 'file.attach').map((c) => c.params.name)
  const attach = async (name: string) => {
    await draft.evaluate((target, name) => {
      const data = new DataTransfer()
      data.items.add(new File([name], name, { type: 'text/plain' }))
      target.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
    }, name)
    await expect(page.locator('.composer .attachment-tray')).toContainText(name)
  }
  const link = async (url: string) => {
    await page.getByRole('button', { name: 'Composer actions' }).click()
    await page.getByRole('menuitem', { name: 'Add link…' }).click()
    await page.getByRole('textbox', { name: 'Web address' }).fill(url)
    await page.getByRole('button', { name: 'Attach', exact: true }).click()
  }
  const release = await holdQueueEdit(hq)
  try {
    await app.evaluate(({ ipcMain, BrowserWindow }) => {
      type Handler = (event: unknown, key: string, payload: unknown) => Promise<unknown>
      const handler = (ipcMain as unknown as { _invokeHandlers: Map<string, Handler> })._invokeHandlers.get('hq:call')!
      BrowserWindow.getAllWindows()[0].webContents.ipc.handle('hq:call', async (event, key, payload) => {
        const answer = await handler(event, key, payload)
        if (key === 'outbox' && payload?.action === 'add')
          await new Promise<void>((done) => Reflect.set(globalThis, 'finishOutboxSave', done))
        return answer
      })
    })
    await draft.fill('Third')
    await attach('Third.txt')
    await link('https://example.com/third')
    await draft.press('Enter')
    await expect.poll(() => app.evaluate(() => Reflect.has(globalThis, 'finishOutboxSave'))).toBe(true)
    await draft.fill('Fourth')
    await attach('Fourth.txt')
    await link('https://example.com/fourth')
    await expect.poll(savedFiles).toEqual(['Third.txt', 'Fourth.txt'])
    await app.evaluate(() => Reflect.get(globalThis, 'finishOutboxSave')())
    await expect(page.locator('.outbox')).toContainText('Third')
    await expect.poll(savedFiles).toEqual(['Fourth.txt'])
    await expect(draft).toHaveValue('Fourth')
    const tray = page.locator('.composer .attachment-tray')
    await expect(tray.locator('.file-chip')).toHaveCount(2)
    await expect(tray.locator('.file-chip:not(.draft-link)')).toContainText('Fourth.txt')
    await expect(tray.locator('.draft-link')).toHaveAttribute('title', 'https://example.com/fourth')
  } finally {
    release()
  }
  // The local outbox also has Edit buttons. Wait for the receiver's queue.
  await expect.poll(() => intent(hq).length).toBe(3)
  await expect(page.locator('.outbox')).toHaveCount(0)
  await expect(queue(hq)).toHaveCount(3)
  expect(uploads()).toEqual(['Third.txt'])
  expect(intent(hq)[2]).toContain('example.com/third')
  expect(intent(hq)[2]).not.toContain('example.com/fourth')
  await draft.press('Enter')
  await expect.poll(() => intent(hq).length).toBe(4)
  await page.locator('.queue').getByRole('button', { name: 'Show 1 More' }).click()
  await expect(queue(hq)).toHaveCount(4)
  expect(uploads()).toEqual(['Third.txt', 'Fourth.txt'])
  expect(intent(hq)[3]).toContain('example.com/fourth')
  expect(intent(hq)[3]).not.toContain('example.com/third')
  await expect.poll(savedFiles).toEqual([])
})

test('an inline reply waits for the queue edit and preserves both drafts', async ({ hq }) => {
  const { page } = hq
  await hq.resize(1440, 900)
  const release = await holdQueueEdit(hq)
  const draft = page.locator('#composer')
  const bar = page.locator('.selection-quote-bar')
  const reply = bar.getByRole('textbox', { name: 'Reply to this' })
  const send = bar.getByRole('button', { name: 'Queue message' })
  try {
    await draft.fill('For later')
    const origin = page.locator('.chat .assistant .markdown').filter({ hasText: 'Bring both samples' }).first()
    await origin.scrollIntoViewIfNeeded()
    await origin.evaluate((node) => {
      node.closest<HTMLElement>('.bubble')?.focus({ preventScroll: true })
      const walk = document.createTreeWalker(node, NodeFilter.SHOW_TEXT)
      const quote = 'a pencil'
      let target: Node | null
      while ((target = walk.nextNode())) {
        const at = target.textContent!.indexOf(quote)
        if (at < 0) continue
        const range = document.createRange()
        range.setStart(target, at)
        range.setEnd(target, at + quote.length)
        const selection = getSelection()!
        selection.removeAllRanges()
        selection.addRange(range)
        document.dispatchEvent(new Event('selectionchange'))
        return
      }
      throw Error('The fixture reply has no pencil.')
    })
    await reply.fill('Third')
    await expect(send).toBeDisabled()
    await reply.press('Enter')
    await expect(reply).toHaveValue('Third')
    expect(intent(hq)).toEqual(['Second', 'First revised'])
  } finally {
    release()
  }
  await expect(send).toBeEnabled()
  await expect(reply).toHaveValue('Third')
  expect(intent(hq)).toEqual(['First revised', 'Second'])
  await reply.press('Enter')
  await expect.poll(() => intent(hq)).toEqual(['First revised', 'Second', '> a pencil\n\nThird'])
  await expect(bar).toHaveCount(0)
  await expect(draft).toHaveValue('For later')
})
