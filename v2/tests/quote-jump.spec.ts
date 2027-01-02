import {test, expect, jasper, Fixture} from './support/fixture'
import {base, installStudio} from './support/studio'
import {mkdir, writeFile} from 'node:fs/promises'
import {join} from 'node:path'
import {quoteSubmission} from '../src/shared/quoteProvenance'
import {quoteCandidates} from '../src/shared/selectionQuotes'
import type {CDPSession, Page} from '@playwright/test'

const evidence = process.env.HQ_QUOTE_JUMP_EVIDENCE
test.use({visualReferences: true})

const long = '**Kiln review**\n\n' + Array.from({length: 8}, (_, i) =>
  `${i + 1}. Compare sample ${'ABCDEFGH'[i]} under daylight and note the finish before the review.`).join('\n')
const id = (n: number) => '00000000-0000-4000-8000-' + String(n).padStart(12, '0')
const said = (row_id: number, role: string, text: string) => ({row_id, role, text, content: text, timestamp: Date.now() / 1000 + row_id})
const elsewhere = (row_id: number, text: string) => ({...said(row_id, 'user', text),
  display_metadata: {submission_id: quoteSubmission(id(row_id), text, quoteCandidates(text))}})
const filler = (from: number, count: number) => Array.from({length: count}, (_, i) =>
  said(from + i, i % 2 ? 'assistant' : 'user', 'Filler note ' + (from + i) + ' about the shelves.'))

const mine = (page: Page, words: string) => page.locator('.chat .message.user').filter({hasText: words}).last()
const main = (page: Page, words: string) => mine(page, words).locator('.compact-quote-main')
const marked = (page: Page) => page.evaluate(() => {
  const highlights = (CSS as unknown as {highlights: Map<string, Set<Range>>}).highlights
  const range = highlights.get('hq-quote-target') && Array.from(highlights.get('hq-quote-target')!)[0]
  const node = range ? range.startContainer.parentElement! : document.querySelector('[data-quote-target]')
  return node ? {passage: range ? range.toString() : undefined,
    message: node.closest('[data-mid]')?.textContent ?? ''} : undefined
})
async function landed(page: Page, words: string) {
  await expect.poll(async () => (await marked(page))?.message ?? '').toContain(words)
  await expect(page.locator('.chat .transcript [data-mid]').filter({hasText: words}).first()).toBeInViewport()
}
const bottom = (page: Page) => page.getByRole('button', {name: 'Scroll to bottom', exact: true})
const settled = (page: Page) => expect(page.getByRole('button', {name: 'Stop reply', exact: true})).toHaveCount(0)
async function reply(page: Page, words: string, answer: string) {
  const original = page.locator('.chat .message .bubble').filter({hasText: words}).first()
  await original.scrollIntoViewIfNeeded()
  await original.click({button: 'right', position: {x: 6, y: 6}})
  await page.getByRole('menuitem', {name: /^(Reply|Quote reply)$/}).first().click()
  await expect(page.locator('.quote-preview')).toBeVisible()
  await expect(page.locator('.quote-preview .compact-quote-main')).not.toHaveAccessibleName('Go to quoted message')
  await page.locator('#composer').fill(answer)
  await page.locator('#composer').press('Enter')
  await expect(mine(page, answer)).toBeVisible()
  await settled(page)
}
async function shot(page: Page, camera: CDPSession | undefined, name: string) {
  if (!evidence || !camera) return
  await mkdir(evidence, {recursive: true})
  if (await page.locator('.toast').isVisible()) await page.locator('.toast').click()
  await page.mouse.move(60, 70)
  // Playwright's own capture stays at 1x in Electron; ask Chromium directly.
  const {data} = await camera.send('Page.captureScreenshot', {format: 'png'})
  await writeFile(join(evidence, name + '.png'), Buffer.from(data, 'base64'))
}

test('a whole message and a fragment jump, mark, survive a reload and return', async ({hq: {page, server, resize}}) => {
  await resize(1100, 760)
  const camera = evidence ? await page.context().newCDPSession(page) : undefined
  await camera?.send('Emulation.setDeviceMetricsOverride', {width: 1100, height: 760, deviceScaleFactor: 2, mobile: false})
  const complete = server.complete.bind(server)
  server.complete = (profile, _text, sid) => complete(profile, 'Understood.', sid)
  const rows = server.threads.get('jasper-main')!
  rows.push(said(100, 'assistant', long), said(101, 'user', 'Short note: bring the white card.'), ...filler(102, 30))
  await jasper(page).catch(() => {})
  await page.getByRole('button', {name: 'Close details', exact: true}).click()
  await reply(page, 'Kiln review', 'Use the third sample.')
  await reply(page, 'bring the white card', 'Will do.')
  // Only something hidden gets the expand control.
  await expect(mine(page, 'Use the third sample.').getByRole('button', {name: 'Expand quote'})).toHaveCount(1)
  await expect(mine(page, 'Will do.').getByRole('button', {name: 'Expand quote'})).toHaveCount(0)
  await expect(main(page, 'Will do.')).toHaveAccessibleName('Go to quoted message')
  await expect(main(page, 'Will do.')).toHaveAccessibleDescription('Short note: bring the white card.')

  // A fragment through the selection bar.
  const item = page.locator('.chat .assistant li').filter({hasText: 'sample F'}).first()
  await item.scrollIntoViewIfNeeded()
  await item.evaluate(node => {
    node.closest<HTMLElement>('.bubble')!.focus({preventScroll: true})
    const range = document.createRange()
    range.selectNodeContents(node)
    getSelection()!.removeAllRanges(); getSelection()!.addRange(range)
    document.dispatchEvent(new Event('selectionchange'))
  })
  const field = page.getByRole('textbox', {name: 'Reply to this', exact: true})
  await field.fill('This finish.'); await field.press('Enter')
  await expect(mine(page, 'This finish.')).toBeVisible()
  await settled(page)

  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({colorScheme: scheme, reducedMotion: 'reduce'})
    if (await bottom(page).isVisible()) await bottom(page).click()
    await expect(mine(page, 'This finish.')).toBeInViewport()
    await shot(page, camera, 'before-click-' + scheme)
    await main(page, 'This finish.').click()
    await landed(page, 'Kiln review')
    expect((await marked(page))!.passage).toBe('Compare sample F under daylight and note the finish before the review.')
    await shot(page, camera, 'after-jump-fragment-' + scheme)
    await expect(bottom(page)).toBeVisible()
    await bottom(page).click()
    await expect(mine(page, 'This finish.')).toBeInViewport()
    // Keyboard, and a whole message.
    await main(page, 'Will do.').focus()
    await page.keyboard.press('Enter')
    await landed(page, 'bring the white card')
    expect((await marked(page))!.passage).toBeUndefined()
    await shot(page, camera, 'after-jump-whole-' + scheme)
    await expect.poll(() => marked(page)).toBeUndefined()
  }
  // Expanding stays on its own button and does not jump.
  if (await bottom(page).isVisible()) await bottom(page).click()
  const quote = mine(page, 'Use the third sample.').locator('.compact-quote')
  await quote.getByRole('button', {name: 'Expand quote'}).click()
  await expect(quote).toHaveAttribute('data-expanded', 'true')
  expect(await marked(page)).toBeUndefined()
  await quote.getByRole('button', {name: 'Collapse quote'}).click()
  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({colorScheme: scheme, reducedMotion: 'reduce'})
    await quote.scrollIntoViewIfNeeded()
    await shot(page, camera, 'long-quote-expand-button-' + scheme)
  }
  // The source is remembered across a restart of the window.
  await page.reload()
  await main(page, 'This finish.').click()
  await landed(page, 'Kiln review')
  expect((await marked(page))!.passage).toContain('sample F')
  // Selecting words of a quote is not a click.
  await expect.poll(() => marked(page)).toBeUndefined()
  await bottom(page).click()
  const words = mine(page, 'Will do.').locator('.compact-quote-text')
  await words.evaluate(node => {
    const range = document.createRange()
    range.selectNodeContents(node)
    getSelection()!.removeAllRanges(); getSelection()!.addRange(range)
    ;(node.closest('button') as HTMLButtonElement).click()
  })
  expect(await marked(page)).toBeUndefined()
})

test('the saved source beats a nearer repeat; a quote from elsewhere takes the nearest', async ({hq: {page, server}}) => {
  const rows = server.threads.get('jasper-main')!
  const repeat = 'The same repeated sentence about linen.'
  rows.push(said(100, 'assistant', 'First copy. ' + repeat), said(101, 'assistant', repeat), ...filler(102, 20),
    said(130, 'assistant', repeat), ...filler(131, 12), elsewhere(150, '> ' + repeat + '\n\nFrom my other Mac.'),
    elsewhere(151, '> First copy.\n\n> Filler note 105 about the shelves.\n\nTwo quotes.'))
  await jasper(page).catch(() => {})
  const before = await page.locator('.chat [data-mid="row:130"]').count()
  expect(before).toBe(1)
  await main(page, 'From my other Mac.').click()
  await expect(page.locator('.chat [data-mid="row:130"][data-quote-target]')).toHaveCount(1)
  // Each of several quotes has its own source.
  const two = mine(page, 'Two quotes.').locator('.compact-quote-main')
  await expect(two).toHaveCount(2)
  if (await bottom(page).isVisible()) await bottom(page).click()
  await two.nth(0).click()
  await expect.poll(async () => (await marked(page))?.message ?? '').toContain('First copy.')
  await bottom(page).click()
  await two.nth(1).click()
  await expect.poll(async () => (await marked(page))?.message ?? '').toContain('Filler note 105')
  // Now quote the older of two identical messages here, so its place is saved.
  const complete = server.complete.bind(server)
  server.complete = (profile, _text, sid) => complete(profile, 'Understood.', sid)
  const older = page.locator('.chat [data-mid="row:101"] .bubble')
  await older.scrollIntoViewIfNeeded()
  await older.click({button: 'right', position: {x: 6, y: 6}})
  await page.getByRole('menuitem', {name: /^(Reply|Quote reply)$/}).first().click()
  await page.locator('#composer').fill('The older one.')
  await page.locator('#composer').press('Enter')
  await settled(page)
  await main(page, 'The older one.').click()
  await expect(page.locator('.chat [data-mid="row:101"][data-quote-target]')).toHaveCount(1)
})

test('older pages load on demand, scrolling cancels and a missing source is named', async ({hq: {page, server}}) => {
  const rows = server.threads.get('jasper-main')!
  rows.splice(0, rows.length, said(1, 'assistant', 'The very first fictional remark.'), ...filler(2, 420),
    elsewhere(500, '> The very first fictional remark.\n\nFar back.'),
    elsewhere(501, '> Words nobody ever wrote here.\n\nNowhere.'))
  const answer = server.answer.bind(server)
  let hold = false
  const held: (() => void)[] = []
  server.answer = (profile, method, params) => {
    const result = answer(profile, method, params)
    if (hold && method === 'session.transcript' && params.cursor) return new Promise(resolve => held.push(() => resolve(result)))
    return result
  }
  await jasper(page).catch(() => {})
  await expect(mine(page, 'Far back.')).toBeVisible()
  await expect(page.locator('.chat').getByText('The very first fictional remark.', {exact: true})).toHaveCount(1)
  hold = true
  await main(page, 'Far back.').click()
  const status = mine(page, 'Far back.').locator('.compact-quote-status')
  await expect(status).toHaveText('Looking for the quoted message…')
  await page.locator('.chat .transcript').hover()
  await page.mouse.wheel(0, -40)
  await expect(status).toHaveText('')
  hold = false
  held.splice(0).forEach(release => release())
  await page.waitForTimeout(300)
  expect(await marked(page)).toBeUndefined()
  if (await bottom(page).isVisible()) await bottom(page).click()
  await main(page, 'Far back.').click()
  await landed(page, 'The very first fictional remark.')
  await bottom(page).click()
  await main(page, 'Nowhere.').click()
  await expect(mine(page, 'Nowhere.').locator('.compact-quote-status')).toHaveText('Can’t find the quoted message.')
})

test('a folded source opens and a streaming reply does not pull the view back', async ({hq: {page, server}}) => {
  const rows = server.threads.get('jasper-main')!
  const inbound = 'Message from 🤖 Nova (@nova): The fictional garden check passed.'
  rows.splice(0, rows.length, said(1, 'user', 'Please review the fictional garden.'),
    {...said(2, 'user', inbound), display_kind: 'internal_notification'} as ReturnType<typeof said>,
    said(3, 'assistant', 'Nova, the hidden watering schedule is ready. ' + 'It is confirmed. '.repeat(20)),
    said(4, 'assistant', 'Your garden report is ready.'), ...filler(5, 24),
    elsewhere(40, '> the hidden watering schedule is ready.\n\nAbout that.'))
  await jasper(page).catch(() => {})
  const group = page.locator('.chat .activity-group')
  await expect(group).not.toHaveAttribute('open')
  const sid = 'jasper-main'
  await page.locator('#composer').fill('hold the proof')
  await page.locator('#composer').press('Enter')
  await expect(page.getByRole('button', {name: 'Stop reply', exact: true})).toBeVisible()
  await main(page, 'About that.').click()
  await expect.poll(async () => (await marked(page))?.passage ?? '').toBe('the hidden watering schedule is ready.')
  await expect(group).toHaveAttribute('open', '')
  const at = await page.locator('.chat .transcript').evaluate(node => node.scrollTop)
  server.send('jasper', sid, 'message.delta', {text: 'More words arrive. '.repeat(80), segment: 1, offset: 9})
  server.complete('jasper', 'Received ' + 'More words arrive. '.repeat(80), sid)
  await settled(page)
  expect(Math.abs(await page.locator('.chat .transcript').evaluate(node => node.scrollTop) - at)).toBeLessThan(3)
})

test('a quote in a thread of a main message goes to it in the chat', async ({hq: {page, server}}) => {
  server.threads.get('jasper-main')!.push(said(100, 'assistant', 'The brass hinge goes on the left.'), ...filler(101, 6),
    said(110, 'assistant', 'Shall we go on?'))
  await jasper(page).catch(() => {})
  await page.locator('.chat .assistant .bubble').last().click({button: 'right'})
  await page.getByRole('menuitem', {name: 'Reply in a thread'}).click()
  const field = page.getByRole('textbox', {name: 'Reply in thread'})
  await field.fill('> The brass hinge goes on the left.\n\nAgreed here.')
  await field.press('Enter')
  const pane = page.getByRole('complementary', {name: 'Reply thread'})
  await expect(pane.locator('.message.assistant')).toHaveCount(1)
  // A quote made on another device, saved in the thread's own history.
  const fork = server.calls.find(call => call.method === 'prompt.submit')!.params.session_id as string
  server.threads.get(fork)!.push(elsewhere(900, '> The brass hinge goes on the left.\n\nAgreed here.'))
  await page.reload()
  await page.getByRole('button', {name: /repl(y|ies)/i}).last().click()
  await pane.locator('.compact-quote-main').click()
  await expect.poll(async () => (await marked(page))?.message ?? '').toContain('The brass hinge goes on the left.')
  await expect(page.locator('.chat .transcript [data-mid]').filter({hasText: 'The brass hinge'}).first()).toBeInViewport()
})

test('a linked same-named Bot jumps only within its own gateway', async ({hq: {app, page, server}}) => {
  const studio = new Fixture()
  try {
    server.threads.get('jasper-main')!.push(said(100, 'assistant', 'A shared phrase about linen, host copy.'))
    const source = studio.threads.get('jasper-main')!
    source.splice(0, source.length, said(1, 'assistant', 'The early studio remark.'),
      said(2, 'assistant', 'A shared phrase about linen, studio copy.'), ...filler(3, 130),
      elsewhere(200, '> A shared phrase about linen\n\nWhich linen.'),
      elsewhere(201, '> The early studio remark.\n\nEarly one.'),
      said(202, 'assistant', 'Twin remark about hinges.'), said(203, 'assistant', 'Twin remark about hinges.'), ...filler(204, 6))
    await installStudio(app, studio)
    await app.evaluate(() => {(globalThis as typeof globalThis & {studioAttempts: number}).studioAttempts = 1})
    await page.locator('.bot-button[data-profile="jasper"]').click()
    await page.evaluate(address => window.hq.call('gatewayAdd', {address, name: 'Studio'}), base)
    await expect.poll(() => app.windows().length).toBe(2)
    await page.getByRole('button', {name: 'Create chat or group', exact: true}).click()
    await page.getByRole('menuitem', {name: 'Add Bots from gateways', exact: true}).click()
    const picker = page.getByRole('dialog', {name: 'Add Bots from gateways'})
    await picker.getByRole('switch', {name: 'Jasper · @jasper · Studio', exact: true}).click()
    await picker.getByRole('button', {name: 'Done', exact: true}).click()
    await page.getByTitle('Jasper · @jasper · Studio', {exact: true}).click()
    const chat = page.getByRole('dialog', {name: 'Jasper · Main chat'})
    const row = (words: string) => chat.locator('.message.user').filter({hasText: words}).last()
    await row('Which linen.').locator('.compact-quote-main').click()
    await expect.poll(async () => (await marked(page))?.message ?? '').toContain('studio copy')
    // The first message is on an older page of the owning gateway.
    await chat.getByRole('button', {name: 'Scroll to bottom', exact: true}).click()
    await row('Early one.').locator('.compact-quote-main').click()
    await expect.poll(async () => (await marked(page))?.message ?? '').toContain('The early studio remark.')
    // Quoting the older of two identical messages here saves which one it was.
    await chat.getByRole('button', {name: 'Scroll to bottom', exact: true}).click()
    const twins = chat.locator('.message.assistant').filter({hasText: 'Twin remark about hinges.'})
    await expect(twins).toHaveCount(2)
    const older = await twins.first().getAttribute('data-mid')
    await twins.first().locator('.bubble').evaluate(node => {
      node.focus({preventScroll: true})
      const range = document.createRange()
      range.selectNodeContents(node.querySelector('p') ?? node)
      getSelection()!.removeAllRanges(); getSelection()!.addRange(range)
      document.dispatchEvent(new Event('selectionchange'))
    })
    const field = page.getByRole('textbox', {name: 'Reply to this', exact: true})
    await field.fill('Those hinges.'); await field.press('Enter')
    await row('Those hinges.').locator('.compact-quote-main').click()
    await expect(chat.locator(`[data-mid="${older}"][data-quote-target]`)).toHaveCount(1)
    expect(studio.calls.some(call => call.method === 'session.transcript' && call.params.cursor)).toBe(true)
    expect(server.calls.filter(call => call.method === 'session.transcript' && call.params.cursor)).toHaveLength(0)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
