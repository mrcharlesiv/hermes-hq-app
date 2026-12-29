import type { Page } from '@playwright/test'
import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

// Three gateways, each with a "Jasper". A reply another Bot asked for is decided
// by the stored rows of the gateway that ran the turn.
test.skip(process.platform !== 'darwin', 'All Gateways is a desktop Mac stage.')

const names = ['Studio', 'Workshop']
const answer = 'Herald, the fictional seed order is confirmed: twelve packets on Friday.'
const report = 'The fictional seeds arrive on Friday.'
const incoming = {
  role: 'user', display_kind: 'internal_notification', platform_message_id: 'bot:0f1e2d3c',
  content: 'Message from 🤖 Herald (@herald): Please confirm the fictional seed order.',
  display_metadata: { gateway_input_owner: 'fictional-owner' },
}
// A long turn: enough tool work to push its opening row far above the answer.
const work = Array.from({ length: 12 }, (_, i) => [
  { role: 'assistant', content: '', tool_calls: [{ id: 'call-' + i, type: 'function', function: { name: 'read_file', arguments: '{}' } }] },
  { role: 'tool', content: 'fictional ledger', tool_call_id: 'call-' + i, name: 'read_file' },
]).flat()

function store(fixture: Fixture, rows: Record<string, unknown>[]) {
  const history = fixture.threads.get('jasper-main')!
  const first = history.length + 1
  history.push(...rows.map((row, i) => ({ ...row, text: row.content, row_id: first + i, timestamp: Date.now() / 1000 })) as never[])
  return { user: first, final: first + rows.length - 1 }
}
function deliver(fixture: Fixture, text: string, final: Record<string, unknown>, run: string) {
  const saved = store(fixture, [incoming, { role: 'assistant', content: text, ...final }])
  fixture.send('jasper', 'jasper-main', 'message.start', { turn_id: 'fictional-turn' }, run)
  fixture.send('jasper', 'jasper-main', 'message.complete', { text, content: text, status: 'complete',
    persisted_turn: { submission_id: 'bot:0f1e2d3c', user_row_id: saved.user, final_assistant_row_id: saved.final } }, run)
}
const withheld = (run: string) => ({ content: '[SILENT]',
  display_metadata: { bot_reply_withheld: true, silence_admission_id: run } })
const flashed = (page: Page, words: string) => page.evaluate(words => {
  const seen = () => { if (document.querySelector('.all-gateway-chat')?.textContent?.includes(words)) document.body.dataset.flashed = 'yes' }
  new MutationObserver(seen).observe(document.body, { subtree: true, childList: true, characterData: true })
}, words)

test('All Gateways keeps a delivered reply with its own gateway and Bot exchange', async ({ hq: { app, page, server, resize } }) => {
  test.setTimeout(150000)
  const fixtures: Fixture[] = []
  try {
    const origins = [base, 'https://workshop.example.invalid:10000']
    for (let i = 0; i < origins.length; i++) {
      const fixture = new Fixture()
      fixtures.push(fixture)
      await installStudio(app, fixture, false, origins[i])
      await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
      const count = app.windows().length
      await page.evaluate(({ address, name }) => window.hq.call('gatewayAdd', { address, name }), { address: origins[i], name: names[i] })
      await expect.poll(() => app.windows().length).toBe(count + 1)
      await jasper(app.windows().at(-1)!)
    }
    const [studio, workshop] = fixtures
    // Studio now holds a finished long exchange, for the first painted frame.
    store(studio, [incoming, ...work, { role: 'assistant', content: 'Herald, the fictional ledger is complete.' }])
    await page.reload()
    await jasper(page)
    await resize(1280, 800)
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio', { name: 'All Gateways', exact: true }).click()
    const row = (name: string) => page.locator('#bot-list').getByRole('region', { name, exact: true })
      .getByRole('button', { name: 'Jasper · ' + name, exact: true })
    const chat = page.locator('.all-gateway-chat .chat')
    const bubbles = chat.locator('.message.assistant .bubble')

    // Not one frame may hold the old reply as a bubble outside its disclosure.
    await page.evaluate(() => new MutationObserver(() => {
      for (const bubble of document.querySelectorAll('.all-gateway-chat .message.assistant'))
        if (!bubble.closest('details') && bubble.textContent?.includes('fictional ledger is complete'))
          document.body.dataset.unfolded = 'yes'
    }).observe(document.body, { subtree: true, childList: true, characterData: true }))
    await row('Studio').click()
    await expect(chat.locator('.activity-group')).toHaveCount(1)
    await expect(chat.locator('.activity-group')).not.toHaveAttribute('open', '')
    await expect(bubbles.filter({ hasText: 'fictional ledger is complete' })).not.toBeVisible()
    expect(await page.evaluate(() => document.body.dataset.unfolded)).toBeUndefined()

    // Withheld: never in the chat, although the same words sit unflagged in the
    // same-named Bot's history on the two other gateways.
    for (const other of [server, workshop]) store(other, [{ role: 'assistant', content: answer }])
    await flashed(page, answer)
    const reads = (fixture: Fixture) => fixture.calls.filter(c => c.method === 'session.transcript').length
    const before = [reads(server), reads(workshop)]
    deliver(studio, answer, withheld('fictional-studio-run'), 'fictional-studio-run')
    await page.waitForTimeout(1500)
    expect(await page.evaluate(() => document.body.dataset.flashed)).toBeUndefined()
    expect([reads(server), reads(workshop)]).toEqual(before)

    // Written to the other Bot but stored in full: folded once checked.
    const toBot = 'Herald, noted: the fictional crate is labelled.'
    deliver(studio, toBot, {}, 'fictional-folded-run')
    await expect(chat.locator('.activity-group').filter({ hasText: toBot })).toHaveCount(1)
    await expect(bubbles.filter({ hasText: toBot })).not.toBeVisible()

    // Meant for the person: shown as usual.
    deliver(studio, report, {}, 'fictional-report-run')
    await expect(bubbles.filter({ hasText: report })).toBeVisible()

    // A failed read on Workshop leaves a neutral place with Try again.
    await row('Workshop').click()
    await expect(chat.getByRole('textbox', { name: 'Message Jasper' })).toBeEnabled()
    const reply = workshop.answer.bind(workshop)
    let broken = true
    workshop.answer = (profile, method, params) => {
      if (broken && method === 'session.transcript') throw Error('Fictional read failure')
      return reply(profile, method, params)
    }
    const later = 'The fictional watering cans are packed.'
    deliver(workshop, later, {}, 'fictional-workshop-run')
    const note = chat.locator('.reply-check')
    await expect(note).toContainText('Couldn’t check this reply.', { timeout: 10000 })
    await expect(chat.getByText(later)).toHaveCount(0)
    broken = false
    await note.getByRole('button', { name: 'Try again' }).click()
    await expect(note).toHaveCount(0)
    await expect(bubbles.filter({ hasText: later })).toBeVisible()
  } finally {
    for (const fixture of fixtures) {
      for (const socket of fixture.gateway.clients) socket.terminate()
      fixture.gateway.close()
    }
  }
})
