import type { Page } from '@playwright/test'
import { test, expect, jasper } from './support/fixture'

const project = (id: string, name: string, more: object = {}) => ({
  id,
  slug: id,
  name,
  created_at: 100,
  primary_path: '/Users/me/' + id,
  folders: [{ path: '/Users/me/' + id }],
  ...more,
})

async function openSessions(page: Page) {
  await page
    .getByRole('navigation', { name: 'Workspace' })
    .getByRole('button', { name: 'More', exact: true })
    .click()
  await page
    .getByRole('group', { name: 'More destinations' })
    .getByRole('button', { name: 'Sessions', exact: true })
    .click()
}

test('Start new chats in Last used selects each Bot’s own project, with No project one click away', async ({
  hq: { page, server, resize },
}, info) => {
  server.projectLists.set('jasper', [project('book', 'Book release')] as never)
  server.projectLists.set('atlas', [project('site', 'Site'), project('ledger', 'Ledger')] as never)
  server.projectLists.set('default', [project('desk', 'Otto desk')] as never)
  const shot = async (name: string) =>
    page.screenshot({ animations: 'disabled', path: info.outputPath(name + '.png') })
  await jasper(page)
  await openSessions(page)
  const panel = page.getByRole('complementary', { name: 'Sessions', exact: true })
  const picker = page.getByRole('button', { name: /^Choose project/ })
  const none = page.getByRole('button', { name: 'No project', exact: true })
  const bot = page.locator('[data-session-bot]')
  const composer = page.locator('#composer')
  const talkTo = async (name: RegExp) => {
    await bot.click()
    await page.getByRole('menuitemradio', { name }).click()
    await expect(bot).toContainText(name)
  }
  const pick = async (name: RegExp) => {
    await picker.click()
    await page.getByRole('menuitemradio', { name }).click()
    await expect(picker).toContainText(name)
  }
  await talkTo(/Jasper/)
  await pick(/Book release/)
  await talkTo(/Atlas/)
  await expect(picker).not.toContainText('Book release')
  await pick(/Ledger/)
  await expect(none).toHaveCount(0)

  await page.getByRole('button', { name: 'Settings', exact: true }).press('Enter')
  const settings = page.getByRole('dialog', { name: 'Settings', exact: true })
  await settings.getByRole('button', { name: 'Typing & shortcuts', exact: true }).click()
  const choice = settings.getByLabel('Start new chats in')
  await expect(choice).toHaveValue('')
  await choice.selectOption({ label: 'Last used' })
  await choice.scrollIntoViewIfNeeded()
  await shot('settings')
  await page.keyboard.press('Escape')

  await talkTo(/Jasper/)
  await expect(picker).toContainText('Book release')
  await talkTo(/Atlas/)
  await expect(picker).toContainText('Ledger')
  await shot('last-project')
  await resize(520, 500)
  await expect(none).toBeInViewport()
  await expect(composer).toBeInViewport()
  await shot('compact')
  await resize(1280, 820)
  await composer.fill('Plan the week')
  await none.click()
  await expect(picker).toHaveAttribute('aria-label', 'Choose project')
  await expect(none).toHaveCount(0)
  await expect(composer).toHaveValue('Plan the week')
  await expect(composer).toBeFocused()

  // A list narrowed to Home starts chats in no project.
  await composer.fill('')
  await pick(/Ledger/)
  const narrow = async () => {
    await panel.getByRole('button', { name: /Sort and group chats/ }).click()
    await page.getByRole('menuitem', { name: 'Project filter', exact: true }).press('ArrowRight')
    await page.getByRole('menuitemcheckbox', { name: 'Home', exact: true }).press('Enter')
    if (await page.getByRole('menu').first().isVisible()) await page.keyboard.press('Escape')
  }
  const start = panel.locator('.sessions-new')
  await bot.click()
  await page.getByRole('menuitemradio', { name: /Hermes/ }).click()
  await pick(/Otto desk/)
  await start.click()
  await expect(picker).toContainText('Otto desk')
  await narrow()
  await start.click()
  await page.waitForTimeout(300)
  await expect(picker).toHaveAttribute('aria-label', 'Choose project')
  await narrow()
  await start.click()
  await expect(picker).toContainText('Otto desk')

  // A project that is gone leaves the chat as it is today.
  await talkTo(/Jasper/)
  await expect(picker).toContainText('Book release')
  server.projectLists.set('jasper', [project('book', 'Book release', { archived: true })] as never)
  await page.reload()
  await jasper(page)
  await openSessions(page)
  const reads = () => server.calls.filter((call) => call.method === 'projects.list').length
  const before = reads()
  await talkTo(/Jasper/)
  await expect.poll(reads).toBeGreaterThan(before)
  await page.waitForTimeout(300)
  await expect(picker).toHaveAttribute('aria-label', 'Choose project')
  expect(server.calls.filter((call) => call.method === 'session.create')).toHaveLength(0)
})
