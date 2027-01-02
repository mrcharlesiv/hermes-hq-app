import type { ElectronApplication, Page } from '@playwright/test'
import { test, expect, jasper, type Fixture } from './support/fixture'

const notice = (page: Page) => page.locator('.toast')

// The main chat can't be archived, so the command answers with a short notice.
async function raise(app: ElectronApplication, page: Page) {
  await expect(notice(page)).toHaveCount(0, { timeout: 15000 })
  await app.evaluate(({ Menu }) => {
    const items = Menu.getApplicationMenu()!.items.flatMap((x) => x.submenu?.items ?? [])
    items.find((x) => /^Archive Chat/.test(x.label))!.click()
  })
  await expect(notice(page)).toBeVisible()
}

async function ask(page: Page, server: Fixture) {
  server.send('jasper', 'jasper-main', 'message.start', {}, 'notice-run')
  server.send('jasper', 'jasper-main', 'approval.request', {
    request_id: 'notice-request', command: 'rm sample.txt', description: 'Delete a file',
    choices: ['once', 'session', 'always', 'deny'],
  }, 'notice-run')
  await expect(page.getByRole('button', { name: 'Allow once' })).toBeVisible()
}

test('a notice never covers the answers to an approval', async ({ hq: { app, page, server, resize } }, info) => {
  await jasper(page)
  await ask(page, server)
  for (const [width, height] of [[1280, 800], [900, 700], [520, 500]]) {
    await resize(width, height)
    await raise(app, page)
    await page.screenshot({ path: info.outputPath(`notice-${width}.png`), scale: 'css' })
    const box = (await notice(page).boundingBox())!
    expect(box.y).toBeGreaterThanOrEqual(0)
    for (const name of ['Allow once', 'Allow this session', 'Always allow', 'Deny']) {
      const button = (await page.getByRole('button', { name, exact: true }).boundingBox())!
      const apart = box.y + box.height <= button.y || box.y >= button.y + button.height ||
        box.x + box.width <= button.x || box.x >= button.x + button.width
      expect(apart, `${name} at ${width} by ${height}`).toBe(true)
    }
  }
})

test('a notice stays while pointed at and leaves soon after', async ({ hq: { app, page } }) => {
  await jasper(page)
  await raise(app, page)
  await notice(page).hover()
  await page.waitForTimeout(7000)
  await expect(notice(page)).toBeVisible()
  await page.mouse.move(5, 5)
  await expect(notice(page)).toHaveCount(0, { timeout: 3000 })
})

test('a pointer left on a notice does not keep it for good', async ({ hq: { app, page } }) => {
  await jasper(page)
  await raise(app, page)
  await notice(page).hover()
  await expect(notice(page)).toHaveCount(0, { timeout: 23000 })
})

test('a notice stays while it holds keyboard focus', async ({ hq: { app, page } }) => {
  await jasper(page)
  await raise(app, page)
  await notice(page).evaluate((el) => {
    const button = el.appendChild(document.createElement('button'))
    button.textContent = 'Sample action'
    button.focus()
  })
  await page.waitForTimeout(7000)
  await expect(notice(page)).toBeVisible()
  await page.locator('#composer').focus()
  await expect(notice(page)).toHaveCount(0, { timeout: 3000 })
})

test('the model button is at least 24 pixels tall and a waiting Bot reads clearly', async ({
  hq: { page, server },
}, info) => {
  await jasper(page)
  const box = (await page.locator('.header-model-action').boundingBox())!
  expect(box.height).toBeGreaterThanOrEqual(24)
  expect(box.width).toBeGreaterThanOrEqual(24)
  // The middle of the title keeps opening details.
  await page.locator('.chat-title').click()
  await expect(page.locator('.chat-title')).toHaveAttribute('aria-expanded', 'false')
  await page.locator('.chat-title').click()
  await ask(page, server)
  for (const colorScheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
    const line = page.locator('.bot-entry.selected small.attention')
    await expect(line).toHaveText('Waiting for your approval')
    await page.screenshot({ path: info.outputPath(`waiting-${colorScheme}.png`), scale: 'css' })
    await expect.poll(() => line.evaluate((el) => {
      const canvas = document.createElement('canvas').getContext('2d', { willReadFrequently: true })!
      const layers: string[] = []
      for (let at: Element | null = el; at; at = at.parentElement) layers.unshift(getComputedStyle(at).backgroundColor)
      const light = () => {
        const [r, g, b] = [...canvas.getImageData(0, 0, 1, 1).data].map((v) =>
          v / 255 <= 0.04045 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
      }
      const paint = (color: string) => { canvas.fillStyle = color; canvas.fillRect(0, 0, 1, 1) }
      layers.forEach(paint)
      const back = light()
      paint(getComputedStyle(el).color)
      const front = light()
      return (Math.max(front, back) + 0.05) / (Math.min(front, back) + 0.05)
    })).toBeGreaterThanOrEqual(4.5)
  }
})
