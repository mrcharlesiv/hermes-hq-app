import { AxeBuilder } from '@axe-core/playwright'
import type { Page } from '@playwright/test'
import { expect, Fixture, jasper, test } from './support/fixture'
import { gateway, openStudio } from './support/open-claw'
import { base, installStudio } from './support/studio'

const words = 'Order the brass samples.'
const archive = 'https://archive.example.invalid:10000'
const submits = (server: Fixture) => server.calls.filter((c) => c.method === 'prompt.submit')
const copies = (server: Fixture) => server.threads.get('jasper-main')!.filter((row) => row.role === 'user' && row.text === words).length

async function link(page: Page, names: (string | RegExp)[]) {
  await page.getByRole('button', { name: 'Create chat or group', exact: true }).click()
  await page.getByRole('menuitem', { name: 'Add Bots from gateways', exact: true }).click()
  const picker = page.getByRole('dialog', { name: 'Add Bots from gateways' })
  for (const name of names) {
    const toggle = picker.getByRole('switch', { name })
    await toggle.click()
    await expect(toggle).toBeChecked()
  }
  await picker.getByRole('button', { name: 'Done', exact: true }).click()
}

// This window's own gateway and two others all have a Bot "jasper" with the chat "jasper-main". A message that went to
// the wrong one would be taken without an error, so every step counts what each of them received.
test('with three equal Bots, an unconfirmed message is checked, sent again and edited on its own gateway only', async ({ hq: { app, page, server } }, info) => {
  test.setTimeout(150000)
  const studio = new Fixture()
  const other = new Fixture()
  await installStudio(app, other, false, archive)
  await installStudio(app, studio)
  await app.evaluate(() => { (globalThis as typeof globalThis & { studioAttempts: number }).studioAttempts = 1 })
  await jasper(page)
  await page.locator('#composer').fill('Keep this draft.')
  await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Archive' }), archive)
  await expect.poll(() => app.windows().length).toBe(2)
  await app.evaluate(() => { (globalThis as typeof globalThis & { studioAttempts: number }).studioAttempts = 1 })
  await page.evaluate((address) => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
  await expect.poll(() => app.windows().length).toBe(3)
  await link(page, ['Jasper · @jasper · Studio', 'Jasper · @jasper · Archive'])
  const open = (name: string) => page.getByTitle('Jasper · @jasper · ' + name, { exact: true }).click()
  const chat = page.getByRole('dialog', { name: 'Jasper · Main chat' })
  const box = chat.getByRole('textbox')
  const held = chat.locator('.delivery')
  const check = held.getByRole('button', { name: 'Check delivery' })
  const reconnect = async () => {
    await chat.getByRole('button', { name: 'Reconnect' }).click()
    await expect(check).toBeEnabled()
  }
  const only = (count: number) => {
    expect(submits(studio)).toHaveLength(count)
    expect(submits(server)).toHaveLength(0)
    expect(submits(other)).toHaveLength(0)
  }

  // It arrived, and only the receipt was lost.
  await open('Studio')
  studio.interruptSubmit = 'after'
  await box.fill(words)
  await box.press('Enter')
  await expect(held).toContainText('Delivery unconfirmed')
  await expect(box).toHaveValue('')
  only(1)
  await reconnect()
  await box.press('Enter')
  only(1)
  await check.click()
  await expect(held).toHaveCount(0)
  await expect(chat.locator('.message.user', { hasText: words })).toHaveCount(1)
  expect(copies(studio)).toBe(1)
  only(1)

  // It never arrived. It waits through a reload, and stays out of the same chat on another gateway.
  studio.interruptSubmit = 'before'
  await box.fill('Book the kiln.')
  await box.press('Enter')
  await expect(held).toContainText('Delivery unconfirmed')
  only(2)
  await page.reload()
  await open('Archive')
  await expect(box).toBeEnabled()
  await expect(held).toHaveCount(0)
  await expect(box).toHaveValue('')
  await page.keyboard.press('Escape')
  await open('Studio')
  await expect(check).toBeEnabled()
  await expect(held.getByRole('button', { name: 'Send again' })).toHaveCount(0)
  await check.click()
  await expect(held).toContainText('Still unconfirmed')
  only(2)
  for (const theme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: theme, reducedMotion: 'reduce' })
    await chat.screenshot({ path: info.outputPath('unconfirmed-' + theme + '.png') })
  }
  const { violations } = await new AxeBuilder({ page }).include('dialog.linked-chat')
    .withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).setLegacyMode().analyze()
  expect(violations.filter((v) => ['serious', 'critical'].includes(v.impact || ''))).toEqual([])
  await box.fill('Something newer.')
  await held.getByRole('button', { name: 'Send again' }).click()
  await expect.poll(() => submits(studio).length).toBe(3)
  await expect(held).toHaveCount(0)
  await expect(box).toHaveValue('Something newer.')
  only(3)
  const [, first, again] = submits(studio).map((c) => c.params)
  expect(again).toMatchObject({ input_id: first.input_id, text: 'Book the kiln.', session_id: 'jasper-main' })
  studio.complete('jasper', 'Booked.')
  await expect(chat).toContainText('Booked.')

  // Edit gives the words back with the warning, and sends nothing.
  studio.interruptSubmit = 'before'
  await box.fill('Call the framer.')
  await box.press('Enter')
  await expect(held).toContainText('Delivery unconfirmed')
  await reconnect()
  await held.getByRole('button', { name: 'Edit' }).click()
  await expect(box).toHaveValue('Call the framer.')
  await expect(chat.getByRole('alert')).toContainText('Delivery is unconfirmed')
  await expect(held).toHaveCount(0)
  only(4)
  await page.keyboard.press('Escape')
  await expect(page.locator('#composer')).toHaveValue('Keep this draft.')
})

test('an unconfirmed OpenClaw message goes again under its first id', async ({ hq }) => {
  const { page, server } = hq
  const studio = await gateway(false)
  try {
    const remote = await openStudio(hq, studio)
    await remote.evaluate(() => window.hq.call('gatewayUse', { id: '' }))
    await link(page, [/Maple/])
    await page.getByRole('region', { name: 'Linked Bots' }).getByRole('button', { name: /Maple/ }).click()
    const chat = page.getByRole('dialog', { name: 'Maple · Main chat' })
    const held = chat.locator('.delivery')
    const deliver = studio.methods['chat.send']
    studio.methods['chat.send'] = () => ({ status: 'started' })
    await chat.getByRole('textbox').fill(words)
    await chat.getByRole('textbox').press('Enter')
    await expect(held).toContainText('Delivery unconfirmed')
    studio.methods['chat.send'] = deliver
    await chat.getByRole('button', { name: 'Reconnect' }).click()
    await held.getByRole('button', { name: 'Check delivery' }).click()
    await held.getByRole('button', { name: 'Send again' }).click()
    const sends = () => studio.calls.filter((c) => c.method === 'chat.send')
    await expect.poll(() => sends().length).toBe(2)
    await expect(held).toHaveCount(0)
    expect(sends()[1].params.idempotencyKey).toBe(sends()[0].params.idempotencyKey)
    expect(submits(server)).toHaveLength(0)
  } finally {
    studio.close()
  }
})
