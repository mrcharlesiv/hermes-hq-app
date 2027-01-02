import type { ElectronApplication, Page } from '@playwright/test'
import { mkdir } from 'node:fs/promises'
import { resolve } from 'node:path'
import { expect, jasper } from './fixture'
import type { Fixture } from './fixture'

const talk = (lines: string[]) => lines.map((text, i) => ({
  role: i % 2 ? 'assistant' : 'user', text, content: text, row_id: i + 1, timestamp: 1_798_000_000 + 90 * i,
}))
/** Fictional conversations for the tasks that already have a chat. */
export const chats: Record<string, { sid: string; rows: ReturnType<typeof talk> }> = {
  '1': { sid: 'jasper-task-drawings', rows: talk([
    'The review is on Thursday. Which drawings should go to the printer?',
    'The three plan views and the section through the stair. The detail sheet can stay on screen.',
    'A3 or A2?',
    'A2 for the plans, so the dimensions stay readable across the table. A3 is enough for the section.',
    'Please check the scale bar on the ground floor plan before anything is printed.',
    'I checked it. The bar reads 1:50 but the sheet was exported at 1:75. I would re-export that sheet first.',
  ]) },
  '3': { sid: 'jasper-task-samples', rows: talk([
    'Can the samples be collected on Friday morning?',
    'The workshop opens at eight. The oak and the brass samples are ready, the linen arrives on Monday.',
    'Then collect the two that are ready.',
    'Noted. I will keep the linen on the list for Monday.',
  ]) },
  '2': { sid: 'jasper-task-finish', rows: talk([
    'Has the supplier confirmed the brass finish?',
    'Not yet. They promised an answer by Wednesday noon.',
  ]) },
}
export async function seedChats(app: ElectronApplication, server: Fixture, ids = ['1', '3']) {
  for (const id of ids) server.threads.set(chats[id].sid, structuredClone(chats[id].rows))
  await app.evaluate((_, linked) => { (globalThis as { fixtureTaskChats?: Record<string, string> }).fixtureTaskChats = linked },
    Object.fromEntries(ids.map((id) => [id, chats[id].sid])))
}
export async function openTasks(page: Page) {
  await jasper(page)
  const rail = page.getByRole('navigation', { name: 'Workspace' })
  const show = async () => {
    await rail.getByRole('button', { name: 'More', exact: true }).click()
    await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Tasks', exact: true }).click()
  }
  await show()
  const main = page.getByRole('main', { name: 'Tasks', exact: true })
  const row = (id: string) => main.locator('[data-task="' + id + '"]')
  await expect(row('2')).toBeVisible()
  // The details' own prompt box is "Task chat with <Bot>"; this is the column.
  const chat = main.getByRole('region', { name: 'Task chat', exact: true })
  const detail = main.getByRole('complementary', { name: 'Task details' })
  return {
    rail, main, row, chat, detail, show,
    lists: main.locator('.tasks-views'),
    title: main.getByLabel('Task title', { exact: true }),
    prompt: chat.getByRole('textbox', { name: 'Prompt', exact: true }),
    close: detail.getByRole('button', { name: 'Close task', exact: true }),
    closeChat: chat.getByRole('button', { name: 'Close chat', exact: true }),
    openColumn: detail.getByRole('button', { name: 'Chat', exact: true }),
    ask: detail.getByRole('button', { name: /^(Review draft|Ask Jasper)$/ }),
  }
}
export async function capture(page: Page, folder: string, name: string) {
  if (process.env.HQ_TASKS_PANEL_EVIDENCE !== '1') return
  const to = resolve('../../tasks-panel-evidence', folder)
  await mkdir(to, { recursive: true })
  for (const colorScheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
    await expect(page.locator('html')).toHaveAttribute('data-theme', colorScheme)
    await page.mouse.move(2, 2)
    await page.screenshot({ path: resolve(to, name + '-' + colorScheme + '.png') })
  }
}
