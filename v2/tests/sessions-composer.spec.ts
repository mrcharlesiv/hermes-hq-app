import { expect, jasper, test } from './support/fixture'

test.use({ withAgent: true, visualReferences: true })

test('Compact Sessions uses the same Bot and project chooser from both New chat buttons', async ({
  hq: { page, server, resize },
}) => {
  await jasper(page)
  await page.locator('#composer').fill('Keep this fictional draft.')
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  const settings = page.getByRole('dialog', { name: 'Settings', exact: true })
  await settings
    .getByRole('navigation', { name: 'Settings', exact: true })
    .getByRole('button', { name: 'Appearance', exact: true })
    .click()
  await settings.getByLabel('Interface text', { exact: true }).selectOption('largest')
  await page.keyboard.press('Escape')
  await resize(520, 500)
  await page.emulateMedia({ colorScheme: 'dark', reducedMotion: 'reduce', contrast: 'more' })
  await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
  await page.locator('#workspace-more').getByRole('button', { name: 'Sessions', exact: true }).click()
  const main = page.getByRole('main', { name: 'Sessions', exact: true })
  const toolbar = main.locator('.sessions-new')
  const empty = main.locator('.library-empty').getByRole('button', { name: 'New chat', exact: true })
  await expect(main.getByLabel('Workspace Bot')).toHaveValue('jasper')
  await expect(main.getByLabel('Filter chats by Bot')).toHaveValue('*')
  await expect(empty).toBeVisible()
  await expect(main.getByRole('button', { name: 'New chat', exact: true })).toHaveCount(2)
  await page.evaluate(async () => {
    await document.fonts.ready
  })
  const layout = await empty.evaluate((button) => {
    const list = button.closest('.directory-list')!
    const search = document.querySelector<HTMLInputElement>('.sessions-tools input[type=search]')!
    const bar = search.closest('.sessions-tools')!
    return {
      bottomClippedPx: Math.max(
        0,
        button.getBoundingClientRect().bottom - list.getBoundingClientRect().bottom,
      ),
      searchWidth: search.clientWidth,
      focus: document.activeElement === search,
      barBorder: getComputedStyle(bar).borderColor,
    }
  })
  expect(layout.bottomClippedPx).toBeLessThanOrEqual(1)
  expect(layout.searchWidth).toBeGreaterThan(155)
  expect(layout.focus).toBe(true)
  await toolbar.click()
  const chooser = page.getByRole('dialog', { name: 'New Chat With…' })
  const selected = chooser.getByLabel('Choose a Bot')
  await expect(selected).toHaveValue('jasper')
  const headerResult = { chooser: true, bot: await selected.inputValue() }
  await chooser.getByRole('button', { name: 'Cancel', exact: true }).click()
  await expect(chooser).toBeHidden()
  await expect(main.getByLabel('Workspace Bot')).toHaveValue('jasper')
  await empty.click()
  const draft = page.locator('.session-recipient strong')
  await expect(chooser.or(draft).first()).toBeVisible()
  const emptyResult = (await chooser.isVisible())
    ? { chooser: true, bot: await selected.inputValue() }
    : { chooser: false, bot: await draft.innerText() }
  const sends = server.calls.filter((c) => ['session.create', 'prompt.submit'].includes(c.method)).length
  expect(sends).toBe(0)
  expect(emptyResult).toEqual(headerResult)
})

test('New Bot remembers an interrupted form until Cancel or Create', async ({ hq: { page, app } }) => {
  await jasper(page)
  const editor = page.locator('.bot-editor')
  const name = editor.getByLabel('Bot name')
  const description = editor.getByLabel('Description')
  const open = async () => {
    await page.getByRole('button', { name: 'New Bot', exact: true }).first().click()
    await expect(editor).toBeVisible()
  }
  await open()
  await name.fill('Herald')
  await description.fill('Review exhibition labels')
  await page.keyboard.press('Escape')
  await expect(editor).toHaveCount(0)
  await open()
  await expect(name).toHaveValue('Herald')
  await expect(description).toHaveValue('Review exhibition labels')
  await app.evaluate(({ Menu }) => {
    const settings = Menu.getApplicationMenu()!
      .items.flatMap((m) => m.submenu?.items ?? [])
      .find((i) => /^Settings/.test(i.label))
    if (!settings) throw Error('Settings menu is missing')
    settings.click()
  })
  await expect(page.getByRole('dialog', { name: 'Settings', exact: true })).toBeVisible()
  await page.keyboard.press('Escape')
  await open()
  await expect(name).toHaveValue('Herald')
  await editor.getByRole('button', { name: 'Cancel', exact: true }).click()
  await open()
  await expect(name).toHaveValue('')
  await expect(description).toHaveValue('')
})
