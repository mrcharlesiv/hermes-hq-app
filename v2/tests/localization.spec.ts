import { expect, jasper, test } from './support/fixture'
import { uiText } from '../src/shared/localization'

test.use({ withAgent: true })

for (const [locale, script, settings, appearance, files, search] of [
  ['zh-CN', 'zh-Hans', '设置', '外观', '文件', '搜索设置'],
  ['zh-TW', 'zh-Hant', '設定', '外觀', '檔案', '搜尋設定'],
]) {
  test(`${script} keeps navigation, search, and draft contents independent`, async ({ hq: { page } }) => {
    await page.addInitScript(tag => Object.defineProperty(navigator, 'languages', { value: [tag] }), locale)
    await page.reload()
    await expect(page.locator('html')).toHaveAttribute('lang', script)
    await jasper(page)
    const draft = page.locator('#composer')
    await draft.fill('你好')
    await draft.dispatchEvent('keydown', { key: 'Enter', code: 'Enter', isComposing: true })
    await expect(draft).toHaveValue('你好')
    await draft.fill('Settings')
    const rail = page.locator('.workspace-rail')
    await rail.getByRole('button', { name: '更多', exact: true }).click()
    await expect(page.locator('#workspace-more').getByRole('button', { name: files, exact: true })).toBeVisible()
    await page.keyboard.press('Escape')
    await rail.getByRole('button', { name: files, exact: true }).click()
    await expect(page.getByRole('main', { name: files })).toBeVisible()
    await rail.getByRole('button', { name: '聊天', exact: true }).click()
    await rail.getByRole('button', { name: settings, exact: true }).click()
    const dialog = page.getByRole('dialog', { name: settings })
    const finder = dialog.getByRole('combobox', { name: search })
    await finder.fill('Appearance')
    await expect(dialog.getByRole('option', { name: new RegExp('^' + appearance) }).first()).toBeVisible()
    await finder.fill(appearance)
    await finder.press('Enter')
    await expect(dialog.getByRole('heading', { name: appearance, exact: true })).toBeVisible()
    await page.keyboard.press('Escape')
    if (await dialog.isVisible()) await page.keyboard.press('Escape')
    await expect(dialog).toBeHidden()
    await expect(draft).toHaveValue('Settings')
    const searchName = script === 'zh-Hans' ? '搜索' : '搜尋'
    await page.getByRole('button', { name: searchName, exact: true }).click()
    const palette = page.getByRole('dialog', { name: searchName }).getByRole('combobox')
    await palette.fill(files)
    await palette.press('Enter')
    await expect(page.getByRole('main', { name: files })).toBeVisible()
    // The chat's own menu reads like the Bot's row.
    await rail.getByRole('button', { name: '聊天', exact: true }).click()
    await page.locator('.head-right button[aria-haspopup="menu"]').last().click()
    const items = page.getByRole('menuitem')
    const [watch, unread] = script === 'zh-Hans' ? ['查看浏览器', '将机器人标为未读'] : ['查看瀏覽器', '將機器人標示為未讀']
    await expect(items.filter({ hasText: watch })).toBeVisible()
    await expect(items.filter({ hasText: unread })).toBeVisible()
  })
}

for (const script of ['zh-Hans', 'zh-Hant'] as const) {
  test(script + ' window tab controls translate pinning, overflow and the compact empty state', async ({
    hq: { page, resize },
  }) => {
    test.skip(process.platform === 'linux', 'Window tabs belong to the Mac and Windows apps')
    await page.addInitScript(tag => Object.defineProperty(navigator, 'languages', { value: [tag] }), script)
    await page.reload()
    await jasper(page)
    const label = (key: string) => {
      const text = uiText(key, script)
      expect(text).not.toEqual(key)
      return text
    }
    const tab = page.locator('.window-tabs').getByRole('tab', { name: 'Jasper', exact: true })
    await tab.click({ button: 'right' })
    await page.getByRole('menuitem', { name: label('Pin tab'), exact: true }).click()
    await expect(tab).toHaveAccessibleDescription(new RegExp(label('Pinned')))
    await tab.press('Shift+F10')
    await page.getByRole('menuitem', { name: label('Unpin tab'), exact: true }).press('Enter')
    await expect(tab).not.toHaveAccessibleDescription(new RegExp(label('Pinned')))
    for (const bot of ['Atlas', 'Tulip', 'Orbit', 'Cove']) {
      await page.locator('.sidebar').getByTitle(bot, { exact: true }).click()
      await expect(page.locator('.window-tabs [aria-selected=true]')).toHaveAccessibleName(bot)
    }
    await resize(520, 500)
    const overflow = page.getByRole('button', { name: label('All open tabs'), exact: true })
    await expect(overflow).toHaveText(/^\+\d+$/)
    const count = (await overflow.innerText()).slice(1)
    await expect(overflow).toHaveAccessibleDescription(label('%@ more tabs').replace('%@', count))
    await expect(overflow).toHaveAttribute('title', label('All open tabs · %@ more').replace('%@', count))
    await overflow.click()
    await page.getByRole('menuitem', { name: label('Close all tabs'), exact: true }).click()
    await expect(page.getByRole('button', { name: label('Show Bots'), exact: true })).toBeVisible()
  })
}

for (const script of ['en', 'zh-Hans', 'zh-Hant'] as const) {
  test(script + ' unsupported links use platform-neutral wording and supported links still open', async ({
    hq: { app, page },
  }) => {
    test.skip(process.platform === 'linux', 'External link delivery requires Windows or macOS')
    await page.addInitScript(tag => Object.defineProperty(navigator, 'languages', { value: [tag] }), script)
    await page.reload()
    await jasper(page)
    const follow = (url: string) => app.evaluate(({ app }, value) => {
      if (process.platform === 'win32') app.emit('second-instance', {} as Electron.Event, ['HQ.exe', value], '', {})
      else app.emit('open-url', { preventDefault() {} } as Electron.Event, value)
    }, url)
    const key = 'This feature isn’t available here yet.'
    const message = uiText(key, script)
    if (script !== 'en') expect(message).not.toBe(key)
    expect(message).not.toContain('Mac')
    await follow('hermes://something-new/later')
    await expect(page.locator('.toast')).toHaveText(message)
    await follow('hermes://quick-actions')
    await expect(page.getByRole('main', { name: uiText('Favorites', script) })).toBeVisible()
  })
}

test.describe('Chinese first launch', () => {
  test.use({ gatewayOffline: true, withWorkspace: true })
  for (const [locale, title, choice, address] of [
    ['zh-CN', '欢迎使用 HQ', '我有连接地址', '网关地址'],
    ['zh-TW', '歡迎使用 HQ', '我有連線位址', '閘道位址'],
  ]) {
    test(locale + ' fits a compact window and focuses the address field', async ({ hq: { page, resize } }) => {
      await resize(520, 500)
      await page.addInitScript(tag => Object.defineProperty(navigator, 'languages', { value: [tag] }), locale)
      await page.reload()
      await expect(page.getByRole('heading', { name: title })).toBeVisible()
      expect(await page.locator('.welcome-scroll').evaluate(el => el.scrollWidth <= el.clientWidth)).toBe(true)
      await page.getByRole('button', { name: new RegExp('^' + choice) }).press('Enter')
      await expect(page.getByLabel(address)).toBeFocused()
    })
  }
})
