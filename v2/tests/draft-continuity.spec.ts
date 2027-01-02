import { execFileSync } from 'node:child_process'
import { once } from 'node:events'
import { expect, jasper, test, type Session } from './support/fixture'
import { hold } from './support/hold'

test.use({ withAgent: true })
const name = 'Sample list.txt'
const sent = (hq: Session) => hq.server.calls.filter((c) => c.method === 'prompt.submit')
const saved = (hq: Session) => hq.page.evaluate(async () =>
  (await window.hq.call('draftIndex', undefined)).flatMap((entry) => entry.labels.map((file) => file.name)))

async function paste(hq: Session, holdRead = false) {
  await hq.page.locator('#composer').evaluate((target, { name, holdRead }) => {
    const clipboardData = new DataTransfer()
    clipboardData.items.add(new File(['Two samples'], name, { type: 'text/plain' }))
    if (holdRead) {
      const read = File.prototype.arrayBuffer
      const ready = new Promise<void>((done) => Reflect.set(window, 'finishRead', done))
      File.prototype.arrayBuffer = async function () {
        if (this.name === name) {
          File.prototype.arrayBuffer = read
          await ready
        }
        return read.call(this)
      }
    }
    target.dispatchEvent(new ClipboardEvent('paste', { clipboardData, bubbles: true, cancelable: true }))
  }, { name, holdRead })
}

test('a pending paste holds Return and Send until another explicit submission', async ({ hq }, info) => {
  const { page } = hq
  await jasper(page)
  const box = page.locator('#composer')
  const send = page.locator('.composer button.send')
  await box.fill('Check the list')
  await paste(hq, true)
  await expect(send).toBeDisabled()
  await expect(page.locator('.file-preparation')).toContainText('Preparing attachments')
  await box.press('Enter')
  await expect(box).toHaveValue('Check the list')
  await box.fill('Check the list again')
  await page.locator('.composer').screenshot({ path: info.outputPath('preparing-a-file.png') })
  expect(sent(hq)).toHaveLength(0)
  await page.evaluate(() => Reflect.get(window, 'finishRead')())
  await expect(send).toBeEnabled()
  await expect(page.locator('.attachment-tray')).toContainText(name)
  expect(sent(hq)).toHaveLength(0)
  await send.click()
  await expect.poll(() => sent(hq).length).toBe(1)
  expect(sent(hq)[0].params.text).toContain('Check the list again')
  expect(sent(hq)[0].params.text).toContain('@file:')
  expect(hq.server.calls.filter((c) => c.method === 'file.attach').map((c) => c.params.name)).toEqual([name])
})

for (const cancel of [true, false]) {
  test((cancel ? 'cancelling a paste' : 'changing Bots') + ' leaves no late chip', async ({ hq }) => {
    const { page } = hq
    await jasper(page)
    const box = page.locator('#composer')
    await box.fill('First question')
    await paste(hq, true)
    const stop = page.getByRole('button', { name: 'Cancel attachment preparation' })
    await expect(stop).toBeVisible()
    if (cancel) await stop.click()
    else await page.locator('.bot-button[data-profile="atlas"]').click()
    await expect(stop).toHaveCount(0)
    await box.fill('Unrelated question')
    await page.evaluate(() => Reflect.get(window, 'finishRead')())
    await expect(page.locator('.composer button.send')).toBeEnabled()
    await box.press('Enter')
    await expect.poll(() => sent(hq).length).toBe(1)
    expect(sent(hq)[0].params.text).toBe('Unrelated question')
    expect(hq.server.calls.some((c) => c.method === 'file.attach')).toBe(false)
    if (!cancel) await page.locator('.bot-button[data-profile="jasper"]').click()
    await expect(page.locator('.attachment-tray')).toHaveCount(0)
    expect(await saved(hq)).toEqual([])
  })
}

test('a second draft saves its file before the earlier text-only receipt and keeps it after reload', async ({ hq }) => {
  const { page, server } = hq
  await jasper(page)
  const receipt = hold()
  const answer = server.answer.bind(server)
  server.answer = (profile, method, params) => method === 'prompt.submit'
    ? receipt.promise.then(() => answer(profile, method, params))
    : answer(profile, method, params)
  const box = page.locator('#composer')
  try {
    await box.fill('First question')
    await box.press('Enter')
    await expect.poll(() => sent(hq).length).toBe(1)
    await box.fill('Review this attachment next')
    await paste(hq)
    await expect.poll(() => saved(hq)).toEqual([name])
  } finally {
    receipt.resolve()
  }
  await expect(page.locator('.message.assistant').filter({ hasText: 'Received First question' })).toBeVisible()
  await page.reload()
  await expect(box).toHaveValue('Review this attachment next')
  await expect(page.locator('.attachment-tray')).toContainText(name)
  await expect(page.locator('.composer button.send')).toBeEnabled()
  await box.press('Enter')
  await expect.poll(() => sent(hq).length).toBe(2)
  expect(sent(hq)[1].params.text).toContain('@file:')
})

async function draftReply(hq: Session) {
  const { page } = hq
  await jasper(page)
  await page.locator('[data-mid="row:11"] .bubble').focus()
  await page.keyboard.press('Shift+F10')
  await page.getByRole('menuitem', { name: 'Reply', exact: true }).click()
  await expect(page.locator('.quote-preview')).toContainText('Bring both samples')
  await page.locator('#composer').fill('How many copies?')
}

test('a draft carries its reviewed reply through reload and a full app restart', async ({ hq }) => {
  await draftReply(hq)
  await hq.page.reload()
  await expect(hq.page.locator('.quote-preview')).toContainText('Bring both samples')
  const { page } = await hq.relaunch()
  await expect(page.locator('.quote-preview')).toContainText('Bring both samples')
  const box = page.locator('#composer')
  await expect(box).toHaveValue('How many copies?')
  await expect(page.locator('.composer button.send')).toBeEnabled()
  await box.press('Enter')
  await expect.poll(() => sent(hq).length).toBe(1)
  expect(sent(hq)[0].params).toMatchObject({ text: 'How many copies?', reply_to: { author: 'assistant', row_id: 11 } })
  await expect(page.locator('.quote-preview')).toHaveCount(0)
})

test('a deleted target requires an explicit cancel before sending plain text', async ({ hq }, info) => {
  const { page, server } = hq
  await draftReply(hq)
  const rows = server.threads.get('jasper-main')!
  server.threads.set('jasper-main', rows.filter((row) => row.row_id !== 11))
  await page.reload()
  await expect(page.locator('.quote-preview')).toContainText('The original message isn’t available')
  await expect(page.locator('.composer button.send')).toBeDisabled()
  await page.locator('#composer').press('Enter')
  expect(sent(hq)).toHaveLength(0)
  await page.locator('.composer').screenshot({ path: info.outputPath('missing-reply.png') })
  await page.getByRole('button', { name: 'Cancel reply' }).click()
  await expect(page.locator('.composer button.send')).toBeEnabled()
  await page.reload()
  await expect(page.locator('#composer')).toHaveValue('How many copies?')
  await expect(page.locator('.composer button.send')).toBeEnabled()
  await expect(page.locator('.quote-preview')).toHaveCount(0)
})

test('a draft survives abrupt termination shortly after typing stops', async ({ hq }) => {
  test.skip(process.platform === 'win32', 'This test verifies the fixture PID with ps before terminating it.')
  await jasper(hq.page)
  const child = hq.app.process()
  const pid = child.pid
  if (!pid || child.exitCode !== null) throw Error('Missing fixture process.')
  expect(await hq.app.evaluate(() => [process.pid, process.env.HQ_BOT_TEST_HOME])).toEqual([pid, hq.dir])
  const words = 'Bring another sheet of paper'
  await hq.page.locator('#composer').pressSequentially(words)
  // This interval is shorter than Chromium's ordinary storage write delay.
  await hq.page.waitForTimeout(1000)
  const command = execFileSync('ps', ['-o', 'command=', '-p', String(pid)], { encoding: 'utf8' })
  expect(command).toContain('--use-mock-keychain')
  const exited = once(child, 'exit')
  expect(child.kill('SIGKILL')).toBe(true)
  await exited
  const { page } = await hq.relaunch()
  await jasper(page)
  await expect(page.locator('#composer')).toHaveValue(words)
})
