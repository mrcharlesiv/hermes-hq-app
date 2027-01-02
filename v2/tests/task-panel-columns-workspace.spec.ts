import { expect, test } from './support/fixture'
import { capture, openTasks, seedChats } from './support/task-panel'

test.skip(process.platform !== 'darwin', 'The task panel is a desktop Mac surface.')
test.use({ withTasks: 'sample', visualReferences: true, visualScale: 2 })
const sent = (calls: { method: string }[]) => calls.filter((call) => call.method === 'prompt.submit').length
const loaded = (calls: { method: string; params: any }[], sid: string) =>
  calls.filter((call) => call.method === 'session.resume' && call.params.session_id === sid).length

async function boxes(...parts: { boundingBox: () => Promise<any> }[]) {
  return Promise.all(parts.map((part) => part.boundingBox()))
}

test('list, details and chat stand side by side, and the lists fold for room', async ({ hq: { app, page, resize, server } }) => {
  await resize(1440, 900)
  await seedChats(app, server)
  const { main, row, lists, detail, chat, title, prompt } = await openTasks(page)
  const stored = () => page.evaluate(() => localStorage.getItem('hq.tasks.sidebar'))
  const sidebarSetting = await stored()
  await row('1').click()
  await expect(title).toHaveValue('Print the review drawings')
  await expect(chat.locator('.bubble').first()).toBeVisible()
  await expect(title).toBeFocused()
  await expect(lists).toBeVisible()
  // The chat is already beside the details, so nothing offers to continue it.
  const changes = detail.getByRole('button', { name: 'Request changes', exact: true })
  await expect(changes).toBeVisible()
  await expect(detail.getByRole('button', { name: 'Continue task chat', exact: true })).toHaveCount(0)
  const [notes, button] = await boxes(detail.locator('textarea').first(), changes)
  expect(button.y - (notes.y + notes.height)).toBeGreaterThanOrEqual(8)
  for (const [width, height, folded] of [[1440, 900, false], [1200, 760, true]] as const) {
    await resize(width, height)
    await expect(lists).toHaveCount(folded ? 0 : 1)
    const [list, details, talk] = await boxes(main.locator('.task-content'), detail, chat)
    expect(list.width).toBeGreaterThanOrEqual(260)
    expect(details.width).toBeGreaterThanOrEqual(300)
    expect(talk.width).toBeGreaterThanOrEqual(340)
    expect(details.x).toBeGreaterThanOrEqual(list.x + list.width)
    expect(talk.x).toBeGreaterThanOrEqual(details.x + details.width)
    expect(talk.x + talk.width).toBeLessThanOrEqual(width)
    expect(await main.locator('.work-scroll').evaluate((el) => el.scrollWidth - el.clientWidth)).toBeLessThanOrEqual(0)
    await expect(prompt).toBeInViewport({ ratio: 1 })
    // A folded sidebar leaves the list picker in the header.
    // The toggle would only flip his saved setting while the columns leave no room for the lists.
    await expect(page.getByRole('button', { name: /Tasks sidebar$/ })).toHaveCount(folded ? 0 : 1)
    if (folded) {
      await page.locator('.task-header-view button').first().click()
      await expect(page.getByRole('menuitem', { name: /Logbook/ }).or(page.getByRole('button', { name: /Logbook/ })).first()).toBeVisible()
      await page.keyboard.press('Escape')
      await expect(chat).toBeVisible()
    }
    await capture(page, 'v2', `three-columns-${width}x${height}`)
  }
  expect(await stored()).toBe(sidebarSetting)
  await detail.getByRole('button', { name: 'Close task' }).click()
  await expect(chat).toHaveCount(0)
  await expect(lists).toBeVisible()
  expect(sent(server.calls)).toBe(0)
})

test('the chat closes on its own, stays closed until asked for, and Escape takes it first', async ({ hq: { app, page, resize, server } }) => {
  await resize(1200, 760)
  await seedChats(app, server)
  const { row, detail, chat, title, prompt, closeChat, openColumn, ask } = await openTasks(page)
  // A task without a chat never makes one by itself.
  await row('2').click()
  await expect(title).toHaveValue('Choose the finish for the prototype')
  await expect(ask).toBeVisible()
  await expect(chat).toHaveCount(0)
  await capture(page, 'v2', 'task-without-chat')
  expect(server.calls.filter((c) => c.method === 'session.create')).toHaveLength(0)
  await row('1').click()
  await expect(prompt).toBeVisible()
  await closeChat.click()
  await expect(chat).toHaveCount(0)
  await expect(title).toHaveValue('Print the review drawings')
  await capture(page, 'v2', 'chat-closed')
  // The choice holds for other tasks.
  await row('3').click()
  await expect(title).toHaveValue('Pick up the samples')
  await expect(openColumn).toBeVisible()
  await expect(chat).toHaveCount(0)
  await openColumn.click()
  await expect(prompt).toBeFocused()
  await row('1').click()
  await expect(chat.locator('.bubble').first()).toContainText('The review is on Thursday')
  await page.keyboard.press('Escape')
  await expect(chat).toHaveCount(0)
  await expect(detail).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(detail).toHaveCount(0)
  // Asking from a task without one opens the column.
  await row('2').click()
  await ask.click()
  await expect(prompt).toHaveValue(/Choose the finish/)
  await expect(title).toBeVisible()
  expect(sent(server.calls)).toBe(0)
})

test('switching tasks moves both columns together, without loading every chat on the way', async ({ hq: { app, page, resize, server } }) => {
  await resize(1440, 900)
  await seedChats(app, server, ['1', '2', '3'])
  const { row, chat, title } = await openTasks(page)
  await row('2').click()
  await expect(chat.locator('.bubble').first()).toContainText('Has the supplier')
  await page.evaluate(() => {
    const seen: string[] = (window as any).pairs = []
    new MutationObserver(() => {
      const task = document.querySelector<HTMLInputElement>('.task-detail [aria-label="Task title"]')?.value
      const said = document.querySelector('.task-side-chat .bubble')?.textContent
      if (task && said) seen.push(task.slice(0, 4) + '|' + said.slice(0, 12))
    }).observe(document.body, { subtree: true, childList: true, characterData: true })
  })
  const before = loaded(server.calls, 'jasper-task-samples')
  await page.evaluate(() => { for (const id of ['3', '1']) document.querySelector<HTMLButtonElement>(`[data-task="${id}"]`)!.click() })
  await expect(title).toHaveValue('Print the review drawings')
  await expect(chat.locator('.bubble').first()).toContainText('The review is on Thursday')
  expect(loaded(server.calls, 'jasper-task-samples')).toBe(before)
  const pairs = await page.evaluate(() => (window as any).pairs as string[])
  expect(pairs.filter((p) => p.startsWith('Prin') && !p.includes('The review'))).toEqual([])
  // Unsaved edits keep both columns where they are.
  await title.fill('Print the new review drawings')
  await row('2').click()
  await page.getByRole('button', { name: 'Keep editing' }).click()
  await expect(title).toHaveValue('Print the new review drawings')
  await expect(chat.locator('.bubble').first()).toContainText('The review is on Thursday')
})

test('a smaller window keeps the draft, the edits and the list position', async ({ hq: { app, page, resize, server } }) => {
  await resize(1440, 900)
  await seedChats(app, server)
  const { main, row, detail, chat, title, prompt } = await openTasks(page)
  await row('1').click()
  await expect(chat.locator('.bubble').first()).toBeVisible()
  await title.fill('Print the review drawings on Wednesday')
  await prompt.fill('Re-export the ground floor first.')
  const field = await prompt.elementHandle()
  // Too narrow for three columns: one panel, still on the chat.
  await resize(1000, 760)
  await expect(prompt).toHaveValue('Re-export the ground floor first.')
  await expect(detail).toBeHidden()
  expect(await field!.evaluate((el) => el.isConnected)).toBe(true)
  await capture(page, 'v2', 'medium-chat')
  await chat.getByRole('button', { name: 'Task details', exact: true }).click()
  await expect(title).toHaveValue('Print the review drawings on Wednesday')
  await capture(page, 'v2', 'medium-details')
  await detail.getByRole('button', { name: 'Chat', exact: true }).click()
  await expect(prompt).toHaveValue('Re-export the ground floor first.')
  await resize(520, 640)
  await expect(chat.getByRole('button', { name: /^Back to / })).toBeInViewport({ ratio: 1 })
  await expect(prompt).toHaveValue('Re-export the ground floor first.')
  await capture(page, 'v2', 'narrow-chat')
  await chat.getByRole('button', { name: 'Task details', exact: true }).click()
  await expect(title).toHaveValue('Print the review drawings on Wednesday')
  await expect(main.locator('[data-task="1"]')).toBeHidden()
  await capture(page, 'v2', 'narrow-task')
  await resize(1440, 900)
  await expect(title).toHaveValue('Print the review drawings on Wednesday')
  await expect(prompt).toHaveValue('Re-export the ground floor first.')
  expect(sent(server.calls)).toBe(0)
})
