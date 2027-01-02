import type { ElectronApplication, Page } from '@playwright/test'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { expect, test } from './support/fixture'

// Team changes, messaging setup and workflow deletion ask before anything is lost. The host's answers are fixtures here.
test.use({ gatewayOffline: true, withAgent: true })

async function garden() {
  const server = createServer((request, response) => {
    request.resume().on('end', () => {
      if (request.url!.endsWith('/models')) return response.end(JSON.stringify({ object: 'list', data: [{ id: 'garden-7b', object: 'model' }] }))
      response.setHeader('content-type', 'text/event-stream')
      response.write('data: ' + JSON.stringify({ choices: [{ index: 0, delta: { content: 'The beans go in first.' }, finish_reason: null }] }) + '\n\n')
      response.write('data: ' + JSON.stringify({ choices: [{ index: 0, delta: {}, finish_reason: 'stop' }] }) + '\n\n')
      response.end('data: [DONE]\n\n')
    })
  })
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve))
  return {
    address: `http://127.0.0.1:${(server.address() as AddressInfo).port}/v1`,
    close: () => new Promise<void>(resolve => { server.closeAllConnections(); server.close(() => resolve()) }),
  }
}
async function otto({ app, page }: { app: ElectronApplication; page: Page }, address: string) {
  await page.getByRole('button', { name: /^Run Bots on this/ }).click()
  const setup = page.getByRole('dialog', { name: /^Run Bots on this/ })
  const all = setup.getByRole('button', { name: 'All choices' })
  const custom = setup.getByRole('button', { name: /^Custom address/ })
  await expect(all.or(custom)).toBeVisible()
  if (await all.isVisible()) await all.click()
  await custom.click()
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
type Asked = Record<string, any>
/** Answers the named host actions from a fixture and records them. Everything else stays real. */
const fake = (app: ElectronApplication, seed: Asked) => app.evaluate(({ ipcMain }, seed) => {
  const main = ipcMain as unknown as { _invokeHandlers: Map<string, (event: unknown, ...args: any[]) => unknown> }
  const real = main._invokeHandlers.get('hq:call')!
  const fixture = Object.assign(globalThis as any, { fixture: { ...seed, asked: [] } }).fixture
  main._invokeHandlers.set('hq:call', async (event, ...args) => {
    const q = args[1]
    if (args[0] === 'external') { fixture.asked.push({ action: 'external' }); return }
    if (args[0] !== 'hqHost') return real(event, ...args)
    if (q.action === 'team' && fixture.team) return { team: fixture.team }
    if (q.action === 'teamMembers' && fixture.team) {
      fixture.asked.push(q)
      if (fixture.refuse) { const words = fixture.refuse; fixture.refuse = ''; throw Error(words) }
      fixture.team = { ...fixture.team, revision: 'next', members: q.members, tasks: fixture.team.tasks.map((t: any) => ({ ...t, status: 'stopped' })) }
      return { team: fixture.team }
    }
    if (q.action === 'channelStatus' && fixture.channels) return { channels: fixture.channels }
    if (q.action === 'channelChange' && fixture.channels) {
      fixture.asked.push(q.change)
      if (q.change.action === 'install') return { channels: { ...fixture.channels, url: 'https://slack.com/oauth/v2/authorize?state=fixture' } }
      return { channelProblem: fixture.problems.shift() }
    }
    return real(event, ...args)
  })
}, seed)
const asked = (app: ElectronApplication) => app.evaluate(() => (globalThis as any).fixture.asked as Asked[])

test('a team change waits for one review, and Cancel leaves the work running', async ({ hq }) => {
  const model = await garden()
  try {
    const chat = await otto(hq, model.address)
    await chat.locator('#composer').fill('What do I plant first?')
    await chat.keyboard.press('Enter')
    await expect(chat.getByText('The beans go in first.')).toBeVisible()
    const bot = (id: string, name: string) => ({ id, name, model: 'garden-7b', available: true })
    await fake(hq.app, { refuse: 'A new assignment started. Review the team change again.', team: {
      revision: 'first', lead: 'otto', editable: true, members: ['ivy'], bots: [bot('otto', 'Otto'), bot('ivy', 'Ivy'), bot('wren', 'Wren')],
      tasks: [{ id: 't1', bot: 'ivy', name: 'Ivy', goal: 'Compare beans', status: 'working' }],
    } })
    await chat.getByRole('button', { name: 'Chat actions' }).click()
    await chat.getByRole('menuitem', { name: 'Team chat' }).click()
    const team = chat.getByRole('dialog', { name: 'Team chat', exact: true })
    const wren = team.getByRole('switch', { name: /^Wren/ })
    await wren.click()
    await team.getByRole('switch', { name: /^Ivy/ }).click()
    await expect(team.getByRole('button', { name: 'Ask the team' })).toBeDisabled()
    expect(await asked(hq.app)).toEqual([])

    await team.getByRole('button', { name: 'Review changes' }).click()
    const review = chat.getByRole('dialog', { name: 'Change the team in Otto?' })
    await expect(review.getByText('Add Wren')).toBeVisible()
    await expect(review.getByText('Remove Ivy')).toBeVisible()
    await expect(review.getByText('This stops 1 assignment')).toBeVisible()
    await expect(review.getByText('Compare beans')).toBeVisible()
    await expect(review.getByRole('button', { name: 'Cancel' })).toBeFocused()
    await expect(review.getByRole('button', { name: 'Stop work and change team' })).toHaveClass(/danger/)
    await chat.keyboard.press('Enter')
    await expect(review).toHaveCount(0)
    expect(await asked(hq.app)).toEqual([])
    await expect(wren).toBeChecked()

    await chat.keyboard.press('Escape')
    const leave = chat.getByRole('dialog', { name: 'Discard changes to Team chat?' })
    await expect(leave.getByRole('button', { name: 'Keep editing' })).toBeFocused()
    await chat.keyboard.press('Escape')
    await expect(leave).toHaveCount(0)
    await expect(wren).toBeChecked()

    // Work that began during the review is refused. The switches stay for a new review.
    await team.getByRole('button', { name: 'Review changes' }).click()
    await review.getByRole('button', { name: 'Stop work and change team' }).click()
    await expect(team.getByRole('alert')).toContainText('A new assignment started')
    await expect(wren).toBeChecked()
    await team.getByRole('button', { name: 'Review changes' }).click()
    await review.getByRole('button', { name: 'Stop work and change team' }).click()
    await expect(team.getByRole('button', { name: 'Review changes' })).toHaveCount(0)
    expect((await asked(hq.app)).at(-1)).toMatchObject({ revision: 'first', members: ['wren'], active: ['t1'] })
    await chat.keyboard.press('Escape')
    await expect(team).toHaveCount(0)
  } finally { await model.close() }
})

test('Slack setup keeps what was typed while the sign-in works, and asks before it is dropped', async ({ hq }) => {
  const model = await garden()
  try {
    const chat = await otto(hq, model.address)
    await fake(hq.app, {
      channels: { revision: 'one', bots: [{ id: 'otto', name: 'Otto', eligible: true }], routes: [] },
      problems: [
        { message: 'Check the returned URL, client secret and app token. This Slack sign-in is still valid.', signInValid: true },
        { message: 'Check the credentials and try again.', signInValid: false },
      ],
    })
    await chat.getByRole('button', { name: 'More', exact: true }).first().click()
    await chat.locator('#workspace-more').getByRole('button', { name: 'Connect Apps', exact: true }).click()
    const page = chat.getByRole('dialog', { name: 'Connect Apps', exact: true })
    const slack = page.locator('[data-app="messaging-slack"]')
    await slack.click()
    const method = page.getByRole('switch', { name: 'Install with Slack' })
    const appToken = page.getByLabel('Socket Mode app token')
    await page.getByLabel('Allowed sender IDs').fill('U111')
    await page.getByLabel('Bot token').fill('xoxb-fictional')
    await appToken.fill('xapp-fictional')
    await method.click()
    await expect(appToken).toHaveValue('xapp-fictional')
    await method.click()
    await expect(page.getByLabel('Bot token')).toHaveValue('xoxb-fictional')
    await method.click()
    await page.getByLabel('Slack client ID').fill('12.34')
    await page.getByLabel('Registered HTTPS redirect URL').fill('https://install.example.com/done')
    await page.getByRole('button', { name: 'Open Slack' }).click()
    const callback = page.getByLabel('Returned URL')
    await callback.fill('https://install.example.com/else?code=fictional')
    await page.getByLabel('Slack client secret').fill('fictional-client')

    const enable = page.getByRole('button', { name: 'Enable automatic replies' })
    await enable.click()
    await expect(page.getByRole('alert')).toContainText('still valid')
    await expect(callback).toHaveValue('https://install.example.com/else?code=fictional')
    await expect(enable).toBeEnabled()
    await enable.click()
    await expect(callback).toHaveCount(0)
    await expect(page.getByText('Choose Open Slack to sign in again.')).toBeVisible()
    await expect(appToken).toHaveValue('xapp-fictional')
    await expect(enable).toBeDisabled()
    const sent = (await asked(hq.app)).filter(change => change.action === 'enable')
    expect(sent).toHaveLength(2)
    expect(sent[0]).not.toHaveProperty('token')
    // Opening Slack again starts without the used URL and secret.
    await page.getByRole('button', { name: 'Open Slack' }).click()
    await expect(callback).toHaveValue('')
    await expect(page.getByLabel('Slack client secret')).toHaveValue('')

    const ask = chat.getByRole('dialog', { name: 'Discard changes to Slack · Otto?' })
    await page.getByRole('button', { name: 'Back to apps' }).click()
    await expect(ask.getByRole('button', { name: 'Keep editing' })).toBeFocused()
    await chat.keyboard.press('Enter')
    await expect(appToken).toHaveValue('xapp-fictional')
    await chat.keyboard.press('Escape')
    await ask.getByRole('button', { name: 'Keep editing' }).click()
    await expect(page).toBeVisible()
    await page.getByRole('button', { name: 'Back to apps' }).click()
    await ask.getByRole('button', { name: 'Discard changes' }).click()
    await slack.click()
    await expect(appToken).toHaveValue('')
    // Nothing typed, nothing to ask.
    await page.getByRole('button', { name: 'Back to apps' }).click()
    await expect(ask).toHaveCount(0)
    await expect(slack).toBeVisible()
  } finally { await model.close() }
})

test('only the last Delete of a workflow looks destructive, with Cancel focused', async ({ hq }) => {
  const model = await garden()
  try {
    const chat = await otto(hq, model.address)
    await chat.locator('.place-bar').getByRole('button', { name: 'More', exact: true }).click()
    await chat.getByRole('group', { name: 'More destinations' }).getByRole('button', { name: 'Jobs', exact: true }).click()
    await chat.getByRole('button', { name: /^Workflows$/ }).click()
    const sheet = chat.locator('dialog.hq-workflows')
    await sheet.getByRole('button', { name: 'New workflow' }).click()
    await sheet.getByLabel('Workflow name').fill('Garden notes')
    await sheet.getByLabel('Instructions').fill('Describe the beans')
    await sheet.getByRole('button', { name: 'Save' }).click()

    await sheet.getByRole('button', { name: 'Run now' }).click()
    const run = chat.getByRole('dialog', { name: 'Run now', exact: true })
    await expect(run.getByRole('button', { name: 'Run now' })).not.toHaveClass(/danger/)
    await run.getByRole('button', { name: 'Cancel' }).click()

    await sheet.getByRole('button', { name: 'Delete', exact: true }).click()
    const remove = chat.getByRole('dialog', { name: 'Delete', exact: true })
    await expect(remove.getByRole('button', { name: 'Delete', exact: true })).toHaveClass(/danger/)
    await expect(remove.getByRole('button', { name: 'Cancel' })).toBeFocused()
    await chat.keyboard.press('Enter')
    await expect(sheet.getByRole('button', { name: 'Run now' })).toBeVisible()
    await sheet.getByRole('button', { name: 'Delete', exact: true }).click()
    await remove.getByRole('button', { name: 'Delete', exact: true }).click()
    await expect(sheet.getByRole('button', { name: /^Garden notes/ })).toHaveCount(0)
  } finally { await model.close() }
})
