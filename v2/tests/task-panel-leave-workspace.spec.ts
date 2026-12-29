import type { ElectronApplication, Page } from '@playwright/test'
import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { expect, test } from './support/fixture'
import { fakeInput } from './support/fake-input'
import { openTasks, seedChats } from './support/task-panel'
import type { Fixture } from './support/fixture'

test.skip(process.platform !== 'darwin', 'The task panel is a desktop Mac surface.')
test.use({ withTasks: 'sample', visualReferences: true })
const submits = (calls: { method: string; params: any }[]) => calls.filter((c) => c.method === 'prompt.submit')

async function openChat(app: ElectronApplication, page: Page, server: Fixture) {
  await seedChats(app, server, ['1', '3'])
  const tasks = await openTasks(page)
  await tasks.row('1').click()
  await expect(tasks.chat.locator('.bubble').first()).toBeVisible()
  return tasks
}

test('a recording in the chat column holds every way out until it ends', async ({ hq: { app, page, resize, server } }) => {
  await resize(1440, 900)
  const { rail, row, detail, chat, prompt, lists, close, closeChat, title } = await openChat(app, page, server)
  await prompt.fill('Keep this draft')
  await fakeInput(page)
  await chat.getByRole('button', { name: 'Start voice input' }).click()
  const live = page.locator('html')
  await expect(live).toHaveAttribute('data-live', '1')
  const ways: [string, () => Promise<unknown>][] = [
    ['close task', () => close.click()],
    ['close chat', () => closeChat.click()],
    ['Escape', () => page.keyboard.press('Escape')],
    ['another task', () => row('3').click()],
    ['another list', () => lists.getByRole('button', { name: /^Logbook/ }).click()],
    ['another page', () => rail.getByRole('button', { name: 'Chat', exact: true }).click()],
    ['as a tab', () => chat.getByRole('button', { name: 'Open chat as tab' }).click()],
  ]
  for (const [name, leave] of ways) {
    await leave()
    await expect(page.locator('.toast'), name).toContainText(/recording/i)
    await expect(chat.getByRole('button', { name: 'Discard recording' }), name).toBeVisible()
    await expect(title, name).toHaveValue('Print the review drawings')
    await expect(live, name).toHaveAttribute('data-live', '1')
  }
  // Narrowing the window does not stop it either, and its Task details waits too.
  await resize(1000, 760)
  await expect(live).toHaveAttribute('data-live', '1')
  await chat.getByRole('button', { name: 'Task details', exact: true }).click()
  await expect(detail).toBeHidden()
  await expect(live).toHaveAttribute('data-live', '1')
  await chat.getByRole('button', { name: 'Discard recording' }).click()
  await expect(live).toHaveAttribute('data-live', '0')
  await resize(1440, 900)
  await expect(prompt).toHaveValue('Keep this draft')
  await close.click()
  await expect(detail).toHaveCount(0)
  expect(submits(server.calls)).toHaveLength(0)
})

test('a chat that cannot open leaves the details usable, and opens once it can', async ({ hq: { app, page, resize, server } }) => {
  await resize(1440, 900)
  const { main, row, chat, prompt, title, openColumn, show } = await openChat(app, page, server)
  await chat.getByRole('button', { name: 'Open chat as tab' }).click()
  await expect(main).toHaveCount(0)
  await expect(page.locator('.chat .bubble').first()).toBeVisible()
  await app.evaluate(({ BrowserWindow }) =>
    BrowserWindow.getAllWindows()[0].webContents.send('hq:event', { kind: 'navigate', action: 'desk.delete' }))
  await page.getByRole('dialog').getByRole('button', { name: 'Delete chat' }).click()
  const undo = page.getByRole('button', { name: 'Undo', exact: true })
  await expect(undo).toBeVisible()
  await show()
  await row('1').click()
  await expect(page.locator('.toast').filter({ hasText: 'being updated' })).toBeVisible()
  await expect(title).toHaveValue('Print the review drawings')
  await expect(chat).toHaveCount(0)
  await openColumn.click()
  await expect(chat).toHaveCount(0)
  await undo.click()
  await openColumn.click()
  await expect(prompt).toBeVisible()
})

test('a message being sent, attached files and a reply thread stay with the task chat', async ({ hq: { app, page, resize, server, dir } }) => {
  await resize(1440, 900)
  const { rail, row, chat, prompt, close, show } = await openChat(app, page, server)
  const home = page.locator('.chat #composer')
  const goHome = async () => {
    await rail.getByRole('button', { name: 'Chat', exact: true }).click()
    await expect(page.locator('.chat-title')).toContainText('Jasper')
  }
  const back = async () => {
    await show()
    await row('1').click()
    await expect(prompt).toBeVisible()
  }
  const file = join(dir, 'finish.txt')
  await writeFile(file, 'satin')
  await app.evaluate(({ dialog }, file) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [file] }) }, file)

  // Files stay attached to this chat while it is closed.
  await prompt.fill('Compare the attached sample')
  await chat.getByRole('button', { name: 'Composer actions' }).click()
  await page.getByRole('menuitem', { name: 'Add files' }).click()
  await expect(chat.getByText('finish.txt')).toBeVisible()
  await close.click()
  await goHome()
  await expect(page.getByText('finish.txt')).toHaveCount(0)
  await expect(home).toHaveValue('')
  await back()
  await expect(chat.getByText('finish.txt')).toBeVisible()
  await expect(prompt).toHaveValue('Compare the attached sample')

  // Leave while the gateway has not yet accepted the message.
  const answer = server.answer.bind(server)
  let release!: () => void
  const held = new Promise<void>((done) => { release = done })
  server.answer = (profile, method, params) => method === 'prompt.submit'
    ? held.then(() => answer(profile, method, params)) : answer(profile, method, params)
  await prompt.press('Enter')
  await close.click()
  await goHome()
  await home.fill('A different draft')
  release()
  await expect.poll(() => submits(server.calls).length).toBe(1)
  expect(submits(server.calls)[0].params.session_id).toBe('jasper-task-drawings')
  expect(submits(server.calls)[0].params.text).toContain('Compare the attached sample')
  await expect(home).toHaveValue('A different draft')
  await expect(page.locator('.chat .transcript')).not.toContainText('Compare the attached sample')
  server.answer = answer
  await back()
  await expect(chat.locator('.user .bubble').last()).toContainText('Compare the attached sample')
  await expect(prompt).toHaveValue('')

  // A reply thread takes the chat's place and goes away with it, draft kept.
  const launch = async () => {
    // On the words: the reply's file chip has a menu of its own.
    await chat.locator('.assistant .bubble p').last().click({ button: 'right' })
    await page.getByRole('menuitem', { name: 'Reply in a thread' }).click()
  }
  const reply = page.getByRole('textbox', { name: 'Reply in thread' })
  await launch()
  await reply.fill('Thread note')
  await close.click()
  await goHome()
  await expect(page.locator('.reply-pane')).toHaveCount(0)
  await expect(home).toHaveValue('A different draft')
  await back()
  await expect(page.locator('.reply-pane')).toHaveCount(0)
  await launch()
  await expect(reply).toHaveValue('Thread note')
  await reply.press('Enter')
  await close.click()
  await goHome()
  await expect.poll(() => submits(server.calls).length).toBe(2)
  expect(submits(server.calls)[1].params.session_id).toContain('jasper-fork-')
  await expect(home).toHaveValue('A different draft')
  await expect(page.locator('.chat .transcript')).not.toContainText('Thread note')
})
