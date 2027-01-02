import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import type { Page } from '@playwright/test'
import { expect, test, type Session } from './support/fixture'
import { gateway, openStudio } from './support/open-claw'

test.use({ withAgent: true })

const store = 'hq.linkedDrafts.v1'
const limit = 'Attach up to 50 links per message.'
const unsavedNotice = 'Couldn’t save your latest draft changes. Keep HQ open while it tries again.'

async function addLink(page: Page, url: string) {
  await page.getByRole('dialog').getByRole('button', { name: 'Composer actions' }).click()
  await page.getByRole('menuitem', { name: 'Add link…' }).click()
  await page.getByRole('textbox', { name: 'Web address' }).fill(url)
  await page.getByRole('button', { name: 'Attach', exact: true }).click()
}
/** Refuses only the linked drafts, until the page reloads or `allow` runs. */
const refuseWrites = (page: Page) =>
  page.evaluate((key) => {
    const set = Storage.prototype.setItem
    const remove = Storage.prototype.removeItem
    Storage.prototype.setItem = function (name, value) {
      if (name === key) throw new DOMException('Full', 'QuotaExceededError')
      set.call(this, name, value)
    }
    Storage.prototype.removeItem = function (name) {
      if (name === key) throw new DOMException('Full', 'QuotaExceededError')
      remove.call(this, name)
    }
    Reflect.set(window, 'hqAllowWrites', () => {
      Storage.prototype.setItem = set
      Storage.prototype.removeItem = remove
    })
  }, store)
const allowWrites = (page: Page) => page.evaluate(() => (Reflect.get(window, 'hqAllowWrites') as () => void)())
const stored = (page: Page, text: string) =>
  page.evaluate(([key, words]) => !!localStorage.getItem(key)?.includes(words), [store, text])

async function linkedHermes(hq: Session, studio: Awaited<ReturnType<typeof gateway>>) {
  const remote = await openStudio(hq, studio)
  const win = await hq.app.browserWindow(remote)
  await win.evaluate((w) => w.setSize(1200, 860))
  await win.dispose()
  await remote.getByRole('button', { name: 'Create chat or section', exact: true }).click()
  await remote.getByRole('menuitem', { name: 'Add Bots from gateways' }).click()
  const picker = remote.getByRole('dialog', { name: 'Add Bots from gateways' })
  await picker.getByRole('searchbox').fill('Jasper')
  await picker.getByRole('switch', { name: /Jasper.*Local Hermes/ }).click()
  await remote.getByRole('button', { name: 'Done', exact: true }).click()
  await remote.getByRole('region', { name: 'Linked Bots' }).getByRole('button', { name: /Jasper/ }).click()
  const chat = remote.getByRole('dialog', { name: /^Jasper · / })
  const input = chat.locator('#linked-composer')
  await expect(input).toBeEditable()
  return { remote, chat, input }
}

test('/find keeps the attached link and the quoted reply of the draft', async ({ hq }) => {
  const studio = await gateway(false)
  try {
    const { remote, chat, input } = await linkedHermes(hq, studio)
    await addLink(remote, 'https://example.com/inks')
    await chat.locator('.transcript .message.assistant .bubble').last().click({ button: 'right', position: { x: 12, y: 6 } })
    await remote.getByRole('menuitem', { name: 'Reply', exact: true }).click()
    await expect(chat.locator('.quote-preview')).toBeVisible()
    await input.fill('/find Friday')
    await input.press('Enter')
    const find = chat.getByRole('textbox', { name: 'Find in chat' })
    await expect(find).toHaveValue('Friday')
    await find.press('Escape')
    await expect(find).toHaveCount(0)
    await expect(input).toHaveValue('')
    await expect(chat.locator('.attachment-tray')).toContainText('example.com/inks')
    await expect(chat.locator('.quote-preview')).toBeVisible()
    expect(await stored(remote, 'example.com/inks')).toBe(true)
    expect(hq.server.calls.filter((c) => c.method === 'prompt.submit')).toHaveLength(0)
  } finally {
    studio.close()
  }
})

for (const { name, ok, next, left } of [
  { name: 'a finished rename clears its command', ok: true, next: undefined, left: '' },
  { name: 'a finished rename keeps newer words', ok: true, next: 'Keep these new notes', left: 'Keep these new notes' },
  { name: 'a finished rename keeps the same command typed again', ok: true, next: '/title Book plan', left: '/title Book plan' },
  { name: 'a refused rename keeps its command', ok: false, next: undefined, left: '/title Book plan' },
  { name: 'a refused rename keeps newer words', ok: false, next: 'Keep these new notes', left: 'Keep these new notes' },
])
  test('/title: ' + name, async ({ hq }) => {
    const studio = await gateway(false)
    const { server } = hq
    const answer = server.answer.bind(server)
    let release!: () => void
    const held = new Promise<void>((done) => (release = done))
    server.answer = (profile, method, params) => {
      if (method === 'session.mutate' && params.operation === 'rename')
        return held.then(() => {
          if (!ok) throw Error('Refused')
          return answer(profile, method, params)
        })
      const value = answer(profile, method, params)
      if (method === 'commands.catalog') (value as { pairs: string[][] }).pairs.push(['/title', 'Rename chat'])
      return value
    }
    server.threads.set('jasper-outline', [
      { row_id: 1, role: 'user', text: 'Draft an outline' },
      { row_id: 2, role: 'assistant', text: 'A short outline.' },
    ])
    server.titles.set('jasper-outline', 'Book outline')
    try {
      const { remote, chat, input } = await linkedHermes(hq, studio)
      await chat.getByRole('button', { name: 'Chats', exact: true }).click()
      await remote.getByRole('button', { name: /Book outline/ }).click()
      await expect(chat.locator('.chat-name')).toHaveText('Book outline')
      await input.fill('/title Book plan')
      await input.press('Enter')
      await expect
        .poll(() => server.calls.filter((c) => c.method === 'session.mutate' && c.params.operation === 'rename').length)
        .toBe(1)
      if (next) {
        await input.fill('')
        await input.fill(next)
      }
      release()
      await expect(chat.getByRole('button', { name: 'Attach files' })).toBeEnabled()
      await expect(chat.locator('.chat-name')).toHaveText(ok ? 'Book plan' : 'Book outline')
      await expect(input).toHaveValue(left)
      expect(server.calls.filter((c) => c.method === 'prompt.submit')).toHaveLength(0)
    } finally {
      release()
      studio.close()
    }
  })

/** One of HQ's own Bots, linked, with a message of `refs` links that is too long to go out. */
async function withFailed(
  { app, page }: Session,
  refs: number,
  check: (at: {
    page: Page
    original: string
    chat: ReturnType<Page['getByRole']>
    input: ReturnType<Page['locator']>
    failed: ReturnType<Page['locator']>
    reopen: () => Promise<void>
  }) => Promise<void>,
) {
  const server = createServer((req, res) => {
    res.setHeader('content-type', 'application/json')
    if (req.url === '/v1/models') return res.end(JSON.stringify({ data: [{ id: 'garden-7b' }] }))
    res.writeHead(400)
    res.end(JSON.stringify({ error: { message: 'Fictional provider is offline' } }))
  })
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
  try {
    const address = 'http://127.0.0.1:' + (server.address() as AddressInfo).port + '/v1'
    const opening = app.waitForEvent('window')
    await page.evaluate(async (address) => {
      const { provider } = await window.hq.call('hqHost', { action: 'connect', provider: 'custom', address, name: 'Garden server' })
      await window.hq.call('hqHost', { action: 'start', bot: { name: 'Otto', model: { provider: provider!, model: 'garden-7b' } } })
    }, address)
    await expect((await opening).locator('#composer')).toBeVisible()
    await page.getByRole('button', { name: 'Create chat or group', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Add Bots from gateways' }).click()
    const picker = page.getByRole('dialog', { name: 'Add Bots from gateways' })
    await picker.getByRole('searchbox').fill('Otto')
    await picker.getByRole('switch', { name: /^Otto/ }).click()
    await picker.getByRole('button', { name: 'Done', exact: true }).click()
    const chat = page.getByRole('dialog', { name: /^Otto · / })
    const input = chat.locator('#linked-composer')
    const reopen = async () => {
      await page.getByRole('region', { name: 'Linked Bots' }).getByRole('button', { name: /Otto/ }).first().click()
      await expect(input).toBeEditable()
    }
    await reopen()
    const original = 'Review the references before Friday'
    const list = Array.from({ length: refs }, (_, i) => '@url:https://example.com/refs/' + i).join('\n')
    await input.fill(list + '\n\n' + original + '\n' + 'x'.repeat(200_000))
    await input.press('Enter')
    const failed = chat.locator('.delivery').filter({ hasText: 'Not sent' })
    await expect(failed).toBeVisible()
    await check({ page, original, chat, input, failed, reopen })
  } finally {
    server.closeAllConnections()
    await new Promise<void>((resolve) => server.close(() => resolve()))
  }
}

for (const { refs, url, total } of [
  { refs: 48, url: 'https://example.com/new', total: 49 },
  { refs: 49, url: 'https://example.com/new', total: 50 },
  { refs: 50, url: 'https://example.com/refs/7', total: 50 },
])
  test(`editing a failed linked message joins the newer draft at ${refs} links and ${url.split('/').slice(3).join('/')}`, async ({ hq }) =>
    withFailed(hq, refs, async ({ page, original, chat, input, failed }) => {
      await input.fill('Later draft')
      await addLink(page, url)
      await failed.getByRole('button', { name: 'Edit', exact: true }).click()
      await expect(failed).toHaveCount(0)
      await expect(chat.locator('.attachment-tray .draft-link')).toHaveCount(total)
      const words = await input.inputValue()
      expect(words.startsWith(original)).toBe(true)
      expect(words.endsWith('\nLater draft')).toBe(true)
      expect(await stored(page, original)).toBe(true)
    }))

test('a failed linked message with too many links to join stays, also after a reload', async ({ hq }) =>
  withFailed(hq, 50, async ({ page, original, chat, input, failed, reopen }) => {
    await input.fill('Later draft')
    await addLink(page, 'https://example.com/new')
    await failed.getByRole('button', { name: 'Edit', exact: true }).click()
    const alert = chat.getByRole('alert').filter({ hasText: limit })
    await expect(alert).toBeFocused()
    await expect(failed).toBeVisible()
    await expect(input).toHaveValue('Later draft')
    await expect(chat.locator('.attachment-tray')).toContainText('example.com/new')
    await page.reload()
    await reopen()
    await expect(failed).toBeVisible()
    await expect(input).toHaveValue('Later draft')
    // Taking the extra link out makes room.
    await chat.getByRole('button', { name: 'Remove example.com/new' }).click()
    await failed.getByRole('button', { name: 'Edit', exact: true }).click()
    await expect(failed).toHaveCount(0)
    await expect(alert).toHaveCount(0)
    expect((await input.inputValue()).startsWith(original)).toBe(true)
  }))

test('an edit that storage refuses stays in the window, and both messages return after a reload', async ({ hq }) =>
  withFailed(hq, 2, async ({ page, original, chat, input, failed, reopen }) => {
    await input.fill('Later draft')
    await refuseWrites(page)
    await failed.getByRole('button', { name: 'Edit', exact: true }).click()
    await expect(failed).toHaveCount(0)
    expect((await input.inputValue()).startsWith(original)).toBe(true)
    await expect(chat.getByText(unsavedNotice)).toBeVisible()
    await page.reload()
    await reopen()
    await expect(failed).toBeVisible()
    await expect(input).toHaveValue('Later draft')
  }))

test('words deleted and a message dismissed while storage refuses stay gone', async ({ hq }) =>
  withFailed(hq, 1, async ({ page, original, chat, input, failed, reopen }) => {
    await input.fill('Later draft')
    await refuseWrites(page)
    await input.fill('')
    await failed.getByRole('button', { name: 'Dismiss', exact: true }).click()
    await expect(failed).toHaveCount(0)
    const notice = chat.getByText(unsavedNotice)
    await expect(notice).toBeVisible()
    await chat.locator('.dialog-close').first().click()
    await expect(chat).toHaveCount(0)
    await reopen()
    await expect(input).toHaveValue('')
    await expect(failed).toHaveCount(0)
    await expect(notice).toBeVisible()
    expect(await stored(page, original)).toBe(true)
    // The window saves it by itself once storage works again.
    await allowWrites(page)
    await page.evaluate(() => window.dispatchEvent(new Event('focus')))
    await expect(notice).toHaveCount(0)
    expect(await stored(page, original)).toBe(false)
    await page.reload()
    await reopen()
    await expect(input).toHaveValue('')
    await expect(failed).toHaveCount(0)
  }))

test('a message sent while storage refuses does not come back as a draft', async ({ hq }) => {
  const studio = await gateway(false)
  try {
    const { remote, chat, input } = await linkedHermes(hq, studio)
    await input.fill('Water the ferns')
    expect(await stored(remote, 'Water the ferns')).toBe(true)
    await refuseWrites(remote)
    await input.press('Enter')
    await expect.poll(() => hq.server.calls.filter((c) => c.method === 'prompt.submit').length).toBe(1)
    await expect(input).toHaveValue('')
    await expect(chat.getByText(unsavedNotice)).toBeVisible()
    await allowWrites(remote)
    await remote.evaluate(() => window.dispatchEvent(new Event('focus')))
    await expect(chat.getByText(unsavedNotice)).toHaveCount(0)
    await expect.poll(() => stored(remote, 'Water the ferns')).toBe(false)
  } finally {
    studio.close()
  }
})

const fileName = 'Sample list.txt'
/** Pastes files into the linked message box. Reading the first one waits for `finishRead`. */
const pasteHeld = (page: Page, names = [fileName]) =>
  page.locator('#linked-composer').evaluate((target, names) => {
    const read = File.prototype.arrayBuffer
    const held = new Promise<void>((done) => Reflect.set(window, 'finishRead', done))
    File.prototype.arrayBuffer = async function () {
      if (this.name === names[0]) await held
      return read.call(this)
    }
    for (const name of names) {
      const clipboardData = new DataTransfer()
      clipboardData.items.add(new File(['Two samples'], name, { type: 'text/plain' }))
      target.dispatchEvent(new ClipboardEvent('paste', { clipboardData, bubbles: true, cancelable: true }))
    }
    // Return in the same moment, before the window can draw anything.
    target.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))
  }, names)
const finishRead = (page: Page) => page.evaluate(() => (Reflect.get(window, 'finishRead') as () => void)())

test('a pasted file holds the linked message until it is attached, and both go out together', async ({ hq }) => {
  const studio = await gateway(false)
  try {
    const { remote, chat, input } = await linkedHermes(hq, studio)
    const sent = () => hq.server.calls.filter((c) => c.method === 'prompt.submit')
    const send = chat.getByRole('button', { name: 'Send message' })
    const names = [fileName, 'Second list.txt']
    const composer = chat.locator('.composer')
    await input.fill('Check the list')
    await pasteHeld(remote, names)
    await expect(chat.locator('.file-preparation [role=status]')).toHaveText([
      'Preparing attachments… ' + fileName,
      'Preparing attachments… Second list.txt',
    ])
    await expect(send).toBeDisabled()
    await expect(chat.getByRole('button', { name: 'Record voice memo' })).toBeDisabled()
    await input.press('Enter')
    await expect(input).toHaveValue('Check the list')
    await input.fill('Check both lists')
    expect(sent()).toHaveLength(0)
    await finishRead(remote)
    await expect(composer.locator('.file-chip strong')).toHaveText(names)
    await expect(chat.locator('.file-preparation')).toHaveCount(0)
    expect(sent()).toHaveLength(0)
    await expect(send).toBeEnabled()
    await input.press('Enter')
    await expect.poll(() => sent().length).toBe(1)
    // The fixture replies with the submitted text, including both file references.
    // Wait for that reply before checking what remains in the next draft.
    const transcript = chat.locator('.transcript')
    await expect(transcript.locator('.message.assistant').last()).toContainText('Received Check both lists')
    await expect(transcript.locator('.message.user .file-chip strong')).toHaveText(names)
    await expect(composer.locator('.file-chip')).toHaveCount(0)
    await expect(input).toHaveValue('')
    const uploads = hq.server.calls.filter((c) => c.method === 'file.attach')
    expect(uploads.map((c) => c.params.name)).toEqual(names)
    expect(sent()).toHaveLength(1)
    expect(sent()[0].params.text).toBe(['Check both lists', ...uploads.map((c) => '@file:' + c.params.path)].join('\n'))
  } finally {
    studio.close()
  }
})

for (const how of ['cancelling', 'closing the chat', 'opening another chat'] as const)
  test(how + ' ends a linked paste without a late file', async ({ hq }) => {
    const studio = await gateway(false)
    const { server } = hq
    server.threads.set('jasper-outline', [
      { row_id: 1, role: 'user', text: 'Draft an outline' },
      { row_id: 2, role: 'assistant', text: 'A short outline.' },
    ])
    server.titles.set('jasper-outline', 'Book outline')
    try {
      const { remote, chat, input } = await linkedHermes(hq, studio)
      await input.fill('First question')
      await pasteHeld(remote)
      const cancel = chat.getByRole('button', { name: 'Cancel attachment preparation' })
      await expect(cancel).toBeVisible()
      if (how === 'cancelling') {
        await cancel.click()
        await expect(input).toBeFocused()
      } else if (how === 'closing the chat') {
        await chat.locator('.dialog-close').first().click()
        await expect(chat).toHaveCount(0)
        await remote.getByRole('region', { name: 'Linked Bots' }).getByRole('button', { name: /Jasper/ }).click()
        await expect(input).toBeEditable()
      } else {
        await chat.getByRole('button', { name: 'Chats', exact: true }).click()
        await remote.getByRole('button', { name: /Book outline/ }).click()
        await expect(chat.locator('.chat-name')).toHaveText('Book outline')
      }
      if (how !== 'cancelling')
        await expect(remote.getByText('The chat changed. Attach the file again.').first()).toBeVisible()
      await expect(cancel).toHaveCount(0)
      await input.fill('Unrelated question')
      await finishRead(remote)
      await input.press('Enter')
      await expect.poll(() => server.calls.filter((c) => c.method === 'prompt.submit').length).toBe(1)
      expect(server.calls.find((c) => c.method === 'prompt.submit')!.params.text).toBe('Unrelated question')
      await expect(chat.locator('.file-chip')).toHaveCount(0)
      expect(server.calls.some((c) => c.method === 'file.attach')).toBe(false)
    } finally {
      studio.close()
    }
  })

test('a pasted file holds a message to one of HQ’s own Bots too', async ({ hq }) =>
  withFailed(hq, 1, async ({ page, chat, input, failed }) => {
    await input.fill('Check the list')
    await pasteHeld(page)
    await expect(chat.locator('.file-preparation')).toContainText(fileName)
    await input.press('Enter')
    await expect(input).toHaveValue('Check the list')
    await expect(chat.getByRole('button', { name: 'Send message' })).toBeDisabled()
    await expect(chat.locator('.transcript').getByText('Check the list', { exact: true })).toHaveCount(0)
    await finishRead(page)
    await expect(chat.locator('.file-chip strong')).toHaveText([fileName])
    await expect(input).toHaveValue('Check the list')
    await expect(failed).toHaveCount(1)
    await input.press('Enter')
    await expect(input).toHaveValue('')
    await expect(chat.locator('.attachment-tray')).toHaveCount(0)
    await expect(chat.locator('.transcript')).toContainText('Check the list')
    await expect(chat.locator('.transcript')).toContainText(fileName)
  }))
