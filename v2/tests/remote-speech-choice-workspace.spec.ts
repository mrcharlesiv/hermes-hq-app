import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

const explanation = 'Choose how speech becomes text first.'
test('remote Appearance explains disabled voice buttons and restores saved choices without granting consent', async ({ hq }, info) => {
  const { app, page, dir } = hq
  const studio = new Fixture()
  test.setTimeout(120000)
  const show = async (p: typeof page, tab: string) => {
    await p.getByRole('button', { name: 'Settings', exact: true }).click()
    const settings = p.getByRole('dialog', { name: 'Settings', exact: true })
    await settings.getByRole('navigation').getByRole('button', { name: tab, exact: true }).click()
    return settings
  }
  try {
    await jasper(page)
    const local = await show(page, 'Appearance')
    for (const name of ['Dictation button', 'Voice chat button']) {
      await expect(local.getByRole('switch', { name, exact: true })).toBeEnabled()
      await expect(local.getByRole('switch', { name, exact: true })).toBeChecked()
    }
    await expect(local.getByText(explanation, { exact: true })).toHaveCount(0)
    await page.keyboard.press('Escape')
    await installStudio(app, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find(p => p !== page)!
    await jasper(remote)
    await remote.evaluate(() => {
      Object.defineProperty(navigator.mediaDevices, 'enumerateDevices', { configurable: true, value: async () => [] })
      Object.defineProperty(navigator.mediaDevices, 'getUserMedia', { configurable: true, value: async () => { throw Error('This availability test must not record.') } })
    })
    // Only the speech-model status is fictional. No model install, native
    // recognizer or microphone is launched by this control-availability test.
    await app.evaluate(() => {
      const cp = process.getBuiltinModule('child_process')
      const next = cp.execFile
      cp.execFile = ((bin: string, args: string[], ...rest: any[]) => {
        if (bin === '/usr/bin/xcrun' && args[0] === 'swift' && args.some(v => v.endsWith('LiveWords.swift')) && args.includes('status')) {
          const callback = rest.at(-1)
          queueMicrotask(() => callback(null, '{"type":"installed","language":"en-US"}', ''))
          return {} as any
        }
        return (next as any)(bin, args, ...rest)
      }) as typeof cp.execFile
    })
    const mic = remote.getByRole('button', { name: 'Start voice input', exact: true })
    await expect(mic).toHaveCount(0)
    const settings = await show(remote, 'Appearance')
    for (const title of ['Dictation button', 'Voice chat button']) {
      const control = settings.getByRole('switch', { name: title, exact: true })
      const row = control.locator('..')
      await expect(control).toBeDisabled()
      await expect(control).not.toBeChecked()
      await expect(control).toHaveAccessibleDescription(explanation)
      await expect(row).toContainText(explanation)
      await expect(row.getByRole('button', { name: 'Set up voice input', exact: true })).toBeEnabled()
    }
    await settings.getByRole('switch', { name: 'Dictation button', exact: true }).scrollIntoViewIfNeeded()
    await remote.screenshot({ path: info.outputPath('speech-choice-disabled.png') })
    const remoteWindow = await app.browserWindow(remote)
    await remoteWindow.evaluate(w => w.setSize(520, 500))
    await remote.emulateMedia({ colorScheme: 'dark', reducedMotion: 'reduce' })
    const compactRow = settings.getByRole('switch', { name: 'Voice chat button', exact: true }).locator('..')
    const compactLink = compactRow.getByRole('button', { name: 'Set up voice input', exact: true })
    await compactLink.scrollIntoViewIfNeeded()
    await expect(compactLink).toBeInViewport({ ratio: 1 })
    expect(await compactRow.evaluate(el => el.scrollWidth <= el.clientWidth)).toBe(true)
    await remote.screenshot({ path: info.outputPath('speech-choice-disabled-compact-dark.png') })
    await remoteWindow.evaluate(w => w.setSize(1440, 900))
    await remoteWindow.dispose()
    await remote.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    const link = settings.getByRole('button', { name: 'Set up voice input', exact: true }).first()
    await link.focus()
    await expect(link).toBeFocused()
    await link.press('Enter')
    await expect(settings.locator('.section-title').getByText('Voice input', { exact: true })).toBeVisible()
    const gateway = settings.getByRole('switch', { name: 'Gateway transcription', exact: true })
    const words = settings.getByRole('combobox', { name: 'Live words', exact: true })
    await expect(gateway).not.toBeChecked()
    await expect(words).toHaveValue('clip')
    await expect(words).toBeFocused()
    await words.selectOption('mac')
    await remote.keyboard.press('Escape')
    await expect(mic).toBeVisible()
    const image = await remote.evaluate(() => { const c = document.createElement('canvas'); c.width = c.height = 24; return c.toDataURL().split(',')[1] })
    const paths = [join(dir, 'speech-a.png'), join(dir, 'speech-b.png')]
    for (const file of paths) await writeFile(file, Buffer.from(image, 'base64'))
    await app.evaluate(({ dialog }, paths) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: paths }) }, paths)
    await remote.locator('#composer').fill('Compare both samples.')
    await remote.getByRole('button', { name: 'Composer actions', exact: true }).click()
    await remote.getByRole('menuitem', { name: /^Add files/ }).click()
    await expect(remote.locator('.attachment-tray .file-chip')).toHaveCount(2)
    await expect(mic).toBeVisible()
    await show(remote, 'Appearance')
    for (const title of ['Dictation button', 'Voice chat button']) {
      await expect(settings.getByRole('switch', { name: title, exact: true })).toBeEnabled()
      await expect(settings.getByRole('switch', { name: title, exact: true })).toBeChecked()
    }
    await settings.getByRole('switch', { name: 'Voice chat button', exact: true }).click()
    await settings.getByRole('navigation').getByRole('button', { name: 'Read aloud', exact: true }).click()
    await words.selectOption('clip')
    await settings.getByRole('navigation').getByRole('button', { name: 'Appearance', exact: true }).click()
    for (const title of ['Dictation button', 'Voice chat button']) {
      await expect(settings.getByRole('switch', { name: title, exact: true })).toBeDisabled()
      await expect(settings.getByRole('switch', { name: title, exact: true })).not.toBeChecked()
    }
    await settings.getByRole('navigation').getByRole('button', { name: 'Read aloud', exact: true }).click()
    await gateway.click()
    await settings.getByRole('navigation').getByRole('button', { name: 'Appearance', exact: true }).click()
    await expect(settings.getByRole('switch', { name: 'Dictation button', exact: true })).toBeChecked()
    await expect(settings.getByRole('switch', { name: 'Voice chat button', exact: true })).not.toBeChecked()
    await expect(settings.getByRole('switch', { name: 'Voice chat button', exact: true })).toBeEnabled()
    await remote.keyboard.press('Escape')
    await expect(mic).toBeVisible()
    await expect(remote.locator('#composer')).toHaveValue('Compare both samples.')
    await remote.evaluate(() => window.hq.call('gatewayReadOnly', { enabled: true }))
    await show(remote, 'Appearance')
    await expect(settings.getByText(explanation, { exact: true })).toHaveCount(0)
    for (const title of ['Dictation button', 'Voice chat button']) await expect(settings.getByRole('switch', { name: title, exact: true })).toBeEnabled()
    expect(studio.calls.filter(c => c.method === 'prompt.submit')).toEqual([])
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
