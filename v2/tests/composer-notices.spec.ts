import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { expect, jasper, test } from './support/fixture'

const sid = 'jasper-main'
test.use({ withAgent: true })

test('pages a Bot opened or made wait above the message box until dismissed or turned off', async ({
  hq: { page, server, dir },
}, info) => {
  const site = join(dir, '.hermes/profiles/jasper/site')
  await mkdir(site, { recursive: true })
  await writeFile(join(site, 'index.html'), '<h1>Ink catalog</h1>')
  server.threads
    .get(sid)!
    .push(
      {
        role: 'tool',
        row_id: 700,
        name: 'terminal',
        tool_call_id: 'dev',
        args: { command: 'npm run dev' },
        text: JSON.stringify({
          stdout: 'Local: http://localhost:5173/\nAPI: http://localhost:5173/v1/models',
          exit_code: 0,
        }),
      },
      {
        role: 'tool',
        row_id: 701,
        name: 'write_file',
        tool_call_id: 'page',
        args: { path: join(site, 'index.html') },
        text: '{"success":true}',
      },
      { role: 'assistant', row_id: 702, text: 'The catalog is ready.' },
    )
  await jasper(page)
  const row = (name: string) => page.getByRole('button', { name: 'Preview ' + name })
  await expect(row('http://localhost:5173/')).toBeVisible()
  await expect(page.locator('.preview-suggestion')).toHaveCount(2)
  await page.screenshot({ path: info.outputPath('previews.png'), scale: 'css' })
  await row(join(site, 'index.html')).click()
  await expect(page.getByRole('dialog', { name: 'index.html' })).toContainText('Run page')
  await page.keyboard.press('Escape')
  await page.getByRole('button', { name: 'Dismiss preview for localhost:5173/' }).click()
  await expect(page.locator('.preview-suggestion')).toHaveCount(1)
  await page.reload()
  await expect(row(join(site, 'index.html'))).toBeVisible()
  await expect(page.locator('.preview-suggestion')).toHaveCount(1)
  expect(await page.evaluate(() => localStorage.getItem('hq.previewSuggestions.dismissed.v1'))).not.toContain(
    'localhost',
  )

  await page.getByRole('button', { name: 'Search', exact: true }).click()
  const search = page.getByRole('combobox')
  await search.fill('Suggest previews')
  await search.press('Enter')
  const toggle = page.getByRole('switch', { name: 'Suggest previews' })
  await expect(toggle).toBeChecked()
  await toggle.click()
  await page.keyboard.press('Escape')
  await expect(page.locator('.preview-suggestion')).toHaveCount(0)
})

test('a request for a sign-in code adds no box of its own, in chat or on a question', async ({
  hq: { page, server },
}, info) => {
  const ask = 'Example Shop sent a 6-digit verification code to your email. Please reply with the code.'
  server.threads.get(sid)!.at(-1)!.text = ask
  await jasper(page)
  await expect(page.locator('.message').getByText(ask)).toBeVisible()
  const boxes = page.locator('input[autocomplete="one-time-code"], input[type="password"]')
  await expect(boxes).toHaveCount(0)
  await expect(page.getByRole('textbox', { name: 'Verification code' })).toHaveCount(0)
  await page.screenshot({ path: info.outputPath('code-request.png'), scale: 'css' })

  server.sockets.get('jasper')!.send(
    JSON.stringify({ jsonrpc: '2.0', id: 'ask', method: 'clarify', params: { session_id: sid, question: ask } }),
  )
  await page.getByRole('button', { name: 'Review question' }).click()
  const card = page.getByRole('group', { name: 'Hermes request' })
  await expect(card.getByRole('textbox', { name: 'Your answer' })).toHaveAttribute('type', 'text')
  await expect(boxes).toHaveCount(0)
  await page.screenshot({ path: info.outputPath('code-question.png'), scale: 'css' })
  await card.getByRole('button', { name: 'Dismiss', exact: true }).click()
  await expect(card).toHaveCount(0)

  // Typing a code into the message box is still the person's own choice.
  await page.locator('#composer').fill('482910')
  await page.locator('#composer').press('Enter')
  await expect
    .poll(() => server.calls.filter((c) => c.method === 'prompt.submit').map((c) => c.params.text))
    .toEqual(['482910'])
})
