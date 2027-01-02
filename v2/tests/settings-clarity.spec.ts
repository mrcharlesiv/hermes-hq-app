import type { Page } from '@playwright/test'
import { localHelper } from './support/local-helper'
import { setupMessages } from '../src/shared/localSetup'
import { onThisComputer } from '../src/shared/computer'
import { accountAction, expect, jasper, test } from './support/fixture'
import { button, dialog } from './support/favorites'

const setup = (cause: keyof typeof setupMessages) => onThisComputer(setupMessages[cause], process.platform)
const settings = async (page: Page, name: string) => {
  await button(page, 'Settings').click()
  const panel = dialog(page, 'Settings')
  await panel.getByRole('navigation', { name: 'Settings', exact: true }).getByRole('button', { name, exact: true }).click()
  await expect(panel.locator('.agent-top h2')).toHaveText(name)
  return panel
}
test('menu bar search reaches its own switch whether or not desktop notifications are on', async ({ hq: { page } }) => {
  test.skip(process.platform !== 'darwin', 'Mac menu bar only')
  await jasper(page)
  const panel = await settings(page, 'Notifications')
  const input = panel.getByRole('combobox', { name: 'Search settings' })
  const switchFor = (name: string) => panel.getByRole('switch', { name, exact: true })
  const progress = switchFor('Show Progress in Menu Bar')
  const group = switchFor('Group Into One Item')
  const alerts = switchFor('Desktop notifications')
  await expect(progress).toBeVisible()
  const choose = async (term: string) => {
    await input.fill(term)
    await expect(panel.locator('.settings-results').getByRole('option', { selected: true })).toContainText(term)
    await input.press('Enter')
  }
  for (const alerting of [true, false])
    for (const showing of [true, false]) {
      if ((await alerts.getAttribute('aria-checked')) !== String(alerting)) await alerts.click()
      await expect(alerts).toHaveAttribute('aria-checked', String(alerting))
      if ((await progress.getAttribute('aria-checked')) !== String(showing)) await progress.click()
      await expect(group).toHaveCount(showing ? 1 : 0)
      await choose('Show Progress in Menu Bar')
      await expect(progress).toBeFocused()
      await choose('Group Into One Item')
      await expect(showing ? group : progress).toBeFocused()
      // Searching never changes the choice.
      await expect(progress).toHaveAttribute('aria-checked', String(showing))
    }
})

test('Copy Link is named as it reads, and its instructions are the description', async ({ hq: { page } }) => {
  await jasper(page)
  const panel = await settings(page, 'Appearance')
  const copy = button(panel, 'Copy Link')
  await expect(copy).toHaveAccessibleName('Copy Link')
  await expect(copy).toHaveAccessibleDescription(/Copy the link to add the themes there/)
})

test('the sync explanation lines up with the switches below it', async ({ hq: { page, resize } }) => {
  await jasper(page)
  const panel = await settings(page, 'Backup & recovery')
  const note = panel.locator('.sync-note')
  for (const [width, height] of [[1440, 900], [520, 500]] as const) {
    await resize(width, height)
    await expect(note).toBeVisible()
    const starts = await note.evaluate((el) => {
      const start = (item: Element) => item.getBoundingClientRect().left + parseFloat(getComputedStyle(item).paddingLeft)
      return [start(el), start(el.closest('.box')!.querySelector('.row')!)]
    })
    expect(Math.abs(starts[0] - starts[1])).toBeLessThan(0.6)
  }
})

test('settings that cannot be read offer the cause and one retry, then the search once they can', async ({
  hq: { app, page },
}) => {
  await localHelper(app, { agentConfig: { error: setup('install') } })
  await jasper(page)
  const panel = await settings(page, 'Memory settings')
  const failure = panel.locator('.setup-feedback')
  await expect(failure).toContainText('Jasper needs setup')
  await expect(failure).toContainText(setup('install'))
  await expect(panel.locator('.agent-scroll').getByRole('searchbox')).toHaveCount(0)
  await expect(button(panel, 'Reload settings')).toHaveCount(0)
  await expect(panel.getByText('Review them before saving.')).toHaveCount(0)
  // Another Bot has the same missing installation.
  await expect(failure.getByRole('combobox')).toHaveCount(0)
  await button(failure, 'Setup Guide').click()
  await expect.poll(() => app.evaluate(() => (globalThis as any).links.length)).toBe(1)

  await localHelper(app, { agentConfig: { value: { revision: 'one', fields: [], issues: [] } } })
  await button(failure, 'Check again').click()
  await expect(failure).toHaveCount(0)
  await expect(panel.locator('.agent-scroll').getByRole('searchbox')).toBeVisible()
  await expect(panel.getByText('Review them before saving.')).toBeVisible()
})

test('Kanban, Memory and Tasks offer the step that fits the problem', async ({ hq: { app, page } }) => {
  const fail = (error: string) =>
    localHelper(app, { agentBoard: { error }, agentMemory: { error }, tasks: { error } })
  await jasper(page)
  await page.locator('#composer').fill('Keep the samples')
  const open = async (name: string) => {
    await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
    await page.getByRole('group', { name: 'More destinations' }).getByRole('button', { name, exact: true }).click()
    return page.getByRole('main', { name, exact: true })
  }
  await fail(setup('profile'))
  for (const name of ['Kanban', 'Memory']) {
    const main = await open(name)
    const failure = main.locator('.setup-feedback')
    await expect(failure).toHaveAttribute('data-cause', 'profile')
    await expect(failure).toContainText('Jasper needs setup')
    await expect(button(failure, 'Setup Guide')).toBeVisible()
    await failure.getByRole('combobox', { name: 'Choose another Bot' }).selectOption({ label: 'Atlas' })
    await expect(main.locator('.setup-feedback')).toContainText('Atlas needs setup')
    await main.locator('.setup-feedback').getByRole('combobox').selectOption({ label: 'Jasper' })
    await expect(main.locator('.setup-feedback')).toContainText('Jasper needs setup')
  }
  // Tasks is one list for every Bot, so another Bot would not fix it.
  const tasks = await open('Tasks')
  await expect(tasks.locator('.setup-feedback')).toBeVisible()
  await expect(tasks.locator('.setup-feedback').getByRole('combobox')).toHaveCount(0)

  // A read that may work next time keeps the plain retry.
  await fail('Hermes timed out. Refresh before trying again.')
  const memory = await open('Memory')
  await expect(memory.getByRole('alert')).toContainText('Hermes timed out.')
  await expect(button(memory, 'Try again')).toBeVisible()
  await expect(memory.locator('.setup-feedback')).toHaveCount(0)
})

test('provider and plugin search come first and show their matches right below', async ({ hq: { page, resize } }) => {
  await jasper(page)
  await resize(1440, 900)
  await accountAction(page, 'Advanced Bot settings')
  const panel = dialog(page, 'Settings')
  const body = panel.locator('.agent-scroll')
  const nav = panel.getByRole('navigation', { name: 'Settings', exact: true })
  await page.evaluate(() => (document.documentElement.dataset.uiScale = 'largest'))
  for (const [place, label, row, query, found] of [
    ['Models & providers', 'Search providers and models', 'Custom endpoints', 'studio', 'Local'],
    ['Apps & extensions', 'Search plugins and servers', 'Plugin updates', 'local-notes', 'local-notes'],
  ]) {
    await nav.getByRole('button', { name: place, exact: true }).click()
    const field = body.getByRole('searchbox', { name: label })
    const link = body.getByRole('button', { name: new RegExp('^' + row) })
    await expect(link).toBeVisible()
    await expect(field).toBeInViewport()
    await field.fill(query)
    await expect(link).toHaveCount(0)
    await expect(body.locator('summary, .row').filter({ hasText: found }).first()).toBeInViewport()
    await field.press('Escape')
    await expect(field).toHaveValue('')
    await expect(link).toBeVisible()
  }
})
