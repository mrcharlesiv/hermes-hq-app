import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import type { Locator, Page, TestInfo } from '@playwright/test'
import { expect, jasper, test } from './support/fixture'
import { shareFile } from './support/share'

test.use({ withAgent: true, withMacServices: true, visualReferences: true })

async function search(page: Page, query: string) {
  await page.getByRole('button', { name: 'Search', exact: true }).click()
  const box = page.getByRole('dialog', { name: 'Search' }).getByRole('combobox')
  await box.fill(query)
  await box.press('Enter')
}
async function capture(page: Page, region: Locator, info: TestInfo, name: string) {
  for (const theme of ['light', 'dark']) {
    await page.evaluate(t => { document.documentElement.dataset.theme = t }, theme)
    await region.screenshot({ path: info.outputPath(`${name}-${theme}.png`), scale: 'css' })
  }
}

test('Device Access keeps an undelivered response as a redacted read-only outcome', async ({ hq: { app, page, resize } }, info) => {
  await jasper(page)
  await app.evaluate(({ ipcMain }) => {
    const handlers = (ipcMain as any)._invokeHandlers, real = handlers.get('hq:call')
    handlers.set('hq:call', (event: unknown, key: string, q: any) => key === 'macAccess' ? {
      grants: [], revision: 'fictional', permissions: {}, available: true, drafts: [], alarms: [],
      recent: [{ op: 'contacts.search', profile: 'jasper', at: 1000, outcome: 'undelivered' }],
    } : real(event, key, q))
  })
  await resize(520, 500)
  await search(page, 'Device Access')
  const panel = page.getByRole('dialog', { name: 'Settings', exact: true })
  await panel.getByText('Recent requests', { exact: true }).click()
  await expect(panel).toContainText('Answer not confirmed')
  const row = panel.locator('.row').filter({ hasText: 'Answer not confirmed' })
  await expect(row.getByRole('button')).toHaveCount(0)
  await capture(page, row, info, 'device-response')
})

test('Tiles describes server-reported unverified job delivery without starting another run', async ({ hq: { page, server, resize, dir } }, info) => {
  const value = join(dir, 'paper-report.html')
  await writeFile(value, '<p>Paper report</p>')
  server.profiles[0].ui_meta['hermes-hq-sync.pins'] = { v: 1, at: 5, by: 'Studio', data: {
    pages: [{ id: 'main', name: 'Main' }], pins: [{ id: 'jasper\u001f' + value, kind: 'file', profile: 'jasper',
      title: 'Paper report', value, label: 'paper-report.html', sessionId: 'jasper-main', sessionTitle: 'Studio chat', pinnedAt: 1, jobId: 'uncertain' }],
  } }
  server.jobs.set('jasper', [{ job_id: 'uncertain', name: 'Paper report', enabled: true, state: 'scheduled',
    schedule: '0 9 * * *', prompt_preview: 'Check the paper', deliver: 'inbox', next_run_at: '2036-01-01T09:00:00Z',
    last_delivery_unverified: ['Studio'] }])
  await jasper(page)
  await resize(520, 500)
  await search(page, 'Tiles')
  await page.getByRole('button', { name: 'Options for Paper report', exact: true }).click()
  await page.getByRole('menuitem', { name: 'Manage updates', exact: true }).click()
  const panel = page.getByRole('dialog', { name: 'Updates for Paper report' })
  await expect(panel).toContainText('Delivery could not be verified for Studio.')
  await capture(page, panel, info, 'job-delivery')
  expect(server.calls.filter(c => c.method === 'cron.manage' && c.params.action === 'run')).toHaveLength(0)
})

test('a page question keeps neutral uncertainty and does not ask for a delivery check', async ({ hq: { page, server, dir, resize } }, info) => {
  const path = join(dir, 'paper-plan.html')
  await writeFile(path, '<h2>Paper plan</h2><p>Review the blue sample.</p>')
  const row = server.threads.get('jasper-main')!.at(-1)!
  row.text = row.content = 'MEDIA: ' + path
  await jasper(page)
  await resize(520, 500)
  await page.locator('.generated-page button').click()
  const dialog = page.locator('.file-dialog')
  server.interruptSubmit = 'before'
  await dialog.getByLabel('Ask about this page').fill('Review the paper')
  await dialog.getByRole('button', { name: 'Send', exact: true }).click()
  await expect(dialog).toContainText('We couldn’t tell whether your message arrived.')
  await dialog.getByText('We couldn’t tell whether your message arrived.', { exact: true }).scrollIntoViewIfNeeded()
  await capture(page, dialog, info, 'page-uncertainty')
  expect(server.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(1)
})

test('a claimed share reports neutral uncertainty without offering to send that ticket again', async ({ hq: { app, page, server, dir, resize } }, info) => {
  await jasper(page)
  server.threads.set('jasper-proof', [])
  server.titles.set('jasper-proof', 'Paper proof')
  await app.evaluate(({ app }, path) => app.emit('open-file', { preventDefault() {} } as Electron.Event, path), await shareFile(dir, 'Review this share', []))
  const dialog = page.getByRole('dialog', { name: 'Share with a Bot' })
  await dialog.getByRole('searchbox').fill('paper')
  await dialog.getByRole('button', { name: 'Paper proof Jasper' }).click()
  server.interruptSubmit = 'before'
  await dialog.getByRole('button', { name: 'Send', exact: true }).click()
  await expect(dialog).toContainText('We couldn’t tell whether your message arrived.')
  await expect(dialog.getByRole('button', { name: 'Send', exact: true })).toBeDisabled()
  await expect(dialog.getByRole('button', { name: 'Open draft', exact: true })).toBeDisabled()
  await resize(520, 500)
  await capture(page, dialog, info, 'share-uncertainty')
  expect(server.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(1)
})

test('the delivery guide explains automatic exact-ID settlement and never repeating decisions', async ({ hq: { page, resize } }, info) => {
  await jasper(page)
  await search(page, 'HQ 2 guide')
  const panel = page.getByRole('dialog', { name: 'HQ 2 guide' })
  await panel.getByText('Check delivery and recover safely', { exact: true }).click()
  await expect(panel).toContainText('checks whether sent messages arrived')
  await expect(panel).toContainText('Approval answers and question answers are never sent again automatically.')
  await resize(520, 500)
  await capture(page, panel, info, 'delivery-guide')
})

test('an uncertain result-card response stays spent without an automatic answer or replay', async ({ hq: { page, server, resize } }, info) => {
  server.threads.get('jasper-main')!.push({ role: 'tool', row_id: 772, name: 'draft_message', tool_call_id: 'paper-note',
    args: { app: 'Mail', from: 'Studio', to: 'June', subject: 'Paper', body: 'Review the samples?' }, text: '{"ok":true}' })
  await page.getByTitle('Jasper', { exact: true }).click()
  const card = page.getByRole('article', { name: 'Mail draft' })
  await card.getByRole('button', { name: 'Edit draft' }).click()
  server.interruptSubmit = 'before'
  await card.getByRole('button', { name: 'Send', exact: true }).click()
  await expect(card).toContainText('Answer not confirmed')
  await expect(card.getByRole('button', { name: 'Send', exact: true })).toHaveCount(0)
  await resize(520, 500)
  await card.scrollIntoViewIfNeeded()
  await capture(page, card, info, 'card-response')
  expect(server.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(1)
})
