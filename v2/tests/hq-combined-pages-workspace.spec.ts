import type { ElectronApplication, Page } from '@playwright/test'
import type { HQHostRequest } from '../src/shared/hqHost'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { expect, test } from './support/fixture'

// Tasks of the Bots HQ runs, against the real list on this computer. The model is a small server here: nothing is
// billed and no other app's sign-in is touched.
test.use({ gatewayOffline: true, withAgent: true })

type Sent = { messages: { role: string; content?: unknown }[] }
async function garden() {
  const asked: string[] = []
  const server = createServer((request, response) => {
    let body = ''
    request.on('data', (part) => (body += part))
    request.on('end', () => {
      if (request.url!.endsWith('/models')) {
        response.setHeader('content-type', 'application/json')
        return response.end(JSON.stringify({ object: 'list', data: [{ id: 'garden-7b', object: 'model' }] }))
      }
      const last = (JSON.parse(body) as Sent).messages.at(-1)!
      const words = JSON.stringify(last.content)
      if (last.role === 'user') asked.push(words)
      response.setHeader('content-type', 'text/event-stream')
      const chunk = (delta: object, finish_reason: string | null = null) =>
        response.write('data: ' + JSON.stringify({ id: 'reply', object: 'chat.completion.chunk', model: 'garden-7b', choices: [{ index: 0, delta, finish_reason }] }) + '\n\n')
      if (last.role === 'user' && words.includes('Remind me about the stakes')) {
        chunk({ role: 'assistant', tool_calls: [{ index: 0, id: 'call-1', type: 'function', function: { name: 'tasks_add', arguments: JSON.stringify({ title: 'Buy bean stakes', who: 'me' }) } }] })
        chunk({}, 'tool_calls')
      } else {
        chunk({ role: 'assistant', content: last.role === 'user' ? 'Beans first, then the peas.' : 'It is on your list.' })
        chunk({}, 'stop')
      }
      response.end('data: [DONE]\n\n')
    })
  })
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
  return {
    asked,
    address: `http://127.0.0.1:${(server.address() as AddressInfo).port}/v1`,
    close: () => new Promise<void>((resolve) => { server.closeAllConnections(); server.close(() => resolve()) }),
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



test('standalone Bot operations reject a foreign window before looking up the Bot or chat', async ({ hq }) => {
  const model = await garden()
  try {
    const own = await otto(hq, model.address)
    const chat = await own.evaluate(() => window.hq.call('open', { profile: 'otto' }))
    const sid = chat.sid!
    expect(sid).toBeTruthy()
    // Give the foreign gateway the same handle. None of its requests may
    // resolve that handle or this chat against HQ's account.
    hq.server.profiles.push({ ...hq.server.profiles[0], name: 'otto' })
    hq.server.offline = false
    await hq.page.reload()
    await expect(hq.page.locator('#composer')).toBeVisible()
    const reads: HQHostRequest[] = [
      { action: 'installedAgent', profile: 'otto' },
      { action: 'assistance', profile: 'otto' },
      { action: 'directStatus', agentId: 'otto' },
      { action: 'fallbacks', profile: 'otto' },
      { action: 'team', sessionKey: sid },
      { action: 'mcp', query: { op: 'list' } },
      { action: 'channelStatus' },
      { action: 'workflows', operation: 'list' },
    ]
    for (const query of reads) {
      await expect(hq.page.evaluate(q => window.hq.call('hqHost', q), query), query.action).rejects.toThrow(/Choose/)
      const answer = await own.evaluate(q => window.hq.call('hqHost', q), query)
      expect(Object.keys(answer).length, query.action + ' on its owner').toBeGreaterThan(0)
    }
    const writes: HQHostRequest[] = [
      { action: 'setInstalledAgent', profile: 'otto', revision: 'fictional', argument: null },
      { action: 'changeAssistance', profile: 'otto', revision: 'fictional', field: 'checkIns', value: false },
      { action: 'directChange', agentId: 'otto', slug: 'notion', mode: 'off', revision: 'fictional' },
      { action: 'saveFallbacks', profile: 'otto', change: { revision: 'fictional', localOnly: true, choices: [] } },
      { action: 'teamMembers', sessionKey: sid, revision: 'fictional', members: [] },
      { action: 'teamStop', sessionKey: sid, id: 'fictional' },
      { action: 'mcp', query: { op: 'access', revision: 'fictional', id: 'fictional', agentId: 'otto', on: true } },
      { action: 'channelChange', change: { action: 'remove', agentId: 'otto', revision: 'fictional', confirm: true, provider: 'slack' } },
      { action: 'workflows', operation: 'change', params: { op: 'run', agentId: 'otto', id: 'fictional', revision: 1 } },
    ]
    for (const query of writes)
      await expect(hq.page.evaluate(q => window.hq.call('hqHost', q), query), query.action).rejects.toThrow(/Choose/)
    expect(model.asked).toEqual([])
  } finally { await model.close() }
})

for (const retirement of ['removed', 'signed out'] as const) test('new HQ read pages offer the same owner from both windows, then ' + retirement, async ({ hq }) => {
  const model = await garden()
  try {
    const own = await otto(hq, model.address)
    const bot = await own.evaluate(() => window.hq.call('hqHost', { action: 'bot', profile: 'otto' }))
    expect(bot.bot?.autoApprove === true).toBe(false)
    await hq.app.evaluate(({ dialog }) => { dialog.showMessageBox = async () => ({ response: 1, checkboxChecked: false }) })
    await expect(hq.page.evaluate(revision => window.hq.call('hqHost', { action: 'saveBot', profile: 'otto', revision,
      change: { access: 'full', autoApprove: true } }), bot.bot!.revision)).rejects.toThrow()
    const enabled = await own.evaluate(revision => window.hq.call('hqHost', { action: 'saveBot', profile: 'otto', revision,
      change: { access: 'full', autoApprove: true } }), bot.bot!.revision)
    expect(enabled.bot?.autoApprove).toBe(true)
    const disabled = await own.evaluate(revision => window.hq.call('hqHost', { action: 'saveBot', profile: 'otto', revision,
      change: { access: 'ask', autoApprove: false } }), enabled.bot!.revision)
    expect(disabled.bot?.autoApprove === true).toBe(false)
    await own.evaluate(async () => {
      await window.hq.call('createProject', { profile: 'otto', name: 'Garden' })
      const board = await window.hq.call('tiles', { action: 'list' })
      await window.hq.call('tiles', { action: 'pin', profile: 'otto', value: 'https://example.test/garden', link: true,
        title: 'Garden board', page: 'main', size: 'medium', at: board.at, expectedRevision: board.revision })
    })
    hq.server.offline = false
    await hq.page.reload()
    await expect(hq.page.locator('#composer')).toBeVisible()
    for (const page of [own, hq.page]) await page.evaluate(async () => {
      await window.hq.call('gatewayTabs', { enabled: true })
      await window.hq.call('gatewayTabs', { presentation: true })
    })
    const ownSources = await own.evaluate(() => window.hq.call('combinedTaskSources', undefined))
    const peerSources = await hq.page.evaluate(() => window.hq.call('combinedTaskSources', undefined))
    const ownIds = ownSources.map(({ id }) => id).sort()
    const peerIds = peerSources.map(({ id }) => id).sort()
    console.log('FICTIONAL_HQ_TASK_SOURCE_PARITY', JSON.stringify({ ownIds, peerIds }))
    expect(ownIds.length).toBeGreaterThan(0)
    expect(peerIds).toEqual(ownIds)
    const hqId = ownSources.find((source) => source.id)!.id
    for (const key of ['combinedProjects', 'combinedTiles'] as const) {
      for (const [label, page] of [['own', own], ['peer', hq.page]] as const) {
        const offered = await page.evaluate(async (key) => {
          try { return await window.hq.call(key, { action: 'sources' }) }
          catch (error) { return { sources: [], refusal: String(error) } }
        }, key)
        if ('refusal' in offered) console.log('FICTIONAL_HQ_PAGE_REFUSAL', JSON.stringify({ key, label, refusal: offered.refusal }))
        const ids = offered.sources?.map(({ id }) => id).sort() ?? []
        console.log('FICTIONAL_HQ_PAGE_SOURCES', JSON.stringify({ key, label, hqId, ids }))
        expect.soft('refusal' in offered, key + ' from ' + label).toBe(false)
        // Own boards remain ordinary; the combined adapter offers only the other sources.
        if (label === 'peer') expect.soft(ids, key + ' from ' + label).toContain(hqId)
        const source = offered.sources?.find((source) => source.id === (label === 'own' ? '' : hqId))
        expect(source).toBeTruthy()
        if (source) {
          const answer = await page.evaluate(({ key, token }) => window.hq.call(key, { action: 'read', token }), { key, token: source.token })
          console.log('FICTIONAL_HQ_PAGE_READ', JSON.stringify({ key, label, snapshot: answer.snapshot }))
          expect.soft(answer.snapshot?.state, key + ' read from ' + label).toBe('online')
          if (label === 'peer' && answer.snapshot?.state === 'online') {
            if ('projects' in answer.snapshot) expect(answer.snapshot.projects.map(row => row.name)).toEqual(['Garden'])
            if ('tiles' in answer.snapshot) expect(answer.snapshot.tiles.map(row => row.name)).toEqual(['Garden board'])
          }
        }
      }
    }
    for (const [label, page] of [['own', own], ['peer', hq.page]] as const) {
      const usage = await page.evaluate(async () => {
        try { return await window.hq.call('combinedUsage', {}) }
        catch (error) { return { gateways: [], refusal: String(error) } }
      })
      if ('refusal' in usage) console.log('FICTIONAL_HQ_USAGE_REFUSAL', JSON.stringify({ label, refusal: usage.refusal }))
      const ids = usage.gateways.map(({ id }) => id)
      console.log('FICTIONAL_HQ_USAGE_SOURCES', JSON.stringify({ label, hqId, ids }))
      expect.soft(ids, 'Usage from ' + label).toContain(hqId)
    }
    await own.close()
    for (const key of ['combinedProjects', 'combinedTiles'] as const) {
      const answer = await hq.page.evaluate(async ({ key, hqId }) => {
        const offered = await window.hq.call(key, { action: 'sources' })
        const source = offered.sources!.find(source => source.id === hqId)!
        return window.hq.call(key, { action: 'read', token: source.token })
      }, { key, hqId })
      expect.soft(answer.snapshot?.state, key + ' with owner closed').toBe('online')
      if (answer.snapshot?.state === 'online') {
        if ('projects' in answer.snapshot) expect(answer.snapshot.projects.map(row => row.name)).toEqual(['Garden'])
        if ('tiles' in answer.snapshot) expect(answer.snapshot.tiles.map(row => row.name)).toEqual(['Garden board'])
      }
    }
    const projectTicket = await hq.page.evaluate(async hqId => {
      const { sources } = await window.hq.call('combinedProjects', { action: 'sources' })
      const { snapshot } = await window.hq.call('combinedProjects', { action: 'read', token: sources!.find(source => source.id === hqId)!.token })
      if (snapshot?.state !== 'online') throw Error('Expected the running owner')
      return snapshot.projects[0].ticket
    }, hqId)
    const opening = hq.app.waitForEvent('window')
    await hq.page.evaluate(ticket => window.hq.call('combinedProjects', { action: 'open', ticket }), projectTicket)
    const reopened = await opening
    await expect(reopened.getByRole('button', { name: 'New chat in Garden', exact: true })).toBeVisible()
    await reopened.close()
    const tileSource = await hq.page.evaluate(async hqId => {
      const { sources } = await window.hq.call('combinedTiles', { action: 'sources' })
      return sources!.find(source => source.id === hqId)!
    }, hqId)
    const adding = hq.app.waitForEvent('window')
    await hq.page.evaluate(token => window.hq.call('combinedTiles', { action: 'add', token }), tileSource.token)
    const board = await adding
    await expect(board.locator('.tiles-workspace')).toBeVisible()
    await expect(board.getByRole('button', { name: 'Move Garden board', exact: true })).toBeAttached()
    if (retirement === 'removed') await board.close()
    const old = await hq.page.evaluate(async hqId => {
      const { sources } = await window.hq.call('combinedTiles', { action: 'sources' })
      const { snapshot } = await window.hq.call('combinedTiles', { action: 'read', token: sources!.find(source => source.id === hqId)!.token })
      if (snapshot?.state !== 'online') throw Error('Expected an open owner')
      return snapshot.tiles[0].ticket
    }, hqId)
    const oldProject = await hq.page.evaluate(async hqId => {
      const { sources } = await window.hq.call('combinedProjects', { action: 'sources' })
      const { snapshot } = await window.hq.call('combinedProjects', { action: 'read', token: sources!.find(source => source.id === hqId)!.token })
      if (snapshot?.state !== 'online') throw Error('Expected the project owner')
      return snapshot.projects[0].ticket
    }, hqId)
    if (retirement === 'removed') await hq.page.evaluate(id => window.hq.call('gatewayRemove', { id }), hqId)
    else {
      const closing = board.waitForEvent('close')
      await board.evaluate(() => window.hq.call('gatewaySignOut', undefined)).catch(error => {
        expect(String(error)).toContain('Target page, context or browser has been closed')
      })
      await closing
    }
    await expect(hq.page.evaluate(ticket => window.hq.call('combinedTiles', { action: 'open', ticket }), old)).rejects.toThrow()
    await expect(hq.page.evaluate(ticket => window.hq.call('combinedProjects', { action: 'open', ticket }), oldProject)).rejects.toThrow()
    const after = await hq.page.evaluate(() => window.hq.call('combinedTiles', { action: 'sources' }))
    const source = after.sources?.find(source => source.id === hqId)
    if (retirement === 'removed') expect(source).toBeUndefined()
    else if (source) {
      const answer = await hq.page.evaluate(token => window.hq.call('combinedTiles', { action: 'read', token }), source.token)
      expect(answer.snapshot?.state).not.toBe('online')
    }
  } finally {
    await model.close()
  }
})
