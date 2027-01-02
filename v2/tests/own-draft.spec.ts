import { expect, jasper, test } from './support/fixture'

const legacy = 'hq.draft:jasper::'
test('Main thread imports the partition draft, mirrors edits for downgrade and takes the released edit back', async ({ hq }) => {
  const { page, server } = hq
  await jasper(page)
  await page.evaluate(key => {
    localStorage.removeItem('hq.chat-draft.partition.v1')
    localStorage.setItem(key, JSON.stringify('Before upgrade'))
  }, legacy)
  await page.reload()
  const input = page.locator('#composer')
  await expect(input).toHaveValue('Before upgrade')
  const primary = await page.evaluate(async () => {
    const host = await window.hq.call('host', undefined)
    return 'hq.chat-draft.v1:' + JSON.stringify([host.gatewayId, host.pluginAccountScope, 'jasper', '', 'text'])
  })
  const saved = () => page.evaluate(keys => keys.map(k => localStorage.getItem(k)), [primary, legacy])
  await expect.poll(saved, { timeout: 1500 }).toEqual(Array(2).fill(JSON.stringify('Before upgrade')))
  await input.fill('After upgrade')
  await expect.poll(saved).toEqual(Array(2).fill(JSON.stringify('After upgrade')))
  const next = await hq.relaunch()
  await expect(next.page.locator('#composer')).toHaveValue('After upgrade')
  await next.page.evaluate(key => localStorage.setItem(key, JSON.stringify('Edited on release')), legacy)
  await next.page.reload()
  await expect(next.page.locator('#composer')).toHaveValue('Edited on release')
  expect(await next.page.evaluate(k => localStorage.getItem(k), primary)).toBe(JSON.stringify('Edited on release'))
  expect(server.calls.some(c => c.method === 'prompt.submit')).toBe(false)
})
