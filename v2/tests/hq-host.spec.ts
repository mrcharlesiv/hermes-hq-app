import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { mkdir, writeFile } from 'node:fs/promises'
import { createServer, type Server } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { expect, test } from './support/fixture'

// Bots that HQ runs itself, from the first screen to an answer. The model is a small server on this
// computer: nothing is billed and no other app's sign-in is touched.
test.use({ gatewayOffline: true, withAgent: true })

/** What the Bot asks to keep in the skills test. */
const skill = {
  name: 'plant-beans', description: 'Plants beans in a raised bed. Use it when someone asks about beans.',
  instructions: '# Beans\n\n1. Wait for a warm week.\n2. Plant them a thumb deep.\n3. Water in the morning.',
}
type Asked = { path: string; body: string }
async function modelServer(lastRequest = false) {
  const asked: Asked[] = []
  const server: Server = createServer((request, response) => {
    let body = ''
    request.on('data', (part) => (body += part))
    request.on('end', () => {
      const path = new URL(request.url!, 'http://127.0.0.1').pathname
      asked.push({ path, body })
      if (path === '/v1/models') {
        response.setHeader('content-type', 'application/json')
        return response.end(JSON.stringify({ object: 'list', data: [{ id: 'garden-7b', object: 'model' }] }))
      }
      if (path !== '/v1/chat/completions') {
        response.statusCode = 404
        return response.end('{}')
      }
      if (lastRequest) {
        response.setHeader('x-ratelimit-remaining-requests', '0')
        response.setHeader('x-ratelimit-reset-requests', '2m')
      }
      response.setHeader('content-type', 'text/event-stream')
      const chunk = (delta: object, finish_reason: string | null = null) =>
        response.write('data: ' + JSON.stringify({
          id: 'reply', object: 'chat.completion.chunk', model: 'garden-7b', choices: [{ index: 0, delta, finish_reason }],
        }) + '\n\n')
      const messages = (JSON.parse(body) as { messages: { role: string; content?: unknown }[] }).messages
      const last = messages.at(-1)!
      const words = JSON.stringify(last.content ?? '')
      const page = /Read the test dashboard (http:\/\/127\.0\.0\.1:\d+\/garden)/.exec(words)
      if (last.role === 'user' && (words.includes('Do you have access to my network?') || page)) {
        const name = page ? 'read_local_page' : 'check_access'
        const args = page ? { url: page[1] } : {}
        chunk({ role: 'assistant', tool_calls: [{ index: 0, id: 'local-' + asked.length, type: 'function', function: { name, arguments: JSON.stringify(args) } }] })
        chunk({}, 'tool_calls')
      } else if (last.role === 'tool' && (words.includes('HQ tools for this reply') || words.includes('The person said no') || words.includes('Water tank at '))) {
        const content = words.includes('The person said no') ? 'I left the dashboard alone.'
          : words.includes('HQ tools for this reply') && words.includes('read_local_page') ? 'I can request access to a local page on your computer.'
          : 'Dashboard reading is ' + words.match(/Water tank at (\d+%)/)?.[1] + '.'
        chunk({ role: 'assistant', content })
        chunk({}, 'stop')
      } else if (last.role === 'user' && words.includes('Save this as a skill')) {
        chunk({ role: 'assistant', tool_calls: [{ index: 0, id: 'call-1', type: 'function', function: { name: 'save_skill', arguments: JSON.stringify(skill) } }] })
        chunk({}, 'tool_calls')
      } else {
        chunk({ role: 'assistant', content: 'The beans ' })
        chunk({ content: 'go in first.' })
        chunk({}, 'stop')
      }
      response.end('data: [DONE]\n\n')
    })
  })
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
  return {
    asked,
    prompts: () => asked.filter(({ path }) => path.endsWith('/chat/completions')),
    address: `http://127.0.0.1:${(server.address() as AddressInfo).port}/v1`,
    close: () => new Promise<void>((resolve) => { server.closeAllConnections(); server.close(() => resolve()) }),
  }
}
const here = process.platform === 'darwin' ? 'this Mac' : 'this computer'
const button = (page: Page, name: string | RegExp) => page.getByRole('button', { name })

/** Past the three questions someone with nothing ready gets first. What this computer has is not up to the test. */
async function everyChoice(setup: Locator) {
  const all = setup.getByRole('button', { name: 'All choices' })
  const custom = setup.getByRole('button', { name: /^Custom address/ })
  await expect(all.or(custom)).toBeVisible()
  if (await all.isVisible()) await all.click()
}

test('a first Bot runs on this computer without a gateway, and nothing is sent before the person writes', async ({
  hq: { app, page, resize },
}) => {
  const model = await modelServer()
  try {
    const run = button(page, new RegExp('^Run Bots on ' + here))
    await expect(run).toBeVisible()
    await resize(520, 500)
    await expect(run).toBeInViewport({ ratio: 1 })
    await resize(1200, 800)
    await run.click()
    const setup = page.getByRole('dialog', { name: 'Run Bots on ' + here })
    await everyChoice(setup)
    await setup.getByRole('button', { name: /^Custom address/ }).click()

    // A server that is not there says so and keeps what was typed.
    const address = page.getByRole('dialog', { name: 'Custom address' })
    await address.getByLabel('Name', { exact: true }).fill('Garden server')
    await address.getByLabel('Address', { exact: true }).fill('http://127.0.0.1:9/v1')
    await address.getByRole('button', { name: 'Save' }).click()
    await expect(address.getByRole('alert')).toBeVisible()
    await address.getByLabel('Address', { exact: true }).fill(model.address)
    await address.getByRole('button', { name: 'Save' }).click()

    await expect(setup.getByLabel('Name', { exact: true })).toBeFocused()
    await expect(setup.getByLabel('Model', { exact: true })).toHaveValue('garden-7b')
    await expect(setup.getByRole('radio', { name: 'Ask first' })).toBeChecked()
    await expect(setup.getByRole('button', { name: 'Create Bot' })).toBeDisabled()
    await setup.getByLabel('Name', { exact: true }).fill('Otto')
    const opening = app.waitForEvent('window')
    await setup.getByRole('button', { name: 'Create Bot' }).click()
    const chat = await opening
    await expect(chat.locator('#composer')).toBeVisible()
    await expect(chat.locator('.empty-state h1')).toHaveText('Otto')
    expect(model.prompts()).toHaveLength(0)

    await chat.locator('#composer').fill('What do I plant first?')
    await chat.keyboard.press('Enter')
    await expect(chat.getByText('The beans go in first.')).toBeVisible()
    expect(model.prompts().length).toBeGreaterThan(0)
    await expect(chat.getByText(/OpenClaw|Hermes/)).toHaveCount(0)

    // New Bot uses the same screen in this window.
    await button(chat, 'New Bot').first().click()
    const create = chat.getByRole('dialog', { name: 'New Bot' })
    await create.getByRole('button', { name: 'Back' }).click()
    await create.getByRole('button', { name: /^Garden server/ }).click()
    await create.getByLabel('Name', { exact: true }).fill('Wren')
    await expect(create.getByLabel('Model', { exact: true })).toHaveValue('garden-7b')
    await create.getByRole('button', { name: 'Create Bot' }).click()
    await expect(create).toHaveCount(0)
    await expect(chat.locator('.empty-state h1')).toHaveText('Wren')

    // Deleting keeps the files unless the person says otherwise.
    await chat.locator('.bot-button', { hasText: 'Wren' }).click({ button: 'right' })
    await chat.getByRole('menuitem', { name: 'Delete Bot…' }).click()
    const remove = chat.getByRole('dialog', { name: 'Delete Wren?' })
    await expect(remove.getByRole('switch', { name: 'Delete its files too' })).toHaveAttribute('aria-checked', 'false')
    await remove.getByRole('button', { name: 'Delete Bot' }).click()
    await expect(chat.locator('.bot-button', { hasText: 'Wren' })).toHaveCount(0)

    // The last Bot stays.
    await chat.locator('.bot-button', { hasText: 'Otto' }).click({ button: 'right' })
    await expect(chat.getByRole('menuitem', { name: 'Edit Bot' })).toBeVisible()
    await expect(chat.getByRole('menuitem', { name: 'Delete Bot…' })).toHaveCount(0)
  } finally {
    await model.close()
  }
})

async function firstBot({ app, page }: { app: ElectronApplication; page: Page }, address: string) {
  await button(page, new RegExp('^Run Bots on ' + here)).click()
  const setup = page.getByRole('dialog', { name: 'Run Bots on ' + here })
  await everyChoice(setup)
  await setup.getByRole('button', { name: /^Custom address/ }).click()
  const form = page.getByRole('dialog', { name: 'Custom address' })
  await form.getByLabel('Name', { exact: true }).fill('Garden server')
  await form.getByLabel('Address', { exact: true }).fill(address)
  await form.getByRole('button', { name: 'Save' }).click()
  await setup.getByLabel('Name', { exact: true }).fill('Otto')
  const opening = app.waitForEvent('window')
  await setup.getByRole('button', { name: 'Create Bot' }).click()
  const chat = await opening
  await expect(chat.locator('#composer')).toBeVisible()
  return chat
}
async function openPage(chat: Page, name: string) {
  await button(chat, 'More').first().click()
  const at = new RegExp('^' + name)
  await chat.getByRole('menuitem', { name: at }).or(button(chat, at)).first().click()
}

test('network access from chat reports permissions, honours denial and refreshes only the approved local page', async ({ hq }) => {
  const model = await modelServer()
  const hits: string[] = []
  const garden = createServer((request, response) => {
    hits.push(request.method + ' ' + request.url)
    response.writeHead(200, { 'content-type': 'text/html' })
    response.end('<h1>Water tank at ' + (60 + hits.length) + '%</h1><script>Keep this out of the prompt</script>')
  })
  try {
    await new Promise<void>(resolve => garden.listen(0, '127.0.0.1', resolve))
    const address = 'http://127.0.0.1:' + (garden.address() as AddressInfo).port + '/garden'
    const chat = await firstBot(hq, model.address)
    const send = async (text: string) => {
      await chat.locator('#composer').fill(text)
      await chat.keyboard.press('Enter')
    }
    await send('Do you have access to my network?')
    await expect(chat.getByText('I can request access to a local page on your computer.')).toBeVisible()
    const initial = JSON.parse(model.prompts()[0].body)
    expect(initial.messages[0].content).toContain('use check_access')
    expect(initial.tools.map((one: { function: { name: string } }) => one.function.name)).toEqual(expect.arrayContaining(['check_access', 'read_local_page', 'fetch_page']))
    expect(hits).toEqual([])
    const request = 'Read the test dashboard ' + address
    await send(request)
    await expect(chat.getByText('The page text goes to this Bot’s model.', { exact: false })).toBeVisible()
    await expect(chat.getByText(address, { exact: true }).last()).toBeVisible()
    await button(chat, /^Deny$/).click()
    await expect(chat.getByText('I left the dashboard alone.')).toBeVisible()
    expect(hits).toEqual([])
    await send(request)
    await button(chat, /^Allow in this chat$/).click()
    await expect(chat.getByText('Dashboard reading is 61%.')).toBeVisible()
    await send(request)
    await expect(chat.getByText('Dashboard reading is 62%.')).toBeVisible()
    expect(hits).toEqual(['GET /garden', 'GET /garden'])
    expect(model.prompts().some(one => one.body.includes('Keep this out of the prompt'))).toBe(false)
  } finally {
    garden.closeAllConnections()
    garden.close()
    await model.close()
  }
})

test('Memory shows, changes and clears what a Bot keeps, and a change elsewhere never loses what was typed', async ({ hq }) => {
  const model = await modelServer()
  try {
    const chat = await firstBot(hq, model.address)
    await openPage(chat, 'Memory')
    await expect(chat.getByText('No notes yet')).toBeVisible()
    await button(chat, 'Add note').click()
    await chat.getByLabel('New note').fill('Waters the beans on Mondays.')
    await button(chat, 'Save note').click()
    await expect(chat.getByText('Waters the beans on Mondays.')).toBeVisible()
    await expect(chat.getByText(/^Room for about .* more words$/)).toBeVisible()

    // The Bot saves a note while the person edits one.
    await button(chat, 'Edit “Waters the beans on Mondays.”').click()
    await chat.getByLabel('Edit note').fill('Waters the beans on Tuesdays.')
    await chat.evaluate(async () => {
      const hq = (window as unknown as { hq: { call: (name: string, request: object) => Promise<{ notes: { text: string; revision: string } }> } }).hq
      const { notes } = await hq.call('hqHost', { action: 'notes', profile: 'otto' })
      await hq.call('hqHost', { action: 'saveNotes', profile: 'otto', revision: notes.revision, text: notes.text + '\n- Likes short answers.' })
    })
    await button(chat, 'Save note').click()
    await expect(chat.getByText('This changed while you were writing.')).toBeVisible()
    await expect(chat.getByLabel('Edit note')).toHaveValue('Waters the beans on Tuesdays.')
    await button(chat, 'Keep mine').click()
    await button(chat, 'Save note').click()
    await expect(chat.getByText('Waters the beans on Tuesdays.')).toBeVisible()
    await expect(chat.getByText('Likes short answers.')).toBeVisible()

    await button(chat, 'About you').click()
    await expect(chat.getByText('Every Bot that HQ runs reads this.')).toBeVisible()
    await chat.getByRole('textbox', { name: 'About you' }).fill('I grow vegetables.')
    await button(chat, 'Save').click()
    await expect(button(chat, 'Save')).toBeDisabled()
    await button(chat, 'Bot notes').click()
    await button(chat, 'About you').click()
    await expect(chat.getByRole('textbox', { name: 'About you' })).toHaveValue('I grow vegetables.')

    await button(chat, 'Bot notes').click()
    await button(chat, 'Delete all…').click()
    await chat.getByRole('dialog', { name: 'Delete all notes?' }).getByRole('button', { name: 'Delete all' }).click()
    await expect(chat.getByText('No notes yet')).toBeVisible()
    expect(model.prompts()).toHaveLength(0)
  } finally {
    await model.close()
  }
})

test('Memory version history from More, a pin and search compares, restores and clears without losing drafts', async ({ hq }, info) => {
  const model = await modelServer()
  try {
    const chat = await firstBot(hq, model.address)
    const draft = chat.locator('#composer')
    await draft.fill('Keep the garden draft')
    const rail = chat.locator('.place-bar')
    const toChat = rail.getByRole('button', { name: 'Chat', exact: true })
    const more = rail.getByRole('button', { name: 'More', exact: true })
    const menu = chat.getByRole('group', { name: 'More destinations' })
    const history = chat.getByRole('dialog', { name: 'Version history', exact: true })
    const comparison = chat.getByRole('dialog', { name: 'Compare notes', exact: true })
    const open = chat.getByRole('button', { name: 'Version history', exact: true })
    await chat.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    await more.click()
    await menu.getByRole('button', { name: 'Memory', exact: true }).click()
    await open.click()
    await expect(history.getByText('No earlier versions')).toBeVisible()
    await chat.keyboard.press('Escape')
    await expect(open).toBeFocused()
    for (const text of ['Tea', 'Coffee']) {
      await button(chat, 'Add note').click()
      await chat.getByLabel('New note').fill(text)
      await button(chat, 'Save note').click()
      await expect(chat.getByText(text, { exact: true })).toBeVisible()
    }
    await button(chat, 'Add note').click()
    await chat.getByLabel('New note').fill('Keep this note')
    await open.click()
    await history.getByRole('button', { name: /Saved on desktop/ }).first().click()
    await expect(comparison.getByText('Would remove')).toBeVisible()
    await expect(comparison.getByRole('button', { name: /Restore version/ })).toHaveCount(0)
    await chat.keyboard.press('Escape')
    await expect(history).toBeVisible()
    await chat.keyboard.press('Escape')
    await expect(chat.getByLabel('New note')).toHaveValue('Keep this note')
    await chat.getByRole('button', { name: 'Cancel', exact: true }).click()
    await toChat.click()
    await expect(draft).toHaveValue('Keep the garden draft')

    const pin = rail.getByRole('button', { name: 'Memory', exact: true })
    if (!await pin.isVisible()) {
      await more.click()
      await menu.getByRole('button', { name: 'Pin Memory', exact: true }).click()
      await chat.keyboard.press('Escape')
    }
    await pin.click()
    await open.click()
    await history.getByRole('button', { name: /Saved on desktop/ }).first().click()
    const restore = comparison.getByRole('button', { name: 'Restore version…' })
    await expect(restore).toBeVisible()
    await chat.screenshot({ path: info.outputPath('compare-light.png'), scale: 'css' })
    const frame = await hq.app.browserWindow(chat)
    const [width, height] = await frame.evaluate(w => w.getContentSize())
    await frame.evaluate(w => w.setContentSize(520, 500))
    await expect.poll(() => chat.evaluate(() => innerWidth)).toBe(520)
    await chat.emulateMedia({ colorScheme: 'dark', contrast: 'more', reducedMotion: 'reduce' })
    await expect(restore).toBeInViewport({ ratio: 1 })
    expect(await comparison.locator('.dialog-body').evaluate(el => el.scrollWidth - el.clientWidth)).toBe(0)
    await chat.screenshot({ path: info.outputPath('compare-compact-dark.png'), scale: 'css' })
    await frame.evaluate((w, [x, y]) => w.setContentSize(x, y), [width, height])
    await restore.press('Enter')
    const review = chat.getByRole('dialog', { name: 'Restore these notes?' })
    await expect(review.getByRole('button', { name: 'Cancel' })).toBeFocused()
    await review.getByRole('button', { name: 'Restore version' }).click()
    await history.getByRole('button', { name: 'Undo' }).click()
    await expect(history.getByText('Restore undone.')).toBeVisible()
    await history.getByRole('button', { name: /Restored/ }).first().click()
    await restore.click()
    await review.getByRole('button', { name: 'Restore version' }).click()
    await expect(history.getByText('Notes restored.', { exact: true })).toBeVisible()
    await history.getByRole('button', { name: /Restored/ }).first().click()
    await comparison.getByRole('button', { name: 'Restore just this note…' }).click()
    const one = chat.getByRole('dialog', { name: 'Restore this note?', exact: true })
    await expect(one.getByText('Coffee', { exact: true })).toBeVisible()
    await one.getByRole('button', { name: 'Restore note', exact: true }).click()
    await expect(history.getByText('Note restored.', { exact: true })).toBeVisible()
    await chat.keyboard.press('Escape')
    await expect(chat.getByText('Coffee', { exact: true })).toBeVisible()
    await toChat.click()
    await expect(draft).toHaveValue('Keep the garden draft')

    await chat.getByRole('button', { name: 'Search', exact: true }).click()
    const search = chat.getByRole('dialog', { name: 'Search' }).getByRole('combobox')
    await search.fill('Memory')
    await chat.getByRole('option', { name: /^Memory\b/ }).first().click()
    await open.click()
    await history.getByRole('button', { name: 'Clear history' }).click()
    await chat.getByRole('dialog', { name: 'Clear note history?' }).getByRole('button', { name: 'Clear history' }).click()
    await expect(history.getByText('No earlier versions')).toBeVisible()
    await chat.keyboard.press('Escape')
    await expect(chat.getByText('Coffee', { exact: true })).toBeVisible()
    await toChat.click()
    await expect(draft).toHaveValue('Keep the garden draft')
    expect(model.prompts()).toHaveLength(0)
  } finally { await model.close() }
})

test('skills are written, added, chosen per Bot and used without sending anything', async ({ hq }) => {
  const model = await modelServer()
  try {
    // Skills of another app, in the test's own folder.
    for (const [name, text] of [['garden-log', 'Keeps a diary of the garden.'], ['tidy-photos', 'Sorts photos by day.']]) {
      await mkdir(join(hq.dir, '.claude/skills', name, 'scripts'), { recursive: true })
      await writeFile(join(hq.dir, '.claude/skills', name, 'SKILL.md'), `---\nname: ${name}\ndescription: ${text}\n---\n\nDo it with care.\n`)
    }
    await writeFile(join(hq.dir, '.claude/skills/tidy-photos/scripts/sort.sh'), 'echo sorted\n')
    // Neither Finder nor the person's Trash is part of a test.
    await hq.app.evaluate(({ shell }) => {
      const thrown = ((globalThis as unknown as { thrown: string[] }).thrown = [])
      Object.assign(shell, { showItemInFolder: () => {}, trashItem: async (path: string) => void thrown.push(path as never) })
    })
    const chat = await firstBot(hq, model.address)
    await openPage(chat, 'Skills')
    const page = chat.getByRole('dialog', { name: 'Skills' })
    await expect(page.getByText('No skills yet')).toBeVisible()

    await page.getByRole('button', { name: 'New skill' }).click()
    await page.getByLabel('Name', { exact: true }).fill('Weekly meals')
    await expect(page.getByText('Saved as weekly-meals.')).toBeVisible()
    await page.getByLabel('When to use it').fill('Plans a week of meals.')
    await page.getByLabel('Instructions').fill('Plan seven dinners.')
    await page.getByRole('button', { name: 'Create skill' }).click()
    await expect(page.getByRole('button', { name: /^Weekly Meals/ })).toContainText('All Bots')

    await page.getByRole('button', { name: 'Add skills…' }).click()
    await expect(page.getByText('Has scripts')).toHaveCount(1)
    await page.getByRole('button', { name: 'Select All' }).click()
    await page.getByRole('button', { name: 'Add 2 skills' }).click()
    await expect(page.getByRole('status')).toHaveText('Added 2 skills.')
    await page.getByRole('button', { name: 'Add skills…' }).click()
    await expect(page.getByText('Already in HQ')).toHaveCount(2)
    await page.getByRole('button', { name: 'Back to skills' }).click()

    await page.getByRole('button', { name: /^Garden Log/ }).click()
    await page.getByRole('switch', { name: 'All Bots' }).click()
    await page.getByRole('switch', { name: 'Otto' }).click()
    await expect(page.getByRole('switch', { name: 'Otto' })).toHaveAttribute('aria-checked', 'false')
    await page.getByLabel('Instructions').fill('Write one line a day.')
    await page.getByRole('button', { name: 'Back to skills' }).click()
    await chat.getByRole('dialog', { name: 'Discard changes?' }).getByRole('button', { name: 'Keep editing' }).click()
    await page.getByRole('button', { name: 'Save', exact: true }).click()
    await expect(page.getByRole('status').filter({ hasText: 'Saved' })).toBeVisible()
    await page.getByRole('button', { name: 'Back to skills' }).click()
    await expect(page.getByRole('button', { name: /^Garden Log/ })).toContainText('No Bot uses it')

    await page.getByRole('button', { name: /^Tidy Photos/ }).click()
    await page.getByRole('button', { name: /^Use in chat/ }).click()
    await expect(page).toHaveCount(0)
    await expect(chat.locator('#composer')).toHaveValue(/tidy.photos/i)
    expect(model.prompts()).toHaveLength(0)

    // A Bot shows the whole skill before it keeps one.
    await chat.locator('#composer').fill('Save this as a skill')
    await chat.keyboard.press('Enter')
    await expect(chat.getByText('Save a new skill').first()).toBeVisible()
    await expect(chat.getByText('Plant them a thumb deep.')).toBeVisible()
    await expect(button(chat, 'Allow in this chat')).toHaveCount(0)
    await button(chat, 'Allow once').click()
    await expect(chat.getByText('The beans go in first.')).toBeVisible()
    await openPage(chat, 'Skills')
    await expect(page.getByRole('button', { name: /^Plant Beans/ })).toContainText('Otto')

    await page.getByRole('button', { name: /^Weekly Meals/ }).click()
    await page.getByRole('button', { name: 'Delete skill…' }).click()
    await chat.getByRole('dialog', { name: /^Delete Weekly Meals/ }).getByRole('button', { name: 'Delete' }).click()
    await expect(page.getByText('Skill moved to the Trash.')).toBeVisible()
    expect(await hq.app.evaluate(() => (globalThis as unknown as { thrown: string[] }).thrown)).toEqual([expect.stringMatching(/weekly-meals$/)])
  } finally {
    await model.close()
  }
})

test('setup with nothing ready asks what the person has, looks again, and keeps the Bot but not a key', async ({ hq: { app, page } }) => {
  // Replies stand in for what is on the computer. Only the state of Ollama changes.
  await app.evaluate(({ ipcMain }) => {
    const main = ipcMain as unknown as { _invokeHandlers: Map<string, (event: unknown, ...args: unknown[]) => unknown> }
    const real = main._invokeHandlers.get('hq:call')!
    const now = globalThis as unknown as { ollama: string; looks: number }
    now.ollama = 'noModel'
    now.looks = 0
    main._invokeHandlers.set('hq:call', async (event, ...args) => {
      if (args[0] !== 'hqHost') return real(event, ...args)
      const q = args[1] as { action: string; refresh?: boolean }
      if (q.action === 'models') return { models: [{ id: 'garden-7b', name: 'garden-7b', isDefault: true }] }
      if (q.refresh) now.looks++
      return { status: { bots: 0, storage: true, providers: [
        { id: 'claude-code', name: 'Claude Code', kind: 'app', state: 'missing', detail: 'Install Claude Code, then check again.' },
        { id: 'ollama', name: 'Ollama', kind: 'local', state: now.ollama, ...(now.ollama === 'ready' ? {} : { detail: 'Install a model in Ollama first.' }) },
        { id: 'openai', name: 'OpenAI', kind: 'key', state: 'off', detail: 'Add your OpenAI key.' },
      ] } }
    })
  })
  const run = button(page, new RegExp('^Run Bots on ' + here))
  await run.click()
  const setup = page.getByRole('dialog', { name: 'Run Bots on ' + here })
  await setup.getByRole('button', { name: /^I have an API key/ }).click()
  await setup.getByRole('button', { name: /^OpenAI/ }).click()
  const key = page.getByRole('dialog', { name: 'OpenAI' })
  await key.locator('input').first().fill('made-up-key')
  await key.getByRole('button', { name: 'Cancel' }).click()
  await setup.getByRole('button', { name: /^OpenAI/ }).click()
  await expect(key.locator('input').first()).toHaveValue('')
  await key.getByRole('button', { name: 'Cancel' }).click()
  await setup.getByRole('button', { name: 'Back' }).click()

  await setup.getByRole('button', { name: /^I want it free/ }).click()
  await setup.getByRole('button', { name: /^Ollama/ }).click()
  const ollama = page.getByRole('dialog', { name: 'Ollama' })
  await expect(ollama.getByRole('status')).toContainText('Install a model in Ollama first.')
  await expect(ollama.getByText(/16 GB of memory/)).toBeVisible()
  await app.evaluate(() => { (globalThis as unknown as { ollama: string }).ollama = 'ready' })
  await page.evaluate(() => { for (let i = 0; i < 5; i++) dispatchEvent(new Event('focus')) })
  // The one the person chose is ready, so its page is no longer needed.
  await expect(setup.getByLabel('Name', { exact: true })).toBeVisible()
  await expect(ollama).toHaveCount(0)
  expect(await app.evaluate(() => (globalThis as unknown as { looks: number }).looks)).toBeLessThanOrEqual(2)
  await expect(setup.getByText('Schedules run while HQ is open and')).toHaveCount(1)

  await setup.getByLabel('Name', { exact: true }).fill('Wren')
  await setup.getByRole('button', { name: 'Close' }).click()
  await run.click()
  await expect(setup.getByLabel('Name', { exact: true })).toHaveValue('Wren')
})

test('an app that signs people in itself gets guidance, never a sign-in', async ({ hq: { app, page } }) => {
  // Replies stand in for the real apps, so none is started.
  await app.evaluate(({ ipcMain }) => {
    const main = ipcMain as unknown as { _invokeHandlers: Map<string, (event: unknown, ...args: unknown[]) => unknown> }
    const real = main._invokeHandlers.get('hq:call')!
    main._invokeHandlers.set('hq:call', async (event, ...args) => {
      if (args[0] !== 'hqHost') return real(event, ...args)
      return { status: { bots: 0, storage: true, providers: [
        { id: 'codex', name: 'Codex', kind: 'app', state: 'signedOut', detail: 'Open Codex in Terminal and sign in there, then check again.' },
      ] } }
    })
  })
  await button(page, new RegExp('^Run Bots on ' + here)).click()
  await page.getByRole('dialog').getByRole('button', { name: /^I pay for Claude or ChatGPT/ }).click()
  await page.getByRole('dialog').getByRole('button', { name: /^Codex/ }).click()
  const codex = page.getByRole('dialog', { name: 'Codex' })
  await expect(codex.getByRole('status')).toContainText('sign in there')
  await expect(codex.getByText('billed to your own account')).toBeVisible()
  await expect(codex.getByRole('button', { name: 'Open installation guide' })).toBeVisible()
  await expect(codex.getByRole('button', { name: /^Sign in/ })).toHaveCount(0)
  await expect(codex.getByRole('textbox')).toHaveCount(0)
})

test('HQ Jobs opens workflows from More, the pin and search while keeping the draft', async ({ hq }) => {
  const model = await modelServer()
  try {
    const chat = await firstBot(hq, model.address)
    await chat.locator('#composer').fill('Keep the garden draft')
    const rail = chat.locator('.place-bar')
    for (const route of ['more', 'pin', 'search']) {
      if (route === 'more') {
        await rail.getByRole('button', { name: 'More', exact: true }).click()
        await chat.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Jobs', exact: true }).click()
      } else if (route === 'pin') await rail.getByRole('button', { name: 'Jobs', exact: true }).click()
      else {
        await chat.getByRole('button', { name: 'Search', exact: true }).click()
        const search = chat.getByRole('dialog', { name: 'Search' }).getByRole('combobox')
        await search.fill('workflows')
        await expect(chat.getByRole('option').first().locator('strong')).toHaveText('Jobs')
        await search.press('Enter')
      }
      await button(chat, /^Workflows$/).click()
      const sheet = chat.locator('dialog.hq-workflows')
      if (route === 'more') {
        await sheet.getByRole('button', { name: 'New workflow' }).click()
        await sheet.getByLabel('Workflow name').fill('Garden notes')
        await sheet.getByLabel('Instructions').fill('Describe the beans')
        await sheet.getByRole('button', { name: 'Add step' }).click()
        await sheet.getByLabel('Instructions').last().fill('Check the plan')
        await sheet.getByRole('switch', { name: 'Ask before this step' }).last().click()
        await sheet.getByRole('button', { name: 'Save' }).click()
        await expect(sheet.getByRole('button', { name: 'Run now' })).toBeVisible()
        await sheet.getByRole('button', { name: 'Back', exact: true }).click()
      }
      await expect(sheet.getByRole('button', { name: /^Garden notes/ })).toBeVisible()
      await chat.keyboard.press('Escape')
      await expect(sheet).toHaveCount(0)
      await chat.keyboard.press('Escape')
      await expect(chat.locator('#composer')).toHaveValue('Keep the garden draft')
    }
    expect(model.prompts()).toHaveLength(0)
  } finally { await model.close() }
})

test('HQ Jobs keeps GitHub identity and secret separate from ordinary webhooks', async ({ hq }) => {
  const model = await modelServer()
  try {
    const chat = await firstBot(hq, model.address)
    await chat.locator('#composer').fill('Keep this draft')
    await chat.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
    await chat.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Jobs', exact: true }).click()
    await button(chat, /^Workflows$/).click()
    const sheet = chat.locator('dialog.hq-workflows')
    await sheet.getByRole('button', { name: 'New workflow' }).click()
    await sheet.getByLabel('Workflow name').fill('Garden changes')
    const trigger = sheet.getByLabel('Trigger', { exact: true })
    await expect(trigger.locator('option[value="gmail"]')).toHaveCount(0) // No Apple Mail adapter in the test app.
    await trigger.selectOption('webhook')
    await sheet.getByLabel('Webhook token').fill('Discard this token')
    await trigger.selectOption('github')
    await expect(sheet.getByLabel('Webhook token')).toHaveValue('')
    await sheet.getByLabel('Repository (owner/name)').fill('garden/beans')
    await sheet.getByLabel('Numeric repository ID').fill('1234')
    await sheet.getByLabel('GitHub event').selectOption('issues')
    await sheet.getByLabel('Webhook token').fill('OnlyForTheFictionalGarden'.repeat(2))
    await sheet.getByLabel('Instructions').fill('Summarize the new issue')
    await expect(sheet.getByRole('switch', { name: 'Reply after approval' })).toHaveCount(0)
    await sheet.getByRole('button', { name: 'Save' }).click()
    await expect(sheet.getByText('garden/beans · 1234 · Issue opened')).toBeVisible()
    await expect(sheet.getByText(/^http:\/\/127\.0\.0\.1:/)).toBeVisible()
    await expect(sheet.getByRole('button', { name: 'Run now' })).toHaveCount(0)
    await sheet.getByRole('button', { name: 'Pause' }).click()
    await expect(sheet.getByRole('button', { name: 'Resume' })).toBeVisible()
    await sheet.getByRole('button', { name: 'Edit', exact: true }).click()
    await expect(sheet.getByLabel('Replace webhook token (optional)')).toHaveValue('')
    await expect(sheet.getByLabel('GitHub event')).toHaveValue('issues')
    await sheet.getByLabel('Numeric repository ID').fill('5678')
    await expect(sheet.getByLabel('Webhook token', { exact: true })).toHaveValue('')
    await chat.keyboard.press('Escape')
    await chat.getByRole('dialog', { name: 'Discard changes' }).getByRole('button', { name: 'Discard changes' }).click()
    await sheet.getByRole('button', { name: 'Back', exact: true }).click()
    await chat.keyboard.press('Escape')
    await chat.keyboard.press('Escape')
    await expect(chat.locator('#composer')).toHaveValue('Keep this draft')
    expect(model.prompts()).toHaveLength(0)
  } finally { await model.close() }
})

test('HQ Jobs reviews an edited workflow reply before sending and preserves a stale draft for copying', async ({ hq }, info) => {
  const model = await modelServer()
  try {
    const chat = await firstBot(hq, model.address)
    await chat.locator('#composer').fill('Unsent garden plan')
    const definition = {
      name: 'Garden reply', trigger: 'slack', cron: '', channel: 'garden', sender: 'ivy', delivery: 'reply',
      steps: [{ botId: 'otto', prompt: 'Describe the beans', approval: false, contains: '' }],
    } as const
    const id = await chat.evaluate(async draft => {
      const result = await window.hq.call('hqHost', { action: 'workflows', operation: 'change',
        params: { op: 'save', agentId: 'otto', definition: { ...draft, steps: [...draft.steps] } } })
      return result.workflows!.changed!.id
    }, definition)
    // Start at a durable gate. There is no live messaging account or transport grant in this fixture.
    const db = new DatabaseSync(join(hq.dir, 'hq-host', 'host.db'), { timeout: 5000 })
    try {
      const at = Date.now()
      db.prepare('INSERT INTO hq_workflow_runs VALUES(?,?,?,?,?,?,?)').run('beans', id, 'approval', 4, 1, at, JSON.stringify({
        id: 'beans', status: 'approval', step: 1, version: 4, revision: 1, started: at, phones: [], definition,
        input: 'When should I plant?', history: [{ step: 0, state: 'done', text: 'On Tuesday.', at }],
        route: { platform: 'slack', botId: 'otto', accountId: 'fixture', eventId: 'seeds', channel: 'garden', thread: 'planter', sender: 'ivy' },
      }))
    } finally { db.close() }
    const current = () => chat.evaluate(async id => (await window.hq.call('hqHost', { action: 'workflows', operation: 'get',
      params: { id, agentId: 'otto', runId: 'beans' } })).workflows!.detail!, id)
    await chat.locator('.place-bar').getByRole('button', { name: 'Jobs', exact: true }).click()
    await button(chat, /^Workflows$/).click()
    const workflow = chat.getByRole('dialog', { name: 'Workflows', exact: true })
    await workflow.getByRole('button', { name: /^Garden reply/ }).click()
    const edit = button(chat, /^Edit draft$/)
    await edit.press('Enter')
    const field = chat.getByRole('textbox', { name: 'Reply draft' })
    await expect(field).toBeFocused()
    await expect(field).toHaveValue('On Tuesday.')
    await field.fill('  ')
    await expect(button(chat, /^Review draft$/)).toBeDisabled()
    await field.fill('Keep this local edit')
    await chat.evaluate(async id => window.hq.call('hqHost', { action: 'workflows', operation: 'change',
      params: { op: 'pause', id, agentId: 'otto', revision: 1 } }), id)
    await expect(chat.getByText(/This review is out of date/)).toBeVisible({ timeout: 15_000 })
    await expect(field).toHaveValue('Keep this local edit')
    await expect(button(chat, /^Review draft$/)).toBeDisabled()
    await chat.keyboard.press('Escape')
    await button(chat, /^Discard changes$/).click()
    await edit.click()
    const text = '  On Thursday.\n\nBring a trowel. 🌱  '
    await field.fill(text)
    await button(chat, /^Review draft$/).press('Enter')
    const review = chat.getByRole('dialog', { name: 'Review draft' })
    await expect(review.getByRole('textbox')).toHaveCount(0)
    await expect(review.getByText('Thread · planter')).toBeVisible()
    await expect(review.locator('.wf-reply')).toHaveJSProperty('textContent', text)
    await review.getByText('Original draft').click()
    await expect(review.getByText('On Tuesday.')).toBeVisible()
    await review.getByText('Untrusted input').click()
    await expect(review.getByText('When should I plant?')).toBeVisible()
    await review.getByRole('button', { name: 'Edit draft' }).click()
    await expect(field).toHaveValue(text)
    await button(chat, /^Review draft$/).click()
    const owner = await hq.app.browserWindow(chat)
    try {
      for (const colorScheme of ['light', 'dark'] as const) {
        await chat.emulateMedia({ colorScheme, reducedMotion: 'reduce' })
        if (colorScheme === 'dark') await owner.evaluate(win => win.setSize(520, 500))
        await expect(review.getByRole('button', { name: 'Approve and send' })).toBeInViewport({ ratio: 1 })
        expect(await review.evaluate(el => el.scrollWidth <= el.clientWidth)).toBe(true)
        await chat.screenshot({ path: info.outputPath('workflow-reply-' + colorScheme + '.png') })
      }
    } finally { await owner.dispose() }
    expect((await current()).run?.version).toBe(4)
    await review.getByRole('button', { name: 'Approve and send' }).click()
    await expect(review).toHaveCount(0)
    await expect(chat.getByText(/Some or all of this reply may have arrived/)).toBeVisible()
    await expect(edit).toHaveCount(0)
    await expect(button(chat, /^Copy draft$/)).toBeVisible()
    const failed = await current()
    expect(failed.run?.status).toBe('failed')
    expect(failed.reply).toEqual({ text, fixed: true, edited: true })
    expect(failed.run?.history[0].text).toBe('On Tuesday.')
    expect(model.prompts()).toHaveLength(0)
    await chat.keyboard.press('Escape')
    await button(chat, /^Done$/).click()
    await chat.keyboard.press('Escape')
    await expect(chat.locator('#composer')).toHaveValue('Unsent garden plan')
  } finally { await model.close() }
})

test('Check-ins & learning opens for the chat Bot from Bot Info and search, with a draft intact', async ({ hq }) => {
  const model = await modelServer()
  try {
    const chat = await firstBot(hq, model.address)
    const editor = chat.locator('#composer')
    await editor.fill('Unsent garden plan')
    await chat.emulateMedia({ colorScheme: 'dark', reducedMotion: 'reduce' })
    await button(chat, 'Chat actions').press('Enter')
    await chat.getByRole('menuitem', { name: 'Bot Info' }).press('Enter')
    const title = 'Check-ins & learning'
    await button(chat, title).click()
    const panel = chat.getByRole('dialog', { name: title })
    const checkIns = panel.getByRole('switch', { name: 'Check in with me' })
    await expect(checkIns).not.toBeChecked()
    await expect(panel.getByRole('switch', { name: 'Suggest skills' })).not.toBeChecked()
    await checkIns.press('Space')
    await expect(panel.getByRole('combobox', { name: 'Maximum per 24 hours' })).toHaveValue('3')
    await chat.keyboard.press('Escape')
    await expect(chat.getByRole('main', { name: 'Bot Info' })).toBeVisible()
    await chat.keyboard.press('Escape')
    await expect(editor).toHaveValue('Unsent garden plan')
    await chat.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    await chat.getByRole('button', { name: 'Search', exact: true }).click()
    await chat.getByRole('dialog', { name: 'Search' }).getByRole('combobox').fill('proactive')
    await chat.getByRole('option').filter({ hasText: title }).click()
    await expect(checkIns).toBeChecked()
    await chat.keyboard.press('Escape')
    await expect(editor).toHaveValue('Unsent garden plan')
    expect(model.prompts()).toHaveLength(0)
  } finally {
    await model.close()
  }
})

test('skip rate-limited models requires review, keeps the draft and sends only to the approved fallback', async ({ hq }, info) => {
  const primary = await modelServer(true), backup = await modelServer()
  try {
    const chat = await firstBot(hq, primary.address)
    const { provider } = await chat.evaluate(address => window.hq.call('hqHost', {
      action: 'connect', provider: 'custom', address, name: 'Backup garden',
    }), backup.address)
    await hq.app.evaluate(({ dialog }) => {
      const reviews: Electron.MessageBoxOptions[] = []
      Object.assign(globalThis, { reviews })
      dialog.showMessageBox = (async (...args: unknown[]) => {
        reviews.push(args.at(-1) as Electron.MessageBoxOptions)
        return { response: reviews.length === 1 ? 0 : 1, checkboxChecked: false }
      }) as typeof dialog.showMessageBox
    })
    const composer = chat.locator('#composer')
    await composer.fill('Unsent garden plan')
    await chat.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    await chat.locator('.bot-button', { hasText: 'Otto' }).click({ button: 'right' })
    await chat.getByRole('menuitem', { name: 'Edit Bot', exact: true }).click()
    const edit = chat.getByRole('dialog', { name: 'Edit Bot' })
    const open = edit.getByRole('button', { name: /^Fallback models/ })
    await open.press('Enter')
    const panel = chat.getByRole('dialog', { name: 'Fallback models', exact: true })
    const skip = panel.getByRole('switch', { name: 'Skip rate-limited models' })
    await expect(skip).toBeDisabled()
    await panel.getByRole('combobox', { name: 'Add model' }).selectOption(provider + '/garden-7b')
    await expect(skip).not.toBeChecked()
    await skip.press('Space')
    await expect(skip).toBeChecked()
    await chat.screenshot({ path: info.outputPath('quota-light.png'), scale: 'css' })
    const frame = await hq.app.browserWindow(chat)
    await frame.evaluate(w => w.setContentSize(520, 500))
    await expect.poll(() => chat.evaluate(() => innerWidth)).toBe(520)
    await chat.emulateMedia({ colorScheme: 'dark', reducedMotion: 'reduce', contrast: 'more' })
    await skip.scrollIntoViewIfNeeded()
    expect(await panel.locator('.dialog-body').evaluate(el => el.scrollWidth - el.clientWidth)).toBe(0)
    await chat.screenshot({ path: info.outputPath('quota-compact-dark.png'), scale: 'css' })
    const save = panel.getByRole('button', { name: 'Save', exact: true })
    await save.click()
    await expect(panel.getByRole('alert')).toContainText('stayed the same')
    const reviews = await hq.app.evaluate(() => (globalThis as unknown as { reviews: Electron.MessageBoxOptions[] }).reviews)
    expect(reviews[0]).toMatchObject({ defaultId: 0, cancelId: 0, detail: expect.stringMatching(/straight to a fallback account.*Backup garden/s) })
    await save.click()
    await expect(panel).toHaveCount(0)
    await open.press('Enter')
    await expect(skip).toBeChecked()
    await panel.getByRole('button', { name: 'Turn off and clear list' }).click()
    await expect(skip).not.toBeChecked()
    await chat.keyboard.press('Escape')
    await expect(panel).toHaveCount(0)
    await chat.keyboard.press('Escape')
    await expect(composer).toHaveValue('Unsent garden plan')
    expect([...primary.prompts(), ...backup.prompts()]).toHaveLength(0)
    await composer.press('Enter')
    await expect(chat.getByText('The beans go in first.')).toBeVisible()
    await composer.fill('And next?')
    await composer.press('Enter')
    await expect(chat.getByText(/Default rate limited · Fallback model/)).toBeVisible()
    expect(primary.prompts()).toHaveLength(1)
    expect(backup.prompts()).toHaveLength(1)
  } finally {
    await primary.close()
    await backup.close()
  }
})

test('Skills history from More, a pin and search compares, restores, undoes and clears without losing either draft', async ({ hq }, info) => {
  const model = await modelServer()
  try {
    const chat = await firstBot(hq, model.address)
    const draft = chat.locator('#composer')
    await draft.fill('Keep the chat draft')
    const rail = chat.locator('.place-bar')
    const more = rail.getByRole('button', { name: 'More', exact: true })
    const menu = chat.getByRole('group', { name: 'More destinations' })
    const page = chat.getByRole('dialog', { name: 'Skills', exact: true })
    const garden = page.getByRole('button', { name: /^Garden Log/ })
    const steps = page.getByLabel('Instructions')
    const open = page.getByRole('button', { name: /^Version history/ })
    const history = chat.getByRole('dialog', { name: 'Version history', exact: true })
    const compare = chat.getByRole('dialog', { name: 'Compare skill versions' })
    const first = history.getByRole('button', { name: /Saved on desktop/ }).first()
    await chat.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    await more.click()
    await menu.getByRole('button', { name: 'Skills', exact: true }).click()
    await page.getByRole('button', { name: 'New skill' }).click()
    await page.getByLabel('Name', { exact: true }).fill('Garden log')
    await page.getByLabel('When to use it').fill('Record garden work.')
    await steps.fill('List the plants.')
    await page.getByRole('button', { name: 'Create skill' }).click()
    await garden.click()
    await open.click()
    await expect(history.getByText('No earlier versions')).toBeVisible()
    await chat.keyboard.press('Escape')
    await expect(open).toBeFocused()
    await steps.fill('List the plants.\nAdd the date.')
    await page.getByRole('button', { name: 'Save', exact: true }).click()
    await expect(page.getByRole('status')).toHaveText('Saved')
    await steps.fill('Keep these unsaved steps.')
    await open.click()
    await first.click()
    await expect(compare.getByText('Would remove')).toBeVisible()
    await expect(compare.getByRole('button', { name: /Restore version/ })).toHaveCount(0)
    await chat.keyboard.press('Escape')
    await expect(history.getByRole('button', { name: 'Clear history' })).toHaveCount(0)
    await chat.keyboard.press('Escape')
    await expect(steps).toHaveValue('Keep these unsaved steps.')
    await chat.keyboard.press('Escape')
    await chat.getByRole('dialog', { name: 'Discard changes?' }).getByRole('button', { name: 'Discard', exact: true }).click()
    await expect(draft).toHaveValue('Keep the chat draft')

    const pin = rail.getByRole('button', { name: 'Skills', exact: true })
    if (!await pin.isVisible()) {
      await more.click()
      await menu.getByRole('button', { name: 'Pin Skills', exact: true }).click()
      await chat.keyboard.press('Escape')
    }
    await pin.click()
    await garden.click()
    await open.click()
    await first.press('Enter')
    const restore = compare.getByRole('button', { name: 'Restore version…' })
    await expect(restore).toBeVisible()
    await chat.screenshot({ path: info.outputPath('skill-history-light.png'), scale: 'css' })
    const frame = await hq.app.browserWindow(chat)
    const [width, height] = await frame.evaluate(w => w.getContentSize())
    await frame.evaluate(w => w.setContentSize(520, 500))
    await expect.poll(() => chat.evaluate(() => innerWidth)).toBe(520)
    await chat.emulateMedia({ colorScheme: 'dark', contrast: 'more', reducedMotion: 'reduce' })
    await expect(restore).toBeInViewport({ ratio: 1 })
    expect(await compare.locator('.dialog-body').evaluate(el => el.scrollWidth - el.clientWidth)).toBe(0)
    await chat.screenshot({ path: info.outputPath('skill-history-dark.png'), scale: 'css' })
    await frame.evaluate((w, [x, y]) => w.setContentSize(x, y), [width, height])
    await restore.press('Enter')
    const review = chat.getByRole('dialog', { name: 'Restore this skill?' })
    await expect(review.getByRole('button', { name: 'Cancel' })).toBeFocused()
    await review.getByRole('button', { name: 'Restore version' }).click()
    await history.getByRole('button', { name: 'Undo' }).click()
    await expect(history.getByText('Restore undone.')).toBeVisible()
    await chat.keyboard.press('Escape')
    await expect(steps).toHaveValue('List the plants.\nAdd the date.')
    await chat.keyboard.press('Escape')
    await expect(page).toHaveCount(0)

    await chat.getByRole('button', { name: 'Search', exact: true }).click()
    await chat.getByRole('dialog', { name: 'Search' }).getByRole('combobox').fill('Skills version history')
    await chat.getByRole('option', { name: /^Skills\b/ }).first().click()
    await garden.click()
    await open.click()
    await history.getByRole('button', { name: 'Clear history' }).click()
    await chat.getByRole('dialog', { name: 'Clear skill history?' }).getByRole('button', { name: 'Clear history' }).click()
    await expect(history.getByText('No earlier versions')).toBeVisible()
    await chat.keyboard.press('Escape')
    await expect(steps).toHaveValue('List the plants.\nAdd the date.')
    await chat.keyboard.press('Escape')
    await expect(draft).toHaveValue('Keep the chat draft')
    expect(model.prompts()).toHaveLength(0)
  } finally { await model.close() }
})
