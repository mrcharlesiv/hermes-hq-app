import { mkdir, rm, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { expect, jasper, test } from './support/fixture'

test('a typed draft stays with its Hermes folder across restarts', async ({ hq }) => {
  const root = await hq.app.evaluate(({ app }) => app.getPath('userData'))
  const other = join(hq.dir, 'another-hermes')
  await mkdir(other)
  let session: Pick<typeof hq, 'page' | 'relaunch'> = hq
  const reopen = async (expected: string) => {
    session = await session.relaunch()
    await jasper(session.page)
    await expect(session.page.locator('#composer')).toHaveValue(expected)
    return session.page
  }
  await jasper(hq.page)
  await hq.page.locator('#composer').fill('Water the garden')
  let page = await reopen('Water the garden')
  expect(await page.evaluate(() => localStorage.getItem('hq.draft:jasper::'))).toBe('"Water the garden"')

  // The same window, as if this Hermes folder were the second one on the computer.
  await writeFile(join(root, 'chat-home.json'), JSON.stringify({ home: other }))
  page = await reopen('')
  await page.locator('#composer').fill('Order the seeds')
  page = await reopen('Order the seeds')
  expect(await page.evaluate(() => localStorage.getItem('hq.draft:jasper::'))).toBe('"Water the garden"')

  await rm(join(root, 'chat-home.json'))
  await reopen('Water the garden')
})
