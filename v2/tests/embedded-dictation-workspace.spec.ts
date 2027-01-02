import { once } from 'node:events'
import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { WebSocketServer } from 'ws'
import type { Page } from '@playwright/test'
import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'
import { fakeInput } from './support/fake-input'
import { microphoneAppearance } from './support/microphone-appearance'

async function choose(page: Page, choice: 'off' | 'mac' | 'gateway') {
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  const settings = page.getByRole('dialog', { name: 'Settings', exact: true })
  await settings.getByRole('navigation').getByRole('button', { name: /^(Read aloud|Voice & microphone)$/ }).click()
  const gateway = settings.getByRole('switch', { name: 'Gateway transcription', exact: true })
  const wanted = choice === 'gateway'
  if ((await gateway.isChecked()) !== wanted) await gateway.click()
  await settings.getByRole('combobox', { name: 'Live words', exact: true }).selectOption(choice === 'mac' ? 'mac' : 'clip')
  await page.keyboard.press('Escape')
}

test('embedded dictation uses owner choice, routes audio, appends, revokes and keeps duplicate-name drafts isolated', async ({ hq }, info) => {
  test.setTimeout(180000)
  const { app, page, server, resize, dir } = hq
  const studio = new Fixture()
  const speech = new WebSocketServer({ host: '127.0.0.1', port: 0 })
  await once(speech, 'listening')
  const address = speech.address()
  if (!address || typeof address === 'string') throw Error('Missing fixture socket')
  const requests: string[] = [], frames: number[] = []
  speech.on('connection', (socket, request) => {
    requests.push(request.url || '')
    socket.on('message', (data, binary) => {
      if (binary) { frames.push(Buffer.isBuffer(data) ? data.length : 0); socket.send('{"type":"partial","text":"Gateway words"}') }
      else if (JSON.parse(String(data)).eos) socket.send('{"type":"final","transcript":"Gateway words."}')
    })
  })
  try {
    await jasper(page)
    await installStudio(app, studio)
    await app.evaluate(({ dialog }, port) => {
      const state = globalThis as any
      state.liveConfirmations = []
      // Match the ordinary dictation fixture: accept only fictional activity
      // switches/close, without ever presenting a native prompt on the Mac.
      dialog.showMessageBoxSync = ((...args: any[]) => {
        const message = args.at(-1)?.message
        if (typeof message !== 'string' || !message.startsWith('End live activity')) throw Error('Unexpected fixture confirmation')
        state.liveConfirmations.push(message)
        return 1
      }) as typeof dialog.showMessageBoxSync
      state.studioAttempts = 1
      state.speechDestinations = []
      state.nativeSpeechFrames = 0
      state.batchAudio = []
      const originalFetch = globalThis.fetch
      globalThis.fetch = async (input, init) => {
        const url = new URL(input instanceof Request ? input.url : input)
        if (url.pathname === '/api/audio/transcribe') {
          state.batchAudio.push(url.origin)
          throw Error('Embedded dictation used an ambient batch fallback')
        }
        return originalFetch(input, init)
      }
      const https = process.getBuiltinModule('https'), http = process.getBuiltinModule('http')
      const originalRequest = https.request, originalHttp = http.request
      http.request = ((options: any, ...args: any[]) => {
        if (String(options.path).startsWith('/api/audio/transcribe-stream?')) {
          state.speechDestinations.push({ hostname: options.hostname || options.host, path: options.path })
          throw Error('Audio reached the foreground connection')
        }
        return (originalHttp as any)(options, ...args)
      }) as any
      https.request = ((options: any, ...args: any[]) => {
        if (String(options.path).startsWith('/api/audio/transcribe-stream?')) {
          const hostname = options.hostname || options.host
          state.speechDestinations.push({ hostname, path: options.path })
          if (hostname !== 'studio.example.invalid') throw Error('Wrong audio owner')
          return (originalHttp as any)({ ...options, protocol: 'http:', hostname: '127.0.0.1', host: '127.0.0.1', port,
            createConnection: undefined, agent: false }, ...args)
        }
        return (originalRequest as any)(options, ...args)
      }) as any
      const cp = process.getBuiltinModule('child_process')
      const { PassThrough } = process.getBuiltinModule('stream')
      const { EventEmitter } = process.getBuiltinModule('events')
      const originalSpawn = cp.spawn, originalExec = cp.execFile
      cp.execFile = ((bin: string, args: string[], ...rest: any[]) => {
        if (Array.isArray(args) && args.some(v => String(v).endsWith('LiveWords.swift'))) {
          if (!args.includes('status')) throw Error('No speech model installation allowed')
          queueMicrotask(() => rest.at(-1)(null, '{"type":"installed","language":"en-US"}', ''))
          return {} as any
        }
        return (originalExec as any)(bin, args, ...rest)
      }) as any
      cp.spawn = ((...args: any[]) => {
        if (!Array.isArray(args[1]) || !args[1].some((v: any) => String(v).endsWith('LiveWords.swift'))) return (originalSpawn as any)(...args)
        if (!args[1].includes('listen')) throw Error('Unexpected native speech operation')
        const stdin = new PassThrough(), stdout = new PassThrough()
        const child = Object.assign(new EventEmitter(), { stdin, stdout, exitCode: null,
          kill() { stdin.destroy(); stdout.destroy(); child.emit('close') } })
        stdin.on('data', () => { state.nativeSpeechFrames++; stdout.write('{"type":"partial","text":"Mac words"}\n') })
        stdin.on('end', () => stdout.end('{"type":"final","transcript":"Mac words."}\n'))
        return child
      }) as any
    }, address.port)
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    let remote = app.windows().find(w => w !== page)!
    await jasper(remote)
    // First-time setup must also work with the owning window closed. It may
    // open that owner, but must not return data through the retired lease.
    const initialOwnerWindow = await app.browserWindow(remote)
    await initialOwnerWindow.evaluate(window => window.close())
    await initialOwnerWindow.dispose()
    await expect.poll(() => app.windows().length).toBe(1)
    await choose(page, 'gateway')
    await page.locator('#composer').fill('Home draft')
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    const away = page.locator('#bot-list').getByRole('region', { name: 'Studio', exact: true })
    const home = page.locator('#bot-list').getByRole('region', { name: 'This Mac', exact: true })
    await away.getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    const draft = page.locator('#linked-composer')
    const mic = page.locator('.all-gateway-chat').getByRole('button', { name: 'Start voice input', exact: true })
    await expect(draft).toBeEnabled()
    await expect(mic).toHaveCount(0)
    const setup = page.getByRole('button', { name: 'Set up voice input', exact: true })
    await expect(page.getByText('Choose how speech becomes text first.', { exact: true })).toBeVisible()
    await expect(setup).toHaveAccessibleDescription('Choose how speech becomes text first.')
    await setup.focus(); await expect(setup).toBeFocused()
    await page.screenshot({ path: info.outputPath('embedded-dictation-off.png') })
    await setup.press('Enter')
    await expect.poll(() => app.windows().length).toBe(2)
    remote = app.windows().find(w => w !== page)!
    await expect(remote.getByRole('dialog', { name: 'Settings', exact: true })).toBeVisible()
    await expect(page.getByText('This gateway changed. Refresh and try again.', { exact: true })).toHaveCount(0)
    await expect(page.getByRole('dialog', { name: 'Settings', exact: true })).toHaveCount(0)
    await expect(remote.getByRole('combobox', { name: 'Live words', exact: true })).toBeFocused()
    await remote.keyboard.press('Escape')
    await choose(remote, 'mac')
    // Opening the owner replaces its connection incarnation. Reopen the live
    // offered row rather than silently promoting the old lease.
    await home.getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
    await away.getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    await remote.getByRole('button', { name: 'Settings', exact: true }).click()
    const ownerSettings = remote.getByRole('dialog', { name: 'Settings', exact: true })
    await ownerSettings.getByRole('navigation').getByRole('button', { name: 'Appearance', exact: true }).click()
    await ownerSettings.getByRole('switch', { name: 'Dictation button', exact: true }).click()
    await remote.keyboard.press('Escape')
    await expect(mic).toBeEnabled()
    await fakeInput(page)
    await draft.fill('Owner draft')
    const image = await page.evaluate(() => { const canvas = document.createElement('canvas'); canvas.width = canvas.height = 24; return canvas.toDataURL().split(',')[1] })
    const paths = [join(dir, 'sample-a.png'), join(dir, 'sample-b.png')]
    for (const path of paths) await writeFile(path, Buffer.from(image, 'base64'))
    await app.evaluate(({ dialog }, paths) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: paths }) }, paths)
    await page.locator('.all-gateway-chat').getByRole('button', { name: 'Attach files', exact: true }).click()
    await expect(page.locator('.all-gateway-chat .file-chip')).toHaveCount(2)
    await expect(mic).toBeEnabled()
    await mic.focus(); await expect(mic).toBeFocused(); await mic.press('Enter')
    await expect(page.locator('html')).toHaveAttribute('data-live', '1')
    await expect.poll(() => app.evaluate(() => (globalThis as any).nativeSpeechFrames)).toBeGreaterThan(0)
    await page.screenshot({ path: info.outputPath('embedded-dictation-mac-recording.png') })
    await page.getByRole('button', { name: 'Finish recording', exact: true }).click()
    await expect(draft).toHaveValue('Owner draft Mac words.')
    await expect(page.locator('.all-gateway-chat .file-chip')).toHaveCount(2)
    await expect(page.locator('html')).toHaveAttribute('data-live', '0')
    expect(requests).toEqual([])
    expect(await app.evaluate(() => (globalThis as any).speechDestinations)).toEqual([])
    // Memo mode and a hidden toolbar both start dictation from the + menu on
    // its first opening. Changing either preference does not hide a live take.
    for (const [memoMode, toolbar] of [[true, true], [false, false]]) {
      await microphoneAppearance(app, page, memoMode, toolbar)
      await page.locator('.all-gateway-chat').getByRole('button', { name: 'Composer actions', exact: true }).click()
      await page.getByRole('menuitem', { name: 'Start voice input', exact: true }).click()
      await expect(page.getByRole('button', { name: 'Finish recording', exact: true })).toBeVisible()
      await microphoneAppearance(app, page, !memoMode, !toolbar)
      await expect(page.getByRole('button', { name: 'Finish recording', exact: true })).toBeVisible()
      await expect(page.getByRole('button', { name: 'Discard recording', exact: true })).toBeVisible()
      await page.getByRole('button', { name: 'Discard recording', exact: true }).click()
      await expect(draft).toHaveValue('Owner draft Mac words.')
    }
    await microphoneAppearance(app, page, false, true)
    const beforeSwitch = await app.evaluate(() => (globalThis as any).nativeSpeechFrames)
    await mic.click()
    await expect(page.locator('html')).toHaveAttribute('data-live', '1')
    await expect.poll(() => app.evaluate(() => (globalThis as any).nativeSpeechFrames)).toBeGreaterThan(beforeSwitch)
    await home.getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
    await expect(page.locator('#composer')).toHaveValue('Home draft')
    await expect(page.locator('html')).toHaveAttribute('data-live', '0')
    await away.getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    await expect(draft).toHaveValue('Owner draft Mac words.')
    // Leaving All Gateways is a gateway-view switch, not permission to move
    // a take into the foreground gateway's draft.
    await mic.click()
    await expect(page.locator('html')).toHaveAttribute('data-live', '1')
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'This Mac', exact: true }).click()
    await expect(page.locator('html')).toHaveAttribute('data-live', '0')
    await expect(page.locator('#composer')).toHaveValue('Home draft')
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    await away.getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    await expect(draft).toHaveValue('Owner draft Mac words.')
    const beforeGatewaySwitch = await app.evaluate(() => (globalThis as any).nativeSpeechFrames)
    await mic.click()
    await expect.poll(() => app.evaluate(() => (globalThis as any).nativeSpeechFrames)).toBeGreaterThan(beforeGatewaySwitch)
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'Studio', exact: true }).click()
    await expect(page.locator('html')).toHaveAttribute('data-live', '0')
    await expect(draft).toHaveValue('Owner draft Mac words.')
    await expect(remote.locator('#composer')).toHaveValue('')
    expect(await app.evaluate(() => (globalThis as any).liveConfirmations)).toContain('End live activity and switch gateways?')
    const beforeRevocation = await app.evaluate(() => (globalThis as any).nativeSpeechFrames)
    await mic.click()
    await expect(page.locator('html')).toHaveAttribute('data-live', '1')
    await expect.poll(() => app.evaluate(() => (globalThis as any).nativeSpeechFrames)).toBeGreaterThan(beforeRevocation)
    await choose(remote, 'off')
    await expect(page.locator('html')).toHaveAttribute('data-live', '0')
    await expect(mic).toHaveCount(0)
    await expect(draft).toHaveValue('Owner draft Mac words.')
    await choose(remote, 'gateway')
    await expect(mic).toBeEnabled()
    // Opposite host choice cannot reroute the owner's gateway audio to Mac.
    await choose(page, 'mac')
    await expect(mic).toBeEnabled()
    await mic.click()
    await expect.poll(() => frames.length).toBeGreaterThan(0)
    await page.getByRole('button', { name: 'Finish recording', exact: true }).click()
    await expect(draft).toHaveValue('Owner draft Mac words. Gateway words.')
    expect(requests).toHaveLength(1)
    expect(requests[0]).toContain('/api/audio/transcribe-stream?profile=jasper&purpose=dictation&ticket=')
    expect(await app.evaluate(() => (globalThis as any).speechDestinations.map((x: any) => x.hostname))).toEqual(['studio.example.invalid'])
    for (const colorScheme of ['light', 'dark'] as const) {
      await resize(1440, 900)
      await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
      await expect(mic).toBeInViewport({ ratio: 1 })
      await page.screenshot({ path: info.outputPath('embedded-dictation-' + colorScheme + '.png') })
      await resize(520, 500)
      await expect(mic).toBeInViewport({ ratio: 1 })
      await mic.focus(); await expect(mic).toBeFocused()
      await page.screenshot({ path: info.outputPath('embedded-dictation-compact-' + colorScheme + '.png') })
    }
    await resize(1440, 900)
    // The narrow saved answer also works after the owner's window closes;
    // reopening its Bot must not create even a hidden gateway window.
    await home.getByRole('button', { name: 'Jasper · This Mac', exact: true }).click()
    const ownerWindow = await app.browserWindow(remote)
    await ownerWindow.evaluate(window => window.close())
    await ownerWindow.dispose()
    await expect.poll(() => app.windows().length).toBe(1)
    await away.getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    await expect(draft).toHaveValue('Owner draft Mac words. Gateway words.')
    await expect(mic).toBeEnabled()
    expect(app.windows()).toHaveLength(1)
    // Host toolbar choice hides the button, not owner permission or draft.
    await page.getByRole('button', { name: 'Settings', exact: true }).click()
    const settings = page.getByRole('dialog', { name: 'Settings', exact: true })
    await settings.getByRole('navigation').getByRole('button', { name: 'Appearance', exact: true }).click()
    await settings.getByRole('switch', { name: 'Dictation button', exact: true }).click()
    await page.keyboard.press('Escape')
    await expect(mic).toHaveCount(0)
    const beforeDisconnect = frames.length
    await page.locator('.all-gateway-chat').getByRole('button', { name: 'Composer actions', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Start voice input', exact: true }).click()
    await expect(page.locator('html')).toHaveAttribute('data-live', '1')
    await expect.poll(() => frames.length).toBeGreaterThan(beforeDisconnect)
    studio.offline = true
    for (const socket of studio.gateway.clients) socket.terminate()
    await expect(page.locator('html')).toHaveAttribute('data-live', '0')
    await expect(page.locator('.all-gateway-chat .message')).toHaveCount(0)
    expect(await app.evaluate(() => (globalThis as any).batchAudio)).toEqual([])
    expect(server.calls.filter(c => c.method === 'prompt.submit')).toEqual([])
    expect(studio.calls.filter(c => c.method === 'prompt.submit')).toEqual([])
    const quiet = await app.evaluate(({ BrowserWindow }) => ({ loaded: process.env.Q_ELECTRON_QUIET_LOADED,
      windows: BrowserWindow.getAllWindows().map(w => ({ opacity: w.getOpacity(), focusable: w.isFocusable(), focused: w.isFocused() })) }))
    if (quiet.loaded) for (const window of quiet.windows) { expect(window.opacity).toBe(0); expect(window.focusable).toBe(false); expect(window.focused).toBe(false) }
  } finally {
    for (const socket of speech.clients) socket.terminate()
    speech.close()
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
