import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import type { Page } from '@playwright/test'
import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

const button = (page: Page, name: string) => page.getByRole('button', { name, exact: true })
const enter = async (page: Page) => {
  // Explicit fixture opt-in; choosing a view must not enable participation.
  await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
  await page.locator('.side-footer .gateway-menu').click()
  await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
}
const leave = async (page: Page) => {
  await page.locator('.side-footer .gateway-menu').click()
  await page.getByRole('menuitemradio', { name: 'This Mac', exact: true }).click()
}

// A real fictional photo, not a head mirror. The normal roster owns its loading.
test('All Gateways keeps the owning window photo without adding it to presence or saved links', async ({ hq }, info) => {
  const { page, server, resize, app } = hq
  const studio = new Fixture()
  try {
  const image = await page.evaluate(() => {
    const canvas = document.createElement('canvas')
    canvas.width = canvas.height = 96
    const pen = canvas.getContext('2d')!
    pen.fillStyle = '#13b8a5'
    pen.fillRect(0, 0, 96, 96)
    pen.fillStyle = '#ffffff'
    pen.fillRect(24, 24, 48, 48)
    return canvas.toDataURL()
  })
  const row = server.profiles.find(p => p.name === 'jasper')!
  row.has_avatar = true
  row.ui_meta['hermes-bots'].imageKind = 'photo'
  server.avatars.set('jasper', image)
  await page.reload()
  await jasper(page)
  await expect(page.locator('.chat-title img.face')).toHaveAttribute('src', image)
  await page.locator('#composer').fill('Compare both finishes.')
  await installStudio(app, studio)
  await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
  await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio', stayInPicker: true }), base)
  await enter(page)
  const home = page.getByRole('region', { name: 'This Mac', exact: true })
  const portrait = home.getByRole('button', { name: 'Jasper · This Mac', exact: true }).locator('img.face')
  await expect(portrait).toHaveAttribute('src', image)
  const presence = await page.evaluate(() => window.hq.call('gatewayDirectory', { refresh: false }))
  expect(JSON.stringify(presence)).not.toContain(image)
  expect((await page.evaluate(() => window.hq.call('linkedBots', {}))).sources).toEqual([])
  await page.getByRole('button', {name:'Start chat in a tab',exact:true}).click()
  const picker=page.getByRole('dialog',{name:'New Chat With…',exact:true})
  await expect(picker.getByRole('button',{name:'Jasper · This Mac · @jasper',exact:true}).locator('img.face')).toHaveAttribute('src',image)
  await page.screenshot({path:info.outputPath('photo-picker-light.png')})
  await picker.getByRole('button',{name:'Cancel',exact:true}).click()
  for (const [width, height] of [[1440, 900], [520, 500]]) {
    await resize(width, height)
    for (const colorScheme of ['light', 'dark'] as const) {
      await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
      if (width === 520 && !(await home.isVisible())) await button(page, 'Chat').click()
      await expect(portrait).toBeVisible()
      await page.mouse.move(7, 40)
      await page.screenshot({ path: info.outputPath(`photo-${width}-${colorScheme}.png`), animations: 'disabled' })
    }
  }
  const remoteRow = studio.profiles.find(p => p.name === 'jasper')!
  remoteRow.has_avatar = true
  remoteRow.ui_meta['hermes-bots'].imageKind = 'photo'
  studio.avatars.set('jasper', image)
  const id = (await page.evaluate(() => window.hq.call('gatewayList', undefined))).gateways[0].id
  await page.evaluate(id => window.hq.call('gatewayUse', { id }), id)
  await expect.poll(() => app.windows().length).toBe(2)
  const remote = app.windows().find(p => p !== page)!
  await jasper(remote)
  await expect(remote.locator('.chat-title img.face')).toHaveAttribute('src', image)
  await remote.locator('.side-footer .gateway-menu').click()
  await remote.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
  await expect(remote.locator('#bot-list').getByRole('region', { name: 'Studio', exact: true }).getByRole('button', { name: 'Jasper · Studio', exact: true }).locator('img.face')).toHaveAttribute('src', image)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

for (const saved of [false, true]) test(`All Gateways never writes linked membership (${saved ? 'existing link' : 'no links'})`, async ({ hq }) => {
  const { app, page } = hq
  const studio = new Fixture()
  try {
    await jasper(page)
    await installStudio(app, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio', stayInPicker: true }), base)
    const id = (await page.evaluate(() => window.hq.call('gatewayList', undefined))).gateways.find(a => a.name === 'Studio')!.id
    if (saved) {
      await page.evaluate(() => window.hq.call('linkedBots', { refresh: true }))
      await page.evaluate(id => window.hq.call('linkedBots', { refresh: true, source: id }), id)
      await page.evaluate(id => window.hq.call('linkedBots', { change: { id, profile: 'jasper', enabled: true } }), id)
    }
    const before = (await page.evaluate(() => window.hq.call('linkedBots', {}))).sources
    expect(before.length).toBe(saved ? 1 : 0)
    for (let cycle = 0; cycle < 2; cycle++) {
      await enter(page)
      const away = page.locator('#bot-list').getByRole('region', { name: 'Studio', exact: true })
      await away.getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
      await expect(page.locator('#linked-composer')).toBeEnabled()
      await page.locator('#linked-composer').fill('Only a temporary browse draft.')
      await leave(page)
      await expect(page.getByRole('region', { name: 'Studio Bots', exact: true })).toHaveCount(0)
      expect((await page.evaluate(() => window.hq.call('linkedBots', {}))).sources).toEqual(before)
    }
    await page.reload()
    await jasper(page)
    expect((await page.evaluate(() => window.hq.call('linkedBots', {}))).sources).toEqual(before)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})

// Inspect controls only: never request a real input device in this matrix.
test('voice control matrix distinguishes hidden dictation, remote consent and embedded memo', async ({ hq }, info) => {
  test.setTimeout(180000)
  const { app, page, dir: home } = hq
  const studio = new Fixture()
  const rows: unknown[] = []
  const image = await page.evaluate(() => {
    const c = document.createElement('canvas'); c.width = c.height = 24
    c.getContext('2d')!.fillRect(0, 0, 24, 24)
    return c.toDataURL().split(',')[1]
  })
  const paths = [join(home, 'sample-a.png'), join(home, 'sample-b.png')]
  for (const file of paths) await writeFile(file, Buffer.from(image, 'base64'))
  await app.evaluate(({ dialog }, paths) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: paths }) }, paths)
  const settings = async (p: Page, dictate: boolean, gatewayTranscription: boolean) => {
    await p.evaluate(({ dictate, gatewayTranscription }) => {
      const saved = JSON.parse(localStorage.getItem('hq.settings') || '{}')
      localStorage.setItem('hq.settings', JSON.stringify({ ...saved, gatewayTranscription, toolbar: { ...saved.toolbar, dictate }, last: 'jasper' }))
    }, { dictate, gatewayTranscription })
    await p.reload()
    await jasper(p)
  }
  const inspect = async (p: Page, surface: string, dictate: boolean, consent: boolean, embedded = false) => {
    const draft = p.locator(embedded ? '#linked-composer' : '#composer')
    for (const attachments of [false, true]) {
      if (attachments) {
        if (embedded) await p.locator('.all-gateway-chat').getByRole('button', { name: 'Attach files', exact: true }).click()
        else { await button(p, 'Composer actions').click(); await p.getByRole('menuitem', { name: /^Add files/ }).click() }
        await expect(p.locator('.attachment-tray').last()).toBeVisible()
      }
      for (const text of ['', 'Compare the two samples.']) {
        await draft.fill(text)
        const dictation = await button(p, 'Start voice input').count()
        const talk = await button(p, 'Start voice chat').count()
        const memo = await button(p, 'Record voice memo').count()
        rows.push({ surface, dictate, consent, attachments, text: !!text, dictation, talk, memo })
        expect(dictation).toBe(!embedded && dictate && (surface === 'local' || consent) ? 1 : 0)
        expect(memo).toBe(0)
        if (embedded || (surface === 'remote' && !consent)) expect(talk).toBe(0)
        else expect(talk).toBe(text || attachments ? 0 : 1)
      }
    }
    await p.screenshot({ path: info.outputPath(`${surface}-${dictate}-${consent}-both.png`) })
    if (!embedded && !dictate && (surface === 'local' || consent)) {
      await button(p, 'Composer actions').click()
      await expect(p.getByRole('menuitem', { name: /^Start voice input/ })).toBeVisible()
      await p.keyboard.press('Escape')
    }
    for (const name of ['sample-a.png', 'sample-b.png']) await button(p, 'Remove ' + name).click()
    await draft.fill('')
  }
  try {
    await jasper(page)
    for (const dictate of [true, false]) {
      await settings(page, dictate, true)
      await inspect(page, 'local', dictate, true)
    }
    await installStudio(app, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio' }), base)
    await expect.poll(() => app.windows().length).toBe(2)
    const remote = app.windows().find(w => w !== page)!
    await jasper(remote)
    for (const consent of [false, true]) for (const dictate of [true, false]) {
      await settings(remote, dictate, consent)
      await inspect(remote, 'remote', dictate, consent)
    }
    await enter(page)
    await page.locator('#bot-list').getByRole('region', { name: 'Studio', exact: true }).getByRole('button', { name: 'Jasper · Studio', exact: true }).click()
    await expect(page.locator('#linked-composer')).toBeEnabled()
    await inspect(page, 'embedded', false, true, true)
    expect(hq.server.calls.filter(c => c.method === 'prompt.submit')).toEqual([])
    expect(studio.calls.filter(c => c.method === 'prompt.submit')).toEqual([])
  } finally {
    await writeFile(info.outputPath('voice-matrix.json'), JSON.stringify(rows, null, 2))
    await info.attach('voice-matrix', { body: JSON.stringify(rows, null, 2), contentType: 'application/json' })
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
