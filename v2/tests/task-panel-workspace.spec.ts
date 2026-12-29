import type { Page } from '@playwright/test'
import { mkdir } from 'node:fs/promises'
import { resolve } from 'node:path'
import { expect, jasper, test } from './support/fixture'

test.skip(process.platform !== 'darwin', 'The task panel is a desktop Mac surface.')
test.use({ withTasks: 'sample', visualReferences: true, visualScale: 2 })

async function openTasks(page: Page) {
  await jasper(page)
  const rail = page.getByRole('navigation', { name: 'Workspace' })
  await rail.getByRole('button', { name: 'More', exact: true }).click()
  await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Tasks', exact: true }).click()
  const main = page.getByRole('main', { name: 'Tasks', exact: true })
  const row = (id: string) => main.locator('[data-task="' + id + '"]')
  await expect(row('2')).toBeVisible()
  return {
    rail, main, row,
    lists: main.locator('.tasks-views'),
    detail: main.getByRole('complementary', { name: 'Task details' }),
    title: main.getByLabel('Task title', { exact: true }),
    close: main.getByRole('button', { name: 'Close task', exact: true }),
  }
}
async function capture(page: Page, name: string) {
  if (process.env.HQ_TASKS_PANEL_EVIDENCE !== '1') return
  const folder = resolve('../../tasks-panel-evidence')
  await mkdir(folder, { recursive: true })
  for (const colorScheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
    await expect(page.locator('html')).toHaveAttribute('data-theme', colorScheme)
    await page.mouse.move(2, 2)
    await page.screenshot({ path: resolve(folder, name + '-' + colorScheme + '.png') })
  }
}
const sent = (calls: { method: string }[]) => calls.filter((call) => call.method === 'prompt.submit').length
const tabs = (page: Page) => page.locator('.window-tab').count()
// The Bot's own strip of visited chats, behind the Tasks page.
const visited = (page: Page) => page.evaluate(() => Object.entries(localStorage)
  .filter(([key]) => /chat.?tabs/i.test(key)).map(([, value]) => value).join())

test('an open task keeps the lists, and closing it returns to the same place', async ({ hq: { page, resize } }) => {
  await resize(1440, 900)
  const { main, row, lists, detail, title, close } = await openTasks(page)
  await capture(page, '1-wide-list')
  await row('2').click()
  await expect(title).toHaveValue('Choose the finish for the prototype')
  await expect(title).toBeFocused()
  await expect(lists).toBeVisible()
  await expect(row('2')).toBeVisible()
  await expect(row('2')).toHaveAttribute('aria-current', 'true')
  const [side, column, panel] = await Promise.all([lists, main.locator('.task-content'), detail].map((l) => l.boundingBox()))
  expect(side!.width).toBeGreaterThanOrEqual(220)
  expect(column!.width).toBeGreaterThanOrEqual(280)
  expect(panel!.width).toBeGreaterThanOrEqual(390)
  expect(panel!.width).toBeLessThanOrEqual(560)
  expect(panel!.x).toBeGreaterThan(column!.x + column!.width - 1)
  await expect(detail.getByRole('button', { name: 'Cancel', exact: true })).toBeInViewport({ ratio: 1 })
  await capture(page, '2-task-in-panel')
  // Another task replaces what the panel shows.
  await row('1').click()
  await expect(title).toHaveValue('Print the review drawings')
  await expect(detail).toHaveCount(1)
  await expect(row('2')).not.toHaveAttribute('aria-current', 'true')
  await close.click()
  await expect(detail).toHaveCount(0)
  await expect(row('1')).toBeFocused()
  // Search, filters and view survive; Escape closes too.
  const search = main.getByRole('searchbox', { name: 'Search all tasks' })
  await search.fill('review')
  await main.getByRole('button', { name: 'Sort and filter tasks' }).click()
  await main.getByRole('combobox', { name: 'Sort tasks' }).selectOption('title')
  await row('1').click()
  await expect(title).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(detail).toHaveCount(0)
  await expect(search).toHaveValue('review')
  await expect(main.getByRole('combobox', { name: 'Sort tasks' })).toHaveValue('title')
  await expect(row('1')).toBeFocused()
  // A list that does not show the task closes it.
  await search.press('Escape')
  await row('2').click()
  await lists.getByRole('button', { name: /^Design/ }).click()
  await expect(detail).toHaveCount(0)
  await row('1').click()
  await lists.getByRole('button', { name: /^All/ }).click()
  await expect(title).toHaveValue('Print the review drawings')
})

test.describe('a long list', () => {
  test.use({ largeTaskList: true })
  test('closing a task returns to the same scroll position', async ({ hq: { page, resize } }) => {
    await resize(1440, 700)
    const { main, lists, detail, close } = await openTasks(page)
    await lists.getByRole('button', { name: /^Logbook/ }).click()
    const scroll = main.locator('.work-scroll')
    await expect.poll(() => scroll.evaluate((el) => el.scrollHeight - el.clientHeight)).toBeGreaterThan(900)
    await scroll.evaluate((el) => el.scrollTo(0, 800))
    const before = await scroll.evaluate((el) => el.scrollTop)
    // A row in the middle of the viewport, so the click itself does not scroll.
    const box = (await scroll.boundingBox())!
    await page.mouse.click(box.x + box.width * 0.6, box.y + box.height / 2)
    await expect(detail).toBeVisible()
    await expect(main.locator('[data-task][aria-current]')).toBeInViewport()
    await expect(close).toBeInViewport()
    await close.click()
    await expect(detail).toHaveCount(0)
    await expect.poll(() => scroll.evaluate((el) => el.scrollTop)).toBe(before)
  })

  test('resizing with a task open keeps the list where it was', async ({ hq: { page, resize } }) => {
    await resize(1440, 700)
    const { main, lists, detail } = await openTasks(page)
    await lists.getByRole('button', { name: /^Logbook/ }).click()
    const scroll = main.locator('.work-scroll')
    await expect.poll(() => scroll.evaluate((el) => el.scrollHeight - el.clientHeight)).toBeGreaterThan(900)
    const box = (await scroll.boundingBox())!
    await scroll.evaluate((el) => el.scrollTo(0, 800))
    await page.mouse.click(box.x + box.width * 0.6, box.y + box.height / 2)
    await expect(detail).toBeVisible()
    const open = main.locator('[data-task][aria-current]')
    await expect(open).toBeInViewport()
    for (const width of [1000, 1440]) {
      await resize(width, 700)
      await expect(open, String(width)).toBeInViewport()
    }
  })
})

test('unsaved edits are guarded on another task and on close', async ({ hq: { page, resize } }) => {
  await resize(1440, 900)
  const { row, detail, title, close } = await openTasks(page)
  await row('2').click()
  await title.fill('Choose a satin finish')
  for (const leave of [() => row('1').click(), () => close.click(), () => title.press('Escape')]) {
    await leave()
    await page.getByRole('button', { name: 'Keep editing' }).click()
    await expect(title).toHaveValue('Choose a satin finish')
  }
  // Its own row is not another task.
  await row('2').click()
  await expect(title).toHaveValue('Choose a satin finish')
  await close.click()
  await page.getByRole('button', { name: /^Discard/ }).click()
  await expect(detail).toHaveCount(0)
})

test('the task chat opens inside Tasks, sends nothing and shares its draft', async ({ hq: { page, resize, server } }) => {
  await resize(1440, 900)
  const { rail, main, row, lists, detail, title, close } = await openTasks(page)
  const chat = main.getByRole('region', { name: 'Task chat' })
  const before = await tabs(page), strip = await visited(page)
  await row('2').click()
  await detail.getByRole('button', { name: /^(Review draft|Ask Jasper)$/ }).click()
  const prompt = chat.getByRole('textbox', { name: 'Prompt', exact: true })
  await expect(prompt).toHaveValue(/Choose the finish for the prototype/)
  await expect(prompt).toBeFocused()
  await expect(lists).toBeVisible()
  await expect(row('2')).toBeVisible()
  await expect(close).toBeVisible()
  await expect(page.locator('#composer')).toHaveCount(1)
  expect(await tabs(page)).toBe(before)
  expect(await visited(page)).toBe(strip)
  expect(sent(server.calls)).toBe(0)
  await prompt.fill('Brushed brass, please.')
  await capture(page, '3-chat-in-panel')
  await chat.getByRole('button', { name: 'Close chat' }).click()
  await expect(title).toHaveValue('Choose the finish for the prototype')
  // The saved link opens the same chat, with the same draft, from the panel header.
  await detail.getByRole('button', { name: 'Chat', exact: true }).click()
  await expect(prompt).toHaveValue('Brushed brass, please.')
  await close.click()
  await expect(detail).toHaveCount(0)
  await rail.getByRole('button', { name: 'Chat', exact: true }).click()
  // Leaving Tasks returns to the chat the window had before.
  await expect(page.locator('.chat-title')).toContainText('Jasper')
  await expect(page.locator('.message').first()).toBeVisible()
  await expect(page.locator('#composer')).toHaveValue('')
  expect(await tabs(page)).toBe(before)
  expect(await visited(page)).toBe(strip)
  await rail.getByRole('button', { name: 'More', exact: true }).click()
  await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Tasks', exact: true }).click()
  await row('2').click()
  await chat.getByRole('button', { name: 'Open chat as tab' }).click()
  await expect(main).toHaveCount(0)
  await expect(page.locator('#composer')).toHaveValue('Brushed brass, please.')
  expect(await visited(page)).not.toBe(strip)
  expect(sent(server.calls)).toBe(0)
})

test('a narrow window shows the task alone with a Back at the top', async ({ hq: { page, resize } }) => {
  await resize(1440, 900)
  const { main, row, detail, title } = await openTasks(page)
  const chat = main.getByRole('region', { name: 'Task chat' })
  await resize(520, 640)
  await row('2').click()
  await expect(title).toHaveValue('Choose the finish for the prototype')
  const back = detail.getByRole('button', { name: /^Back to / })
  await expect(back).toBeInViewport({ ratio: 1 })
  expect((await back.boundingBox())!.y).toBeLessThan(200)
  await expect(row('2')).toBeHidden()
  await capture(page, '4-narrow-task')
  await detail.getByRole('button', { name: /^(Review draft|Ask Jasper)$/ }).click()
  await expect(chat.getByRole('textbox', { name: 'Prompt', exact: true })).toBeVisible()
  await expect(chat.getByRole('button', { name: /^Back to / })).toBeInViewport({ ratio: 1 })
  await capture(page, '4-narrow-chat')
  await chat.getByRole('button', { name: /^Back to / }).click()
  await expect(detail).toHaveCount(0)
  await expect(row('2')).toBeFocused()
})

test('the panel keeps steps and the progress line in view', async ({ hq: { page, resize } }) => {
  await resize(1200, 800)
  const { main, row, detail, title } = await openTasks(page)
  await row('2').click()
  await expect(title).toBeVisible()
  await expect(main.getByText('1 of 4 done')).toBeVisible()
  await detail.getByRole('button', { name: 'Add step' }).click()
  const step = detail.locator('.task-step').first()
  await step.scrollIntoViewIfNeeded()
  const edge = (await detail.boundingBox())!
  for (const control of await step.locator('input, select, button').all()) {
    const box = (await control.boundingBox())!
    expect(box.x).toBeGreaterThanOrEqual(edge.x)
    expect(box.x + box.width).toBeLessThanOrEqual(edge.x + edge.width)
  }
  await expect(detail.getByRole('button', { name: 'Save task' })).toBeInViewport({ ratio: 1 })
  await capture(page, '2-task-steps')
})
