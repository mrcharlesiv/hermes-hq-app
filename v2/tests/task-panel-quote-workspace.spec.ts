import { expect, test } from './support/fixture'
import { quoteSubmission } from '../src/shared/quoteProvenance'
import { quoteCandidates } from '../src/shared/selectionQuotes'
import { chats, openTasks, seedChats } from './support/task-panel'

test.skip(process.platform !== 'darwin', 'The task panel is a desktop Mac surface.')
test.use({ withTasks: 'sample', visualReferences: true })
const said = (row_id: number, role: string, text: string) => ({ row_id, role, text, content: text, timestamp: 1_798_000_000 + row_id })
const quoted = (row_id: number, text: string) => ({ ...said(row_id, 'user', text), display_metadata: {
  submission_id: quoteSubmission('00000000-0000-4000-8000-' + String(row_id).padStart(12, '0'), text, quoteCandidates(text)) } })
const first = 'The brass hinge goes on the left.'

test('a quote in the task chat column, and in a thread there, finds its message inside the column', async ({ hq: { app, page, server, resize } }) => {
  await resize(1440, 900)
  await seedChats(app, server, ['1'])
  server.threads.get(chats['1'].sid)!.push(...([said(100, 'assistant', first),
    ...Array.from({ length: 30 }, (_, i) => said(101 + i, i % 2 ? 'assistant' : 'user', 'Filler note ' + i + ' about the shelves.')),
    quoted(140, '> ' + first + '\n\nAgreed.'), said(141, 'assistant', 'Then the hinge is settled.')] as never[]))
  const { row, chat, lists } = await openTasks(page)
  await row('1').click()
  const source = chat.locator('.transcript [data-mid]').filter({ hasText: first }).first()
  const jump = chat.locator('.message.user').filter({ hasText: 'Agreed.' }).locator('.compact-quote-main')
  await expect(jump).toBeInViewport()
  const scrolled = () => page.locator('.tasks-workspace').evaluate((el) => el.closest('.work-scroll')!.scrollTop)
  const before = await scrolled()
  await jump.click()
  await expect(source).toBeInViewport()
  expect(await scrolled()).toBe(before)
  await expect(lists).toBeVisible()

  // A thread started here inherits the chat; its quote leads back into the same column.
  await chat.getByRole('button', { name: 'Scroll to bottom', exact: true }).click()
  await chat.locator('.assistant .bubble').filter({ hasText: 'the hinge is settled' }).click({ button: 'right' })
  await page.getByRole('menuitem', { name: 'Reply in a thread' }).click()
  const field = page.getByRole('textbox', { name: 'Reply in thread' })
  await field.fill('One more thing.')
  await field.press('Enter')
  const pane = chat.locator('.reply-pane')
  await expect(pane.locator('.message.user').filter({ hasText: 'One more thing.' })).toBeVisible()
  const fork = [...server.threads.keys()].find((id) => id.includes('jasper-fork-'))!
  server.threads.get(fork)!.push(quoted(900, '> ' + first + '\n\nSeen in the thread.') as never)
  // The thread's history is read again after a restart of the window.
  await page.reload()
  await openTasks(page)
  await row('1').click()
  await chat.getByRole('button', { name: /repl(y|ies)/i }).last().click()
  const again = chat.locator('.reply-pane .message.user').filter({ hasText: 'Seen in the thread.' }).locator('.compact-quote-main')
  await again.click()
  await expect(source).toBeInViewport()
  await expect(chat).toBeVisible()
})
