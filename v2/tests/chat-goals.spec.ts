import { expect, test } from './support/fixture'

test('synced goals keep the objective in one bubble and retain command details', async ({
  hq: { page, server, resize },
}) => {
  const words = 'Plan a garden for the reading room. List plants, supplies and a weekly watering schedule.'
  const receipt = '⊙ Goal set (25-turn budget): ' + words
  const result = (id: number, output: string) => ({
    role: 'system',
    row_id: id,
    display_kind: 'command_result',
    text: output,
    display_metadata: { command: '/goal', output },
  })
  server.threads.set('jasper-main', [
    result(1, receipt + '\nControls: /goal status · /goal pause · /goal resume · /goal clear'),
    { role: 'user', row_id: 2, text: '/goal ' + words },
    result(3, '⊙ Goal set: Pick a pot.\nCompletion contract:\nCheck the size.'),
    { role: 'user', row_id: 4, text: '/goal status' },
  ])
  await page.locator('.bot-button[data-profile="jasper"]').click()
  await resize(520, 550)
  const bubble = page.locator('.user .bubble').first()
  await expect(bubble.locator('.goal-heading')).toHaveText('Goal · Up to 25 turns')
  await expect(bubble).toContainText(words)
  await expect(bubble).not.toContainText('/goal')
  await expect(page.getByText(words, { exact: false })).toHaveCount(1)
  await expect(page.locator('.user .bubble').last()).toHaveText('/goal status')
  await expect(page.getByText('Controls:', { exact: false })).toHaveCount(0)
  const details = page.locator('.chat-update').filter({ has: page.locator('summary', { hasText: /^Goal$/ }) })
  await expect(details.locator('summary')).toBeVisible()
  await expect(details.locator('pre')).not.toBeVisible()
  await details.locator('summary').focus()
  await page.keyboard.press('Enter')
  await expect(details.locator('pre')).toBeVisible()
  await expect(details.locator('pre')).toContainText('Check the size.')
  expect(await bubble.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true)
  await page.getByRole('button', { name: 'Chat actions' }).press('Enter')
  await page.getByRole('menuitem', { name: 'Find in chat' }).press('Enter')
  const field = page.getByRole('textbox', { name: 'Find in chat' })
  await field.fill('/goal Plan')
  await expect(page.locator('.find-bar [role=status]')).toHaveText('1 / 1')
  await field.press('Escape')
  await expect(bubble.locator('.goal-heading')).toHaveText('Goal · Up to 25 turns')
  expect(server.calls.some((c) => ['slash.exec', 'prompt.submit'].includes(c.method))).toBe(false)
})
