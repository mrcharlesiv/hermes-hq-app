import { test, expect, jasper } from './support/fixture'

test('tab lists, mounted tools and pending preview work yield to a foreground main chat', async ({ hq: { server, page } }) => {
  await jasper(page)
  const answer = server.answer.bind(server)
  let release!: () => void
  const attach = new Promise<void>(resolve => { release = resolve })
  let blocked = false
  server.answer = (profile, method, params) => {
    const result = answer(profile, method, params)
    if (profile === 'atlas' && method === 'session.resume') {
      blocked = true
      return attach.then(() => result)
    }
    return result
  }
  const start = server.calls.length
  try {
    await page.getByTitle('Atlas', { exact: true }).click()
    await expect.poll(() => blocked).toBe(true)
    const focus = server.calls.length
    await page.evaluate(() => window.dispatchEvent(new Event('focus')))
    await expect.poll(() => server.calls.slice(focus).some(c => c.method === 'profiles.list')).toBe(true)
    const background = server.calls.slice(start).filter(c => c.profile === 'atlas' && (
      ['display.status', 'model.options', 'setup.runtime_check'].includes(c.method) ||
      (c.method === 'session.list' && !c.params.title)))
    expect.soft(background.map(c => c.method)).toEqual([])
    expect(server.calls.slice(focus).filter(c => c.method === 'session.list' && c.params.title).map(c => c.profile)).toEqual([])
  } finally { release() }
  await expect.poll(() => server.calls.slice(start).filter(c => c.profile === 'atlas' && c.method === 'session.list' && !c.params.title).length).toBeGreaterThanOrEqual(2)
})

test('automatic connector and plugin inventory waits for a pending open, then resumes', async ({ hq: { server, page } }) => {
  await jasper(page)
  const answer = server.answer.bind(server)
  let release!: () => void
  const attach = new Promise<void>(resolve => { release = resolve })
  let blocked = false
  server.answer = (profile, method, params) => {
    const result = answer(profile, method, params)
    if (profile === 'atlas' && method === 'session.resume') {
      blocked = true
      return attach.then(() => result)
    }
    return result
  }
  await page.clock.install()
  await page.reload()
  await jasper(page)
  const inventory = () => [...new Set(server.calls.slice(start).map(c => c.method)
    .filter(m => m === 'plugins.manage' || m === 'mcp.servers.list'))].sort()
  const start = server.calls.length
  try {
    await page.getByTitle('Atlas', { exact: true }).click()
    await expect.poll(() => blocked).toBe(true)
    await page.clock.fastForward(4000)
    const at = server.calls.length
    await page.evaluate(() => window.dispatchEvent(new Event('focus')))
    await expect.poll(() => server.calls.slice(at).some(c => c.method === 'profiles.list')).toBe(true)
    expect(inventory()).toEqual([])
  } finally { release() }
  await expect.poll(inventory).toEqual(['mcp.servers.list', 'plugins.manage'])
})

test('focus reuses successful title reads with missing or skewed hints but checks a changed hint', async ({ hq: { server, page } }) => {
  await page.clock.install()
  await jasper(page)
  const hint = { id: 'atlas-main', resolved_id: 'atlas-main', last_active: 100, message_count: 7, live_message_count: 0 }
  server.profiles.find(b => b.name === 'atlas')!.canonical_session = hint
  const marker = { ...hint, id: 'tulip-main', resolved_id: 'tulip-main' }
  server.profiles.find(b => b.name === 'tulip')!.canonical_session = marker
  const start = server.calls.length
  const queries = (from: number) => server.calls.slice(from).filter(c => c.method === 'session.list' && c.params.title).map(c => c.profile)
  await page.reload()
  await jasper(page)
  await expect.poll(() => queries(start)).toEqual(expect.arrayContaining(['atlas', 'tulip', 'default']))
  const next = server.calls.length
  marker.message_count++
  await page.evaluate(() => window.dispatchEvent(new Event('focus')))
  await expect.poll(() => queries(next)).toContain('tulip')
  expect(queries(next)).toEqual(['tulip'])
  hint.message_count++
  // Focus refreshes have a 12-second cooldown. Advance wall time without
  // firing the periodic roster timer: this measures the next focus read.
  await page.clock.setSystemTime(new Date(await page.evaluate(() => Date.now()) + 13_000))
  await page.evaluate(() => window.dispatchEvent(new Event('focus')))
  await expect.poll(() => queries(next)).toContain('atlas')
  expect(queries(next)).toEqual(['tulip', 'atlas'])
})
