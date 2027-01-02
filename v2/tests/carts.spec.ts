import type { Locator, Page } from '@playwright/test'
import { AxeBuilder } from '@axe-core/playwright'
import { cartKey } from '../src/shared/carts'
import { expect, jasper, test, type Fixture } from './support/fixture'

const item = {
  title: 'Reed notebook',
  store: 'Rain Paper',
  currency: 'EUR',
  price: 28,
  stock: 'in',
  url: 'https://rain.example.test/notebook',
  options: [{ name: 'Cover', value: 'Plum', values: ['Plum', 'Ochre'] }],
}
const button = (root: Locator | Page, name: string) => root.getByRole('button', { name, exact: true })
const board = (page: Page, profile = 'jasper') =>
  page.evaluate((profile) => window.hq.call('carts', { profile, action: 'list' }), profile)
const prompts = (server: Fixture) => server.calls.filter(({ method }) => method === 'prompt.submit')

async function showProduct(server: Fixture, page: Page) {
  server.threads.get('jasper-main')!.push({
    role: 'tool',
    row_id: 901,
    name: 'show_products',
    tool_call_id: 'cart-notebook',
    timestamp: Date.now() / 1000,
    args: { products: [structuredClone(item)] },
    text: '{"ok":true}',
  })
  await jasper(page)
  return page.locator('.result-card.shopping')
}

test('a cart follows its chat across reloads and stays with the Bot that found the product', async ({
  hq: { page, server, resize },
}) => {
  await resize(1440, 900)
  const card = await showProduct(server, page)
  const draft = page.locator('#composer')
  await draft.fill('Look for recycled paper too')
  await button(card, 'Add to cart').click()
  await expect(button(page, 'View cart')).toContainText('1 item')
  await button(page, 'View cart').click()
  const cart = page.locator('aside.inspector .shopping-cart')
  await expect(cart).toContainText('Reed notebook')
  await button(cart, 'Increase quantity of Reed notebook').click()
  await expect(button(page, 'View cart')).toContainText('2 items')
  await button(cart, 'Set budget').click()
  const budget = page.getByRole('dialog')
  await budget.getByLabel('Budget in EUR').fill('80.50')
  await button(budget, 'Save budget').click()
  await button(cart, 'Save for later').click()
  await expect(button(cart, 'Move to cart')).toBeVisible()
  await expect(draft).toHaveValue('Look for recycled paper too')
  const saved = await board(page)
  expect(saved.carts).toMatchObject([
    {
      sid: 'jasper-main',
      budget: 8050,
      currency: 'EUR',
      lines: [
        { title: item.title, price: 2800, qty: 2, saved: true, options: [{ name: 'Cover', value: 'Plum' }] },
      ],
    },
  ])
  expect((await board(page, 'atlas')).carts).toEqual([])
  const writes = server.calls.filter(
    (call) => call.method === 'profiles.configure' && call.params.ui_meta?.[cartKey],
  )
  expect(writes.map(({ params }) => [params.name, params.ui_meta_expected_revisions?.[cartKey]])).toEqual([
    ['jasper', 0],
    ['jasper', 1],
    ['jasper', 2],
    ['jasper', 3],
  ])

  await button(page, 'Close cart').click()
  await page.reload()
  await expect(page.locator('.chat-title')).toContainText('Jasper')
  await button(page.locator('.place-bar'), 'More').click()
  await button(page.getByRole('group', { name: 'More destinations' }), 'Carts').click()
  const work = page.getByRole('main', { name: 'Carts', exact: true })
  const entry = work.locator('.shopping-carts button.cart-entry')
  await expect(entry).toHaveCount(1)
  await work.getByLabel('Workspace Bot').selectOption('atlas')
  await expect(entry).toHaveCount(0)
  await work.getByLabel('Workspace Bot').selectOption('jasper')
  await entry.click()
  await button(work, 'Move to cart').click()
  await expect(button(work, 'Save for later')).toBeVisible()
  await button(work, 'Open chat').click()
  await expect(button(page, 'View cart')).toContainText('2 items')
  expect((await board(page)).carts[0].lines[0].saved).toBe(false)
  expect(prompts(server)).toHaveLength(0)
})

test('compact cart controls protect locked items and the budget, and a replacement keeps the quantity', async ({
  hq: { page, server, resize },
}) => {
  const card = await showProduct(server, page)
  await resize(520, 720)
  await button(card, 'Add to cart').click()
  await button(page, 'View cart').click()
  const cart = page.locator('aside.inspector .shopping-cart')
  await button(cart, 'Increase quantity of Reed notebook').click()
  await button(cart, 'Lock Reed notebook').click()
  await expect(button(cart, 'Unlock Reed notebook')).toBeEnabled()
  await expect(button(cart, 'Decrease quantity of Reed notebook')).toBeDisabled()
  await expect(button(cart, 'Save for later')).toBeDisabled()
  await expect(button(cart, 'Clear cart…')).toBeDisabled()
  await button(cart, 'Set budget').click()
  const budget = page.getByRole('dialog', { name: 'Cart budget' })
  await budget.getByLabel('Budget in EUR').fill('50')
  await button(budget, 'Save budget').click()
  await expect(button(cart, 'Edit budget')).toBeEnabled()
  await expect(button(cart, 'Prepare checkout')).toBeDisabled()
  await button(cart, 'Unlock Reed notebook').click()
  await expect(button(cart, 'Lock Reed notebook')).toBeEnabled()
  await button(page, 'Close cart').click()
  await card.getByRole('combobox', { name: 'Cover' }).selectOption('Ochre')
  await button(card, 'Replace item…').click()
  const swap = page.getByRole('dialog', { name: 'Replace item' })
  await expect(swap).toContainText('Ochre')
  await swap.getByRole('button', { name: /Plum/ }).click()
  await expect(swap).toBeHidden()
  const [updated] = (await board(page)).carts
  expect(updated.budget).toBe(5000)
  expect(updated.lines).toMatchObject([
    { qty: 2, locked: false, options: [{ name: 'Cover', value: 'Ochre' }] },
  ])
  expect(updated.lines[0].price).toBeUndefined()
  expect(prompts(server)).toHaveLength(0)
})

test('a changed variant needs a fresh quote and preparing checkout only sends the reviewed request', async ({
  hq: { page, server, resize },
}) => {
  await resize(1440, 900)
  const card = await showProduct(server, page)
  await card.getByRole('combobox', { name: 'Cover' }).selectOption('Ochre')
  await button(card, 'Add to cart').click()
  await button(page, 'View cart').click()
  const cart = page.locator('aside.inspector .shopping-cart')
  await expect(cart).toContainText('Ochre')
  const line = (await board(page)).carts[0].lines[0]
  expect(line.options).toEqual([{ name: 'Cover', value: 'Ochre' }])
  expect(line.price).toBeUndefined()
  await button(cart, 'Prepare checkout').click()
  const review = page.getByRole('dialog')
  await expect(review).toContainText('Rain Paper')
  await expect(review).toContainText('Ochre')
  expect(prompts(server)).toHaveLength(0)
  await page.keyboard.press('Escape')
  await expect(review).toBeHidden()
  expect((await board(page)).carts[0].pending).toBeUndefined()
  await button(cart, 'Prepare checkout').click()
  await button(review, 'Send request').click()
  await expect.poll(() => prompts(server).length).toBe(1)
  const [request] = prompts(server)
  expect(request.profile).toBe('jasper')
  expect(request.params.text).toContain('Reed notebook')
  expect(request.params.text).toContain('Ochre')
  expect(request.params.text).toMatch(/do not .*pay/i)
  expect(request.params.text).not.toContain(': pay]')
  await expect(button(page, 'View cart')).toContainText('Checkout requested')
  expect((await board(page)).carts[0].pending?.store).toBe('Rain Paper')
  await page.reload()
  await expect(button(page, 'View cart')).toContainText('Checkout requested')
  const requestText = page.locator('.cart-request')
  await expect(requestText.locator('summary')).toHaveText('Prepare checkout')
  await expect(requestText.locator('div')).toBeHidden()
  await requestText.locator('summary').press('Enter')
  await expect(requestText.locator('div')).toBeVisible()
  await expect(requestText).toContainText('Ochre')
  expect(prompts(server)).toHaveLength(1)
})

for (const changed of [false, true]) {
  test(
    changed
      ? 'a different variant in a checkout quote blocks approval and preserves the cart'
      : 'a matching checkout quote reserves the reviewed order once without claiming store confirmation',
    async ({ hq: { page, server, resize } }) => {
      await resize(1440, 900)
      const card = await showProduct(server, page)
      await button(card, 'Add to cart').click()
      await button(page, 'View cart').click()
      await button(page.locator('aside.inspector .shopping-cart'), 'Prepare checkout').click()
      await button(page.getByRole('dialog'), 'Send request').click()
      await expect(button(page, 'View cart')).toContainText('Checkout requested')
      await expect.poll(() => prompts(server).length).toBe(1)
      await expect.poll(() => server.active.has('jasper-main')).toBe(false)
      const pending = await board(page)
      const cover = changed ? 'Ochre' : 'Plum'
      server.threads.get('jasper-main')!.push({
        role: 'tool',
        row_id: 902,
        name: 'order_card',
        tool_call_id: 'cart-order',
        timestamp: Date.now() / 1000,
        text: '{"ok":true}',
        args: {
          store: item.store,
          currency: item.currency,
          total: item.price,
          pay_with: 'Shop Pay · Visa ending 1234',
          ship_to: { name: 'Ivy Moss', address: 'Willow Court' },
          items: [
            {
              title: item.title,
              url: item.url,
              qty: 1,
              price: item.price,
              options: [{ name: 'Cover', value: cover }],
            },
          ],
        },
      })
      await page.reload()
      const order = page.locator('.result-card.order')
      const approve = order.getByRole('button', { name: /^Shop Pay EUR/ })
      await approve.click()
      await expect(order.locator('form')).toContainText('Cover · ' + cover)
      expect(await board(page)).toEqual(pending)
      expect(prompts(server)).toHaveLength(1)
      await approve.click()
      if (changed) {
        await expect(order.getByRole('alert')).toContainText('Return to the original cart')
        expect(await board(page)).toEqual(pending)
        expect(prompts(server)).toHaveLength(1)
        await button(order, 'Back').click()
        await button(order, 'Cancel order').click()
        await button(order.locator('form'), 'Cancel order').click()
        await expect(order.locator('.result-receipt')).toHaveText('Cancel the order')
        const [released] = (await board(page)).carts
        expect(released.pending).toBeUndefined()
        expect(released.lines).toEqual(pending.carts[0].lines)
        expect(released.orders).toEqual([])
        expect(prompts(server)).toHaveLength(2)
        expect(prompts(server)[1].params.text).toContain('Nothing should be charged.')
      } else {
        await expect(order.locator('.result-receipt')).toContainText('Approve EUR')
        const reserved = await board(page)
        expect(reserved.revision).toBe(pending.revision + 1)
        expect(reserved.carts[0].pending).toBeUndefined()
        expect(reserved.carts[0].lines).toEqual([])
        expect(reserved.carts[0].orders).toMatchObject([
          { store: item.store, total: 2800, status: 'submitted' },
        ])
        expect(prompts(server)).toHaveLength(2)
        expect(prompts(server)[1].params.text).toContain('Use Shop Pay only.')
        await expect.poll(() => server.active.has('jasper-main')).toBe(false)
        await page.reload()
        await expect(order.locator('.result-receipt')).toContainText('Approve EUR')
        await expect(approve).toHaveCount(0)
        expect(await board(page)).toEqual(reserved)
        expect(prompts(server)).toHaveLength(2)
      }
    },
  )
}

test('compact and wide carts support keyboard review in light and dark themes', async ({
  hq: { page, server, resize },
}, info) => {
  const card = await showProduct(server, page)
  await button(card, 'Add to cart').press('Enter')
  const inspector = page.locator('aside.inspector')
  const cart = inspector.locator('.shopping-cart')
  for (const colorScheme of ['light', 'dark'] as const) {
    const compact = colorScheme === 'dark'
    await page.emulateMedia({
      colorScheme,
      reducedMotion: 'reduce',
      contrast: compact ? 'more' : 'no-preference',
    })
    await resize(compact ? 520 : 1440, compact ? 720 : 900)
    await expect(page.locator('html')).toHaveAttribute('data-theme', colorScheme)
    await page.evaluate(() => document.fonts.ready)
    await button(page, 'View cart').press('Enter')
    await expect(cart).toContainText('Reed notebook')
    await expect(cart).toBeVisible()
    await expect.poll(() => cart.evaluate((el) => el.scrollWidth - el.clientWidth)).toBeLessThanOrEqual(1)
    const path = info.outputPath('cart-' + colorScheme + '.png')
    await inspector.screenshot({ path, scale: 'css', animations: 'disabled' })
    await info.attach('cart-' + colorScheme, { path, contentType: 'image/png' })
    const { violations } = await new AxeBuilder({ page })
      .setLegacyMode()
      .include('aside.inspector .shopping-cart')
      .withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'])
      .analyze()
    expect(violations.map((v) => [v.id, v.nodes.map((n) => [n.target, n.failureSummary])])).toEqual([])
    await button(cart, 'Prepare checkout').press('Enter')
    await expect(page.getByRole('dialog')).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(page.getByRole('dialog')).toBeHidden()
    await expect(cart).toBeVisible()
    await button(page, 'Close cart').press('Enter')
    await expect(cart).toBeHidden()
  }
  expect(prompts(server)).toHaveLength(0)
})

test('a stale edit or a read-only gateway cannot overwrite a shopping cart', async ({
  hq: { page, server },
}) => {
  const card = await showProduct(server, page)
  await button(card, 'Add to cart').click()
  await expect(button(page, 'View cart')).toBeVisible()
  const saved = await board(page)
  const update = (revision: number) =>
    page.evaluate(
      (revision) =>
        window.hq.call('carts', {
          action: 'budget',
          profile: 'jasper',
          sid: 'jasper-main',
          revision,
          budget: 3000,
        }),
      revision,
    )
  await expect(update(saved.revision - 1)).rejects.toThrow(/changed on another device/)
  expect(await board(page)).toEqual(saved)
  await page.evaluate(() => window.hq.call('gatewayReadOnly', { enabled: true }))
  await page.reload()
  await expect(card).toBeVisible()
  await expect(button(card, 'Add to cart')).toHaveCount(0)
  await expect(button(page, 'View cart')).toHaveCount(0)
  await button(page.locator('.place-bar'), 'More').click()
  const more = page.getByRole('group', { name: 'More destinations' })
  await expect(more).toBeVisible()
  await expect(button(more, 'Carts')).toHaveCount(0)
  await expect(update(saved.revision)).rejects.toThrow(/Read-only/)
  expect(prompts(server)).toHaveLength(0)
})
