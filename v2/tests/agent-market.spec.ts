import type { ElectronApplication } from '@playwright/test'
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

async function fixture(app: ElectronApplication, older = false) {
  return app.evaluateHandle(
    (_, { entries, older }) => {
      const next = globalThis.fetch
      const writes: unknown[] = []
      globalThis.fetch = async (input, init) => {
        const url = new URL(input instanceof Request ? input.url : String(input))
        if (url.hostname === 'nousresearch.github.io') {
          if (url.pathname.endsWith('/agents.json')) return Response.json(entries)
          if (url.pathname.endsWith('/paper-trail.webp'))
            return new Response(
              Buffer.from('UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA', 'base64'),
            )
          return new Response(null, { status: 404 })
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
        if (older) return new Response(null, { status: 404 })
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
    { entries, older },
  )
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
