import { test, expect } from './support/fixture'
import { gateway, openStudio } from './support/open-claw'
import { toolbox } from './support/open-claw-ui'

test('OpenClaw quick views keep direct routes and distinguish unavailable, empty, filtered and failed reads', async ({ hq }) => {
  test.setTimeout(60000)
  const studio = await gateway(false)
  try {
    studio.methods['skills.status'] = () => ({ skills: [] })
    const page = await openStudio(hq, studio, true)
    const { open } = toolbox(page)
    const settings = page.getByRole('dialog', { name: 'Settings', exact: true })
    const picker = settings.locator('.agent-top').getByLabel('OpenClaw section')
    const filter = settings.getByRole('searchbox', { name: 'Filter results' })
    const clear = settings.getByRole('button', { name: 'Clear filter' })
    for (const [name, id] of [
      ['Provider usage', 'usage'], ['Configuration editor', 'configuration'], ['Search memory', 'memory'],
    ]) {
      await open('OpenClaw ' + name)
      await expect(picker).toHaveValue(id)
      await expect(settings.getByRole('button', { name: 'Reconnect to refresh' })).toBeVisible()
      await expect(settings.getByRole('button', { name: /Try again|Reopen/ })).toHaveCount(0)
      await expect(settings.getByRole('searchbox')).toHaveCount(0)
      await page.keyboard.press('Escape')
      await expect(settings).toBeHidden()
    }
    await open('OpenClaw Agent skills')
    await expect(picker).toHaveValue('skills')
    await expect(settings.getByText('No skills listed for this agent.')).toBeVisible()
    await expect(clear).toHaveCount(0)
    studio.methods['skills.status'] = () => ({ ok: false })
    await settings.getByRole('button', { name: 'Refresh', exact: true }).click()
    await expect(settings.getByRole('alert')).toContainText('requested data')
    studio.methods['skills.status'] = () => ({ skills: [{ name: 'Proofing' }, { name: 'Layout' }] })
    await settings.getByRole('button', { name: 'Try again' }).click()
    await expect(settings.getByText('Proofing', { exact: true })).toBeVisible()
    await filter.fill('   ')
    await expect(clear).toHaveCount(0)
    await filter.fill('absent')
    await expect(settings.getByText('No matching records')).toBeVisible()
    await clear.click()
    await expect(filter).toBeFocused()
    await expect(settings.getByText('Layout', { exact: true })).toBeVisible()
    await expect(settings.getByText('Proofing', { exact: true })).toBeVisible()
  } finally {
    studio.close()
  }
})

test('OpenClaw memory search gains support on reconnect, accepts typing on arrival and returns to chat', async ({ hq }) => {
  test.setTimeout(60000)
  const studio = await gateway(false)
  try {
    const page = await openStudio(hq, studio, true)
    const { open } = toolbox(page)
    const draft = page.locator('#composer')
    await draft.fill('Keep this unsent')
    const settings = page.getByRole('dialog', { name: 'Settings', exact: true })
    const query = settings.getByRole('searchbox', { name: 'Search memory' })
    await open('OpenClaw Search memory')
    await expect(settings.getByText('Memory search isn’t available on this connection.')).toBeVisible()
    const before = studio.auth.length
    studio.methods['memory.search'] = ({ query }) => ({
      results: query === 'press' ? [{ path: 'proof.md', snippet: 'Paper sample' }] : [],
    })
    await settings.getByRole('button', { name: 'Reconnect to refresh' }).click()
    await expect(query).toBeFocused()
    expect(studio.auth.length).toBeGreaterThan(before)
    await page.keyboard.press('Escape')
    await expect(draft).toHaveValue('Keep this unsent')
    await open('OpenClaw Search memory')
    await expect(query).toBeFocused()
    await page.keyboard.type('press')
    await expect(query).toHaveValue('press')
    await expect(settings.locator('.agent-fields .section-title')).toHaveCount(0)
    expect(studio.calls.filter(({ method }) => method === 'memory.search')).toHaveLength(0)
    const submit = settings.getByRole('button', { name: 'Search', exact: true })
    await expect(submit).toBeInViewport({ ratio: 1 })
    const inputBox = (await query.boundingBox())!
    const actionBox = (await submit.boundingBox())!
    expect(Math.abs(inputBox.y - actionBox.y)).toBeLessThan(2)
    await query.press('Enter')
    await expect(settings.getByText('Paper sample')).toBeVisible()
    await expect(settings.getByText('Results for “press”')).toBeVisible()
    await query.fill('other')
    await query.press('Enter')
    await expect(settings.getByText('No matching memories. Try another word or phrase.')).toBeVisible()
    await expect(settings.getByText('Paper sample')).toHaveCount(0)
    await query.press('Escape')
    await expect(settings).toBeHidden()
    await expect(draft).toHaveValue('Keep this unsent')
    await expect(page.locator('#composer:focus, button[aria-label="Search"]:focus')).toHaveCount(1)
    expect(studio.calls.filter(({ method }) => method === 'chat.send')).toHaveLength(0)
  } finally {
    studio.close()
  }
})

test('compact OpenClaw headings keep the native picker, history, pause and refresh reachable', async ({ hq }) => {
  const studio = await gateway(false)
  try {
    studio.methods['approval.history'] = () => ({ items: [] })
    const page = await openStudio(hq, studio, true)
    const { open } = toolbox(page)
    await page.emulateMedia({ colorScheme: 'light', contrast: 'more', reducedMotion: 'reduce' })
    await page.evaluate(() => { document.documentElement.dataset.uiScale = 'largest' })
    await open('OpenClaw Pending approvals')
    const picker = page.locator('.claw-title').getByLabel('OpenClaw section')
    await expect(picker).toHaveValue('decisions')
    await expect(page.getByText('Current approvals can’t be checked on this connection.')).toBeVisible()
    await page.locator('.claw-item').getByText('Approval history').click()
    await expect(page.getByText('No decisions yet')).toBeVisible()
    await page.keyboard.press('Escape')
    await open('OpenClaw Questions')
    await expect(picker).toHaveValue('questions')
    await expect(page.getByText('This connection can’t check for questions.')).toBeVisible()
    studio.methods['question.list'] = () => ({ questions: [] })
    await page.getByRole('button', { name: 'Reconnect to refresh' }).click()
    await expect(page.getByText('No questions waiting')).toBeVisible()
    await page.getByRole('button', { name: 'Pause updates' }).click()
    await expect(page.getByRole('button', { name: 'Resume updates' })).toBeVisible()
    await expect(page.getByRole('button', { name: 'Refresh OpenClaw view' })).toBeVisible()
    await page.keyboard.press('Escape')
    await open('OpenClaw Gateway diagnostics')
    await expect(picker).toHaveValue('diagnostics')
    await expect(page.locator('.agent-top h2')).toHaveText('Debug & Logs')
    await expect(page.locator('.claw-head select')).toHaveCount(0)
    await expect(picker).toBeEnabled()
    await picker.focus()
    await expect(picker).toBeFocused()
    await picker.selectOption('memorySettings')
    await expect(page.locator('.agent-top h2')).toHaveText('Memory settings and search')
    await expect(picker).toBeInViewport({ ratio: 1 })
    expect(await page.locator('.agent-top').evaluate((el) => el.scrollWidth - el.clientWidth)).toBeLessThan(2)
    await page.locator('.agent-top').getByRole('button', { name: 'Go back', exact: true }).click()
    await expect(picker).toHaveValue('diagnostics')
  } finally {
    studio.close()
  }
})

test('OpenClaw management reviews a private provider key and changes speech, search and approvals in scope', async ({
  hq,
}, info) => {
  test.skip(process.platform === 'linux')
  test.setTimeout(45000)
  const studio = await gateway(false)
  try {
    let phrases = ['Hey studio']
    Object.assign(studio.methods, {
      'config.get': () => ({
        sourceConfig: { agents: { defaults: { model: { primary: 'studio/ink' } } } },
        hash: 'v1',
      }),
      'config.patch': () => ({ ok: true, hash: 'v2' }),
      'models.authStatus': () => ({
        providers: [{ provider: 'studio', displayName: 'Studio AI', status: 'ready' }],
      }),
      'models.authSetApiKey': () => ({ ok: true }),
      'webSearch.status': () => ({
        provider: 'studio',
        providers: [{ id: 'studio', available: true }],
        enabled: true,
        route: { kind: 'managed', testable: true },
      }),
      'webSearch.test': () => ({
        status: 'ok',
        results: [{ title: 'Ink catalog', url: 'https://example.org/ink' }],
      }),
      'tts.status': () => ({ provider: 'studio', auto: 'off' }),
      'voicewake.get': () => ({ triggers: phrases }),
      'voicewake.set': ({ triggers }: { triggers: string[] }) => {
        phrases = triggers
        return { triggers }
      },
      'exec.approvals.get': () => ({
        exists: true,
        hash: 'p1',
        file: { defaults: { ask: 'on-miss' }, agents: { maple: { allowlist: [] } } },
      }),
      'exec.approvals.set': () => ({ ok: true }),
      'exec.approval.list': () => ({
        items: [
          { id: 'cmd1', request: { command: 'print sample' }, allowedDecisions: ['deny', 'allow-once'] },
        ],
      }),
    })
    const page = await openStudio(hq, studio, true)
    const called = (name: string) => studio.calls.filter((c) => c.method === name)
    const button = (name: string) => page.getByRole('button', { name, exact: true })
    const click = (name: string) => button(name).click()
    const view = (section: string) => page.getByLabel('OpenClaw section').selectOption(section)
    expect(studio.auth[0].scopes).toContain('operator.admin')
    await click('Search')
    const search = page.getByRole('dialog', { name: 'Search' }).getByRole('combobox')
    await search.fill('Model providers')
    await search.press('Enter')
    await expect(page.locator('.claw-item').getByText('Studio AI', { exact: true })).toBeVisible()
    await page.screenshot({ path: info.outputPath('providers.png') })
    await click('Set API key')
    const secret = page.getByLabel('Provider API key')
    await secret.fill('fictional-secret')
    await secret.press('Enter')
    await expect(page.getByText('Provided privately')).toBeVisible()
    expect(await page.locator('body').textContent()).not.toContain('fictional-secret')
    expect(called('models.authSetApiKey')).toHaveLength(0)
    await click('Set API key')
    await expect
      .poll(() => called('models.authSetApiKey')[0]?.params)
      .toEqual({ agentId: 'main', provider: 'studio', apiKey: 'fictional-secret' })
    await expect(page.getByText('Provider key submitted.')).toBeVisible()
    await view('speech')
    await click('Edit wake words')
    await page.getByLabel('Wake phrases').fill('Hello studio\nStart a chat')
    await click('Review changes')
    await click('Edit wake words')
    await expect.poll(() => phrases).toEqual(['Hello studio', 'Start a chat'])
    await view('search')
    await click('Test search')
    await page.getByLabel('Search query').fill('Blue ink')
    await click('Review changes')
    await click('Test search')
    await expect(page.getByText('Ink catalog')).toBeVisible()
    await expect
      .poll(() => called('webSearch.test')[0]?.params)
      .toEqual({ agentId: 'main', query: 'Blue ink' })
    await view('approvals')
    await click('Edit approval rules')
    await page.getByLabel('Ask before running').selectOption('always')
    await click('Review changes')
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
    await page.screenshot({ path: info.outputPath('policy.png') })
    await click('Edit approval rules')
    await expect
      .poll(() => called('exec.approvals.set')[0]?.params)
      .toMatchObject({
        baseHash: 'p1',
        file: { defaults: { ask: 'always' }, agents: { maple: { allowlist: [] } } },
      })
    await view('decisions')
    await expect(button('Always allow')).toHaveCount(0)
    await expect(button('Deny')).toHaveCount(0)
    await expect(page.getByText(/Respond in OpenClaw/).first()).toBeVisible()
    expect(called('approval.resolve')).toHaveLength(0)
  } finally {
    studio.close()
  }
})
