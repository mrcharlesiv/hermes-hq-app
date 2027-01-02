import type { ElectronApplication, Page } from '@playwright/test'
import pins from '../src/shared/agentInstructions.json' with { type: 'json' }
import { answer, asked } from './support/answer'
import { expect, jasper, test } from './support/fixture'
import { allGateways, archive } from './support/allGatewayPages'

const entries = [
  {
    name: 'paper-trail',
    title: 'Paper Trail',
    description: 'Compare two papers and find the sources they share.',
    category: 'research',
    tier: 'community',
    maintainer: 'Wren',
    toolsets: ['web', 'file'],
    version: '1.2.0',
    job: 'I trace claims to their sources.',
    notMyJob: 'I leave private folders alone.',
    playbooks: [{ name: 'compare', title: 'Compare notes' }],
    bundled: true,
    starters: [{ label: 'Start a review', prompt: 'Which sources overlap?' }],
    routines: [{ name: 'Research digest', schedule: '0 9 * * 1', deliver: 'inbox' }],
    connectors: [{ name: 'Mail', required: false }],
    instructions: 'Share two papers to begin.',
  },
  ...[
    ['Proof Studio', 'design', 'Check a print proof before sending it to the studio.'],
    ['Field Notes', 'research', 'Turn field recordings into a searchable notebook.'],
    ['Briefing Room', 'work', 'Gather decisions, open questions and next steps from a meeting.'],
    ['Sky Journal', 'everyday', 'Plan a night under the stars around local conditions.'],
    ['Garden Almanac', 'everyday', 'Organize the planting calendar and keep a log of what grew.'],
    ['Lesson Plan', 'learning', 'Practice a subject in short daily sessions with examples.'],
  ].map(([title, category, description]) => ({
    name: title.toLowerCase().replaceAll(' ', '-'),
    title,
    category,
    description,
    bundled: true,
    version: '1.0.0',
    maintainer: 'Example Studio',
    tier: 'official',
    toolsets: ['memory'],
  })),
]

const bundled = {
  ...entries[0],
  title: 'Reading Club',
  name: 'study-coach',
  version: pins.agents['study-coach'].version,
  tier: pins.agents['study-coach'].tier,
}
async function fixture(app: ElectronApplication, older = false, status = 404) {
  return app.evaluateHandle(
    (_, { entries, bundled, older, status }) => {
      const next = globalThis.fetch
      const writes: unknown[] = []
      globalThis.fetch = async (input, init) => {
        const url = new URL(input instanceof Request ? input.url : String(input))
        if (url.hostname === 'nousresearch.github.io') {
          if (url.pathname.endsWith('/agents.json')) return Response.json([...entries, bundled])
          if (url.pathname.endsWith('/paper-trail.webp'))
            return new Response(
              Buffer.from('UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA', 'base64'),
            )
          return new Response(null, { status: 404 })
        }
        if (url.hostname === 'raw.githubusercontent.com') {
          writes.push(url.pathname)
          return new Response('Unverified content')
        }
        if (url.pathname === '/api/hermes/update/check')
          return Response.json({
            update_available: true,
            can_apply: true,
            current_version: '1.0.0',
            source_version: '1.1.0',
          })
        if (url.pathname === '/api/hermes/update/active-work')
          return Response.json({ count: 0, active_work: [] })
        if (url.pathname === '/api/hermes/update') {
          writes.push('update')
          return new Response(null, { status: 400 })
        }
        if (url.pathname === '/api/profiles/catalog/setup')
          return Response.json({
            id: url.searchParams.get('id'),
            name: url.searchParams.get('name'),
            plugins: [],
            requirements: [],
            toolsets: ['web', 'file', 'terminal'],
          })
        if (url.pathname !== '/api/profiles/catalog') return next(input, init)
        if (older) return new Response(null, { status })
        if (init?.method === 'POST') {
          const body = JSON.parse(String(init.body))
          writes.push({ body, profile: url.searchParams.get('profile'), origin: url.origin })
          return Response.json({ name: body.name, warnings: [] })
        }
        return Response.json({
          entries,
          installed: [
            {
              id: 'field-notes',
              name: 'atlas',
              version: '1.0.0',
              starters: [{ label: 'Organize notes', prompt: 'Help me organize my notes.' }],
            },
          ],
        })
      }
      return writes
    },
    { entries, bundled, older, status },
  )
}

async function agents(page: Page) {
  await page.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
  await page.getByRole('button', { name: 'Agents', exact: true }).click()
  return page.getByRole('dialog', { name: 'Agents', exact: true })
}

test('Agents has its own Quick Action, opens the first match from either field and protects both drafts', async ({
  hq: { app, page, server, resize },
}, info) => {
  const writes = await fixture(app)
  await jasper(page)
  const composer = page.locator('#composer')
  await composer.fill('Keep with Jasper')
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  const settings = page.getByRole('dialog', { name: 'Settings', exact: true })
  await settings.getByRole('button', { name: 'Appearance', exact: true }).click()
  await settings.getByLabel('Show Quick Action Field', { exact: true }).click()
  await expect(settings.getByLabel('Agents quick action', { exact: true })).toHaveValue('search')
  await settings.getByLabel('Connect Apps quick action', { exact: true }).selectOption('hidden')
  await page.keyboard.press('Escape')
  const dialog = await agents(page)
  const toolbar = dialog.getByLabel('Search agents, tools and authors')
  const quick = dialog.getByRole('searchbox', { name: 'Search Agents', exact: true })
  await quick.fill('research')
  await expect(toolbar).toHaveValue('research')
  await expect(dialog.locator('[data-first-match]')).toContainText('Field Notes')
  await quick.press('Shift+Enter')
  await quick.dispatchEvent('keydown', { key: 'Enter', isComposing: true })
  await expect(quick).toBeFocused()
  await quick.press('Enter')
  await expect(dialog.getByRole('heading', { name: 'Field Notes' })).toBeVisible()
  await expect(dialog.locator('.page-action-field')).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(quick).toHaveValue('research')
  await expect(dialog.locator('[data-agent="field-notes"]')).toBeFocused()
  await quick.press('Escape')
  await expect(toolbar).toHaveValue('')
  await toolbar.fill('Wren')
  await toolbar.dispatchEvent('keydown', { key: 'Enter', isComposing: true })
  await expect(quick).toHaveValue('Wren')
  await resize(520, 500)
  await dialog.screenshot({ path: info.outputPath('quick-field-compact.png'), scale: 'css' })
  await toolbar.press('Enter')
  await expect(dialog.getByRole('heading', { name: 'Paper Trail' })).toBeVisible()
  await page.keyboard.press('Escape')
  const mode = (choice: string) =>
    page.evaluate((choice) => {
      const key = 'hq.pageQuickAction.market-agents'
      localStorage.setItem(key, choice)
      window.dispatchEvent(new StorageEvent('storage', { key }))
    }, choice)
  await mode('hidden')
  await expect(dialog.locator('.page-action-field')).toHaveCount(0)
  await expect(toolbar).toHaveValue('Wren')
  await mode('chat')
  const chat = dialog.getByLabel('Chat with Hermes')
  await chat.fill('Draft for the Main Bot')
  await mode('search')
  await expect(quick).toHaveValue('Wren')
  await mode('chat')
  await expect(chat).toHaveValue('Draft for the Main Bot')
  await chat.press('Enter')
  await expect(dialog).toBeHidden()
  await expect(composer).toHaveValue('Draft for the Main Bot')
  await resize(1440, 900)
  await jasper(page)
  await expect(composer).toHaveValue('Keep with Jasper')
  await agents(page)
  await chat.fill('Keep this other draft too')
  await chat.press('Enter')
  await expect(chat).toHaveValue('Keep this other draft too')
  await dialog.getByRole('button', { name: 'Close dialog' }).click()
  await page.locator('.bot-button[data-profile="default"]').click()
  await expect(composer).toHaveValue('Draft for the Main Bot')
  await agents(page)
  await expect(chat).toHaveValue('Keep this other draft too')
  expect(await writes.jsonValue()).toEqual([])
  expect(server.calls.some((c) => c.method === 'prompt.submit')).toBe(false)
})

test('Update Hermes keeps the selected listing and retries only the catalog on return', async ({
  hq: { app, page, server },
}) => {
  const writes = await fixture(app, true)
  await jasper(page)
  await page.locator('#composer').fill('Keep this through the update')
  const dialog = await agents(page)
  const update = dialog.getByRole('button', { name: 'Update Hermes', exact: true })
  await expect(update).toBeVisible()
  await dialog.getByRole('searchbox').fill('Paper')
  await dialog.locator('[data-agent="paper-trail"]').click()
  await expect(dialog.getByRole('button', { name: 'Add with instructions only' })).toHaveCount(0)
  await update.click()
  const sheet = page.getByRole('dialog', { name: 'Update Hermes', exact: true })
  await expect(sheet.getByRole('button', { name: 'Update', exact: true })).toBeVisible()
  const modern = await fixture(app)
  await sheet.getByRole('button', { name: 'Not Now' }).click()
  await expect(dialog.getByRole('heading', { name: 'Paper Trail' })).toBeVisible()
  await expect(dialog.getByRole('button', { name: 'Review and add' })).toBeVisible()
  await expect(update).toHaveCount(0)
  await expect(dialog.getByRole('button', { name: 'Back to Agents' })).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(dialog.getByRole('searchbox')).toHaveValue('Paper')
  await dialog.getByRole('button', { name: 'Close dialog' }).click()
  await expect(page.locator('#composer')).toHaveValue('Keep this through the update')
  expect(await writes.jsonValue()).toEqual([])
  expect(await modern.jsonValue()).toEqual([])
  expect(server.calls.some((c) => c.method === 'profiles.create')).toBe(false)
})

test('instructions require an explicit, verified review and separate approval, without a package receipt', async ({
  hq: { app, page, server, resize },
}, info) => {
  const requests = await fixture(app, true)
  await jasper(page)
  await page.locator('#composer').fill('Keep my conversation')
  const dialog = await agents(page)
  await dialog.locator('[data-agent="study-coach"]').click()
  const label = 'Add with instructions only'
  const open = dialog.getByRole('button', { name: label })
  await expect(open).toBeVisible()
  expect(await requests.jsonValue()).toEqual([])
  await open.click()
  const review = page.getByRole('dialog', { name: label })
  await expect(review.getByRole('alert')).toContainText('Couldn’t verify')
  await expect(review).not.toContainText('Unverified content')
  await expect(review.getByRole('button', { name: 'Create Bot' })).toBeDisabled()
  expect(await requests.jsonValue()).toEqual([
    `/NousResearch/hermes-agent/${pins.revision}/agent-catalog/bundled/study-coach/SOUL.md`,
  ])
  await page.keyboard.press('Escape')
  await expect(open).toBeFocused()
  // The main-process tests verify the bytes and RPC with a fictional pin. Exercise
  // the renderer's successful handoff with those two IPC replies here.
  const soul = '# Read carefully\n\n' + 'Consider <b>both</b> arguments.\n'.repeat(120) + 'Last line.\n'
  await answer(app, page, 'reviewAgentInstructions', { review: 'checked', soul })
  await answer(app, page, 'addWithAgentInstructions', { name: 'ivy' })
  await open.click()
  await expect(review).toContainText('gateway’s default tools')
  await expect(review).toContainText('No playbooks, routines or connections')
  await expect(review.locator('pre')).toHaveJSProperty('textContent', soul)
  await expect(review.locator('pre b')).toHaveCount(0)
  await review.getByRole('button', { name: 'Cancel' }).click()
  expect(await asked(app, 'addWithAgentInstructions')).toEqual([])
  await resize(520, 500)
  await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce', contrast: 'more' })
  await expect(open).toBeInViewport()
  await dialog.screenshot({ path: info.outputPath('older-detail.png'), scale: 'css' })
  await open.click()
  await expect(review.locator('pre')).toBeVisible()
  await review.screenshot({ path: info.outputPath('instructions.png'), scale: 'css' })
  await review.getByLabel('Bot handle').fill('ivy')
  await review.getByRole('button', { name: 'Create Bot' }).click()
  await expect(dialog.getByRole('status')).toHaveText('Created @ivy with instructions only.')
  expect(await asked(app, 'addWithAgentInstructions')).toEqual([
    { profile: 'jasper', id: bundled.name, name: 'ivy', version: bundled.version, review: 'checked' },
  ])
  await expect(dialog.getByText('Your Bots')).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(dialog.locator('[data-agent="study-coach"]')).not.toContainText('Added')
  await page.keyboard.press('Escape')
  await expect(page.locator('#composer')).toHaveValue('Keep my conversation')
  expect(server.calls.some((c) => c.method === 'prompt.submit')).toBe(false)
})

for (const access of ['read-only', 'offline'] as const) {
  test(`public listings cannot update or add instructions when the gateway is ${access}`, async ({
    hq: { app, page },
  }) => {
    const writes = await fixture(app, true, access === 'offline' ? 503 : 404)
    await jasper(page)
    if (access === 'read-only') {
      await page.evaluate(() => window.hq.call('gatewayReadOnly', { enabled: true }))
      await page.reload()
      await expect(page.locator('.chat-title')).toContainText('Jasper')
    }
    const dialog = await agents(page)
    await dialog.locator('[data-agent="study-coach"]').click()
    await expect(dialog.getByRole('heading', { name: bundled.title })).toBeVisible()
    await expect(
      dialog.getByRole('button', { name: /Update Hermes|Add with instructions|Review and add/ }),
    ).toHaveCount(0)
    await expect(
      page.evaluate(
        ({ id, version }) => window.hq.call('reviewAgentInstructions', { profile: 'jasper', id, version }),
        { id: bundled.name, version: bundled.version },
      ),
    ).rejects.toThrow(access === 'read-only' ? /Read-only/ : /gateway changed/)
    expect(await writes.jsonValue()).toEqual([])
  })
}
test('Agents filters the illustrated catalog, reviews a separate copy and leaves the chat draft intact', async ({
  hq: { app, page, resize, server },
}, info) => {
  const writes = await fixture(app)
  await jasper(page)
  await resize(1440, 900)
  await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
  await page.locator('#composer').fill('Keep my notes')
  await page.getByRole('button', { name: 'More', exact: true }).first().click()
  await page.getByRole('button', { name: 'Agents', exact: true }).click()
  const dialog = page.getByRole('dialog', { name: 'Agents', exact: true })
  const search = dialog.getByRole('searchbox')
  await expect(search).toBeFocused()
  const cards = dialog.locator('[data-agent]')
  await expect(cards).toHaveCount(entries.length)
  await expect(dialog.locator('[data-agent="paper-trail"] img')).toHaveJSProperty('naturalWidth', 1)
  await dialog.screenshot({ path: info.outputPath('catalog.png'), scale: 'css' })
  await dialog.getByRole('button', { name: 'Added', exact: true }).click()
  await expect(cards).toHaveCount(1)
  await expect(cards).toContainText('Field Notes')
  await cards.first().click()
  await expect(dialog.getByRole('button', { name: 'Open chat' })).toBeVisible()
  await expect(dialog.getByText(/Current tools · web/)).toBeVisible()
  await dialog.getByRole('button', { name: 'Back to Agents' }).click()
  await dialog.getByRole('button', { name: 'Added', exact: true }).click()
  await dialog.getByLabel('Agent category').selectOption('research')
  await expect(cards).toHaveCount(2)
  await search.fill('Wren mail')
  await expect(cards).toHaveCount(1)
  await cards.first().click()
  await expect(dialog.getByText('web · file · terminal')).toBeVisible()
  for (const text of [
    'Which sources overlap?',
    'Routines · Start paused',
    'Compare notes',
    'Mail · Connector · Optional',
  ])
    await expect(dialog.getByText(text)).toBeVisible()
  await dialog.screenshot({ path: info.outputPath('details.png'), scale: 'css' })
  await page.keyboard.press('Escape')
  await expect(search).toHaveValue('Wren mail')
  await expect(cards.first()).toBeFocused()
  await search.fill('Missing')
  await dialog.getByRole('button', { name: 'Clear filters' }).click()
  await expect(cards).toHaveCount(entries.length)
  await resize(520, 500)
  await page.emulateMedia({ colorScheme: 'dark', contrast: 'more', reducedMotion: 'reduce' })
  await dialog.screenshot({ path: info.outputPath('compact.png'), scale: 'css' })
  await dialog.getByRole('button', { name: /Paper Trail/ }).click()
  const review = dialog.getByRole('button', { name: 'Review and add' })
  await review.click()
  const add = page.getByRole('dialog', { name: 'Add agent' })
  await add.getByRole('button', { name: 'Cancel' }).click()
  await expect(add).toHaveCount(0)
  expect(await writes.jsonValue()).toEqual([])
  await review.click()
  await add.getByLabel('Bot handle').fill('atlas')
  await expect(add.getByRole('button', { name: 'Add agent' })).toBeDisabled()
  await add.getByLabel('Bot handle').fill('ivy')
  await add.screenshot({ path: info.outputPath('review.png'), scale: 'css' })
  await add.getByRole('button', { name: 'Add agent' }).click()
  await expect(dialog.getByText('Added @ivy')).toBeVisible()
  expect(await writes.jsonValue()).toEqual([
    {
      origin: expect.any(String),
      profile: 'jasper',
      body: {
        id: 'paper-trail',
        name: 'ivy',
        expected_version: '1.2.0',
        display_name: 'Paper Trail',
      },
    },
  ])
  await page.keyboard.press('Escape')
  await page.keyboard.press('Escape')
  await expect(page.locator('#composer')).toHaveValue('Keep my notes')
  expect(server.calls.some((c) => c.method === 'prompt.submit')).toBe(false)
})

test('Agents keeps installs and chat on the page owner with duplicate Bot handles', async ({
  hq: { app, page, server },
}) => {
  await jasper(page)
  const peer = await archive(app, page)
  try {
    const writes = await fixture(app)
    const submissions = () => [server, peer.fixture].map((s) =>
      s.calls.filter((q) => q.method === 'prompt.submit').map((q) => [q.profile, q.params.text]),
    )
    for (const [index, owner] of [page, peer.remote].entries()) {
      await allGateways(owner, true)
      await expect(owner.locator('#bot-list').getByRole('button', { name: /^Atlas · / })).toHaveCount(2)
      const open = async () => {
        await owner.getByRole('button', { name: 'More', exact: true }).first().click()
        await owner.getByRole('button', { name: 'Agents', exact: true }).click()
        return owner.getByRole('dialog', { name: 'Agents', exact: true })
      }
      const dialog = await open()
      await dialog.locator('[data-agent="paper-trail"]').click()
      await dialog.getByRole('button', { name: 'Review and add' }).click()
      const review = owner.getByRole('dialog', { name: 'Add agent' })
      await review.getByLabel('Bot handle').fill('ivy')
      await review.getByRole('button', { name: 'Add agent' }).click()
      await expect(dialog.getByText('Added @ivy')).toBeVisible()
      const installs = await writes.jsonValue() as { origin: string; profile: string }[]
      expect(installs).toHaveLength(index + 1)
      expect(installs[index].profile).toBe('jasper')
      expect(installs[index].origin === peer.base).toBe(index === 1)
      await dialog.getByRole('button', { name: 'Back to Agents' }).click()
      await dialog.locator('[data-agent="field-notes"]').click()
      await dialog.getByRole('button', { name: 'Open chat' }).click()
      await expect(owner.locator('.chat-title:visible')).toContainText('Atlas')
      await owner.locator('#composer').fill(`Review ${index}`)
      await owner.locator('#composer').press('Enter')
      await expect.poll(submissions).toEqual([[['atlas', 'Review 0']], index ? [['atlas', 'Review 1']] : []])
    }
  } finally {
    peer.close()
  }
})

test('on an older gateway the Hermes agent link opens a public preview without an install action', async ({
  hq: { app, page },
}) => {
  test.skip(process.platform !== 'darwin', 'Mac install link')
  const writes = await fixture(app, true)
  await jasper(page)
  await app.evaluate(({ app }) =>
    app.emit(
      'open-url',
      { preventDefault() {} } as Electron.Event,
      'hermes://agent/install?catalog=paper-trail',
    ),
  )
  const dialog = page.getByRole('dialog', { name: 'Agents', exact: true })
  await expect(dialog.getByRole('heading', { name: 'Paper Trail' })).toBeVisible()
  await expect(dialog.getByText(/Update Hermes to add agents/)).toBeVisible()
  await expect(dialog.getByRole('button', { name: 'Review and add' })).toHaveCount(0)
  await dialog.getByRole('button', { name: 'Back to Agents' }).click()
  await expect(dialog.getByRole('searchbox')).toBeFocused()
  expect(await writes.jsonValue()).toEqual([])
})

test('an installed copy opens a starter as an unsent draft on its own profile', async ({
  hq: { app, page, server },
}) => {
  await fixture(app)
  await jasper(page)
  await page.locator('#composer').fill('Keep this draft with Jasper')
  await page.getByRole('button', { name: 'More', exact: true }).first().click()
  await page.getByRole('button', { name: 'Agents', exact: true }).click()
  const dialog = page.getByRole('dialog', { name: 'Agents', exact: true })
  await dialog.locator('[data-agent="field-notes"]').click()
  await dialog.getByRole('button', { name: 'Draft with @atlas' }).click()
  await page.keyboard.press('Escape')
  await expect(dialog.getByRole('heading', { name: 'Field Notes' })).toBeVisible()
  await dialog.getByRole('button', { name: 'Draft with @atlas' }).click()
  await page.getByRole('menuitem', { name: /Organize notes/ }).click()
  await expect(page.locator('#composer')).toHaveValue('Help me organize my notes.')
  await expect(page.locator('.chat-title')).toContainText('Atlas')
  await jasper(page)
  await expect(page.locator('#composer')).toHaveValue('Keep this draft with Jasper')
  expect(server.calls.some((c) => c.method === 'prompt.submit')).toBe(false)
})

test('read-only Hermes shows agent details and refuses direct install calls', async ({
  hq: { app, page },
}) => {
  const writes = await fixture(app)
  await jasper(page)
  await page.evaluate(() => window.hq.call('gatewayReadOnly', { enabled: true }))
  await page.reload()
  await expect(page.locator('.chat-title')).toContainText('Jasper')
  await page.getByRole('button', { name: 'More', exact: true }).first().click()
  await page.getByRole('button', { name: 'Agents', exact: true }).click()
  const dialog = page.getByRole('dialog', { name: 'Agents', exact: true })
  await dialog.locator('[data-agent="paper-trail"]').click()
  await expect(dialog.getByText(/Read-only gateway/)).toBeVisible()
  await expect(dialog.getByRole('heading', { name: 'Paper Trail' })).toBeVisible()
  await expect(dialog.getByRole('button', { name: 'Review and add' })).toHaveCount(0)
  await expect(
    page.evaluate(() =>
      window.hq.call('addMarketAgent', {
        id: 'paper-trail',
        name: 'ivy',
        profile: 'jasper',
        version: '1.2.0',
        sha: '',
      }),
    ),
  ).rejects.toThrow(/Read-only/)
  expect(await writes.jsonValue()).toEqual([])
})
