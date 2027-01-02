import { expect, jasper, test } from './support/fixture'
import { button, card, dialog, favorites, item, pinned, seed, stored } from './support/favorites'

test('R07: Favorites Undo preserves edited, moved and duplicated cards across reload and keeps removal Undo separate', async ({
  hq: { page },
}) => {
  await jasper(page)
  await seed(page, [item('search', 'Original proof'), { ...item('search', 'Already home'), pageId: 'main' }])
  const panel = favorites(page)

  await button(panel, 'Favorites Options').click()
  await page.getByRole('menuitem', { name: 'Starter Layouts…' }).click()
  const layouts = dialog(page, 'Starter Layouts')
  await expect(layouts.getByRole('radio', { name: 'Add to Proofs', exact: true })).toBeChecked()
  await layouts.getByRole('button', { name: 'Voice & Capture' }).click()
  await button(layouts, 'Add to Proofs').click()
  await expect(card(page, 'Quick Ask')).toBeVisible()

  // Edit a generated card, add starter text, and move it to Home.
  await button(card(page, 'Quick Ask'), 'Edit Quick Ask').click()
  const editor = dialog(page, 'Edit Quick Ask')
  await editor.getByLabel('Action name').fill('My saved workflow')
  await editor.getByLabel('Starter text').fill('Check morning proofs')
  await editor.getByLabel('Page').selectOption('main')
  await button(editor, 'Save action').click()
  await expect(card(page, 'My saved workflow')).toBeVisible()

  // Return to Proofs, duplicate another generated card, then Undo the layout.
  await button(panel, 'Proofs').click()
  await button(panel, 'Arrange').click()
  await button(card(page, 'Voice Memo'), 'Duplicate Voice Memo').click()
  await button(panel, 'Done').click()
  await expect(card(page, 'Voice Memo Copy')).toBeVisible()

  await button(panel, 'Undo').click()
  await expect(panel).toContainText('Kept your edited action: My saved workflow (Home).')
  await expect(card(page, 'Original proof')).toBeVisible()
  await expect(card(page, 'Voice Memo Copy')).toBeVisible()
  await expect(card(page, 'Voice Memo')).toHaveCount(0)

  await page.reload()
  await pinned(page)
  const saved = await stored(page)
  expect(saved.find((a) => a.name === 'My saved workflow')).toMatchObject({
    pageId: 'main',
    message: 'Check morning proofs',
  })
  expect(saved.some((a) => a.name === 'Voice Memo Copy')).toBe(true)
  expect(saved.some((a) => a.name === 'Original proof')).toBe(true)

  // Deleting an individual card still has its own Undo.
  await button(panel, 'Arrange').click()
  await button(card(page, 'Original proof'), 'Remove Original proof').click()
  await button(panel, 'Done').click()
  await expect(card(page, 'Original proof')).toHaveCount(0)
  await button(panel, 'Undo').click()
  await expect(card(page, 'Original proof')).toBeVisible()
})

test('R08: Starter Layouts names the hidden destination page during search, defaults to Add, and requires deliberate replacement', async ({
  hq: { page },
}) => {
  await jasper(page)
  await seed(page, [item('search', 'Proof item'), { ...item('search', 'Cobalt'), pageId: 'main' }])
  const panel = favorites(page)

  const search = panel.getByRole('searchbox', { name: 'Search Favorites' })
  await search.fill('Cobalt')
  await expect(panel.getByRole('article')).toHaveCount(1)
  await expect(card(page, 'Cobalt')).toBeVisible()

  // Default path appends to Proofs without erasing the hidden card on Proofs.
  await button(panel, 'Favorites Options').click()
  await page.getByRole('menuitem', { name: 'Starter Layouts…' }).click()
  let layouts = dialog(page, 'Starter Layouts')
  await expect(layouts).toContainText(
    'Applies to Proofs. Your search only shows cards from Home, which stay where they are.',
  )
  await expect(layouts.getByRole('radio', { name: 'Add to Proofs', exact: true })).toBeChecked()
  await expect(layouts.getByRole('radio', { name: 'Replace 1 card on Proofs', exact: true })).not.toBeChecked()
  await expect(layouts).toContainText('0 visible, 1 hidden on Proofs.')
  await layouts.getByRole('button', { name: 'Voice & Capture' }).click()
  await button(layouts, 'Add to Proofs').click()
  await expect(panel).toContainText('Added Voice & Capture to Proofs')
  await expect(card(page, 'Proof item')).toBeVisible()
  await expect(card(page, 'Voice Memo')).toBeVisible()
  await button(panel, 'Undo').click()
  await expect(card(page, 'Voice Memo')).toHaveCount(0)

  // Deliberate replacement states the exact same scope in warning, action and Undo.
  await search.fill('Cobalt')
  await expect(panel.getByRole('article')).toHaveCount(1)
  await button(panel, 'Favorites Options').click()
  await page.getByRole('menuitem', { name: 'Starter Layouts…' }).click()
  layouts = dialog(page, 'Starter Layouts')
  await layouts.getByRole('radio', { name: 'Replace 1 card on Proofs', exact: true }).check()
  await layouts.getByRole('button', { name: 'Voice & Capture' }).click()
  await button(layouts, 'Replace 1 card on Proofs').click()
  await expect(panel).toContainText('Replaced 1 card on Proofs with Voice & Capture')
  await expect(card(page, 'Proof item')).toHaveCount(0)
  expect((await stored(page)).some((a) => a.name === 'Cobalt')).toBe(true)

  await button(panel, 'Undo').click()
  await expect(card(page, 'Proof item')).toBeVisible()
  expect((await stored(page)).map((a) => a.name)).toEqual(['Proof item', 'Cobalt'])
})

test('V05: This Gateway Only keeps other-gateway cards during replacement and preserves Undo across reload', async ({
  hq: { page },
}) => {
  await jasper(page)
  await seed(page, [
    item('search', 'Here'),
    item('send', 'Elsewhere', { gatewayId: 'https://example.invalid|two', message: 'Hi' }),
  ])
  const panel = favorites(page)

  await button(panel, 'Favorites Options').click()
  await page.getByRole('menuitemcheckbox', { name: 'This Gateway Only' }).click()
  await expect(panel.getByRole('article')).toHaveCount(1)

  await button(panel, 'Favorites Options').click()
  await page.getByRole('menuitem', { name: 'Starter Layouts…' }).click()
  const layouts = dialog(page, 'Starter Layouts')
  await expect(layouts.getByRole('radio', { name: 'Add to Proofs', exact: true })).toBeChecked()
  await expect(layouts).toContainText('Keeps 1 hidden card from other gateways.')
  await layouts.getByRole('radio', { name: 'Replace 1 card on Proofs', exact: true }).check()
  await layouts.getByRole('button', { name: 'Builder & Ops' }).click()
  await button(layouts, 'Replace 1 card on Proofs').click()

  await expect(card(page, 'Here')).toHaveCount(0)
  await expect(card(page, 'Upcoming Jobs')).toBeVisible()
  expect((await stored(page)).some((a) => a.name === 'Elsewhere')).toBe(true)

  // Reload without undoing: hidden other-gateway card remains saved and Undo stays recoverable.
  await page.reload()
  await pinned(page)
  expect((await stored(page)).some((a) => a.name === 'Elsewhere')).toBe(true)
  await expect(panel).toContainText('Replaced 1 card on Proofs with Builder & Ops')

  await button(panel, 'Undo').click()
  await expect(card(page, 'Here')).toBeVisible()
  await expect(card(page, 'Upcoming Jobs')).toHaveCount(0)
  expect((await stored(page)).map((a) => a.name)).toEqual(['Here', 'Elsewhere'])
})
