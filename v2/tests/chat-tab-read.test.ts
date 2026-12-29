import test from 'node:test'
import { strict as assert } from 'node:assert'
import { botDirectory } from '../src/shared/chatTabRead'
import { forgetChatTabRow, hiddenChatTabRows, restoreChatTabRow } from '../src/chatTabDirectory'

function deferred() {
  let resolve!: (value: string[]) => void
  const promise = new Promise<string[]>(yes => { resolve = yes })
  return { promise, resolve }
}
function directory(fetch: () => Promise<string[]>) {
  const cache = botDirectory(async () => ({ sessions: (await fetch()).map(id => ({
    id, session_id: id, title: id, source: null, started_at: null, message_count: 1, running: false,
  })) }), () => {}, () => ({}))
  return {
    visit: (bot: string, scope: string, stamp: string) => cache.read(bot, 'gateway', cache.entryFor(bot, scope), 'stored', stamp),
    value: (bot: string, scope: string) => {
      const blocked = new Set(hiddenChatTabRows(bot, scope))
      return cache.value(bot, scope)?.stored.value?.rows.map(row => row.id).filter(id => !blocked.has(id))
    },
  }
}
test('the default clock follows Date.now replacements installed after module initialization', async t => {
  let calls = 0
  const cache = directory(async () => [String(++calls)])
  t.mock.timers.enable({ apis: ['Date'], now: 0 })
  await cache.visit('bot', 'owner', 'same')
  t.mock.timers.tick(16000)
  await cache.visit('bot', 'owner', 'same')
  assert.equal(calls, 2)
})
test('remounted lower row retains its last good directory during a delayed read after 15 seconds', async t => {
  t.mock.timers.enable({ apis: ['Date'], now: 0 })
  const next = deferred()
  let calls = 0
  const cache = directory(async () => ++calls === 1 ? ['a', 'b', 'c'] : next.promise)
  await cache.visit('bot', 'owner', 'first')
  t.mock.timers.tick(16000)
  const pending = cache.visit('bot', 'owner', 'first')
  assert.deepEqual(cache.value('bot', 'owner'), ['a', 'b', 'c'])
  next.resolve(['a', 'b', 'c', 'd'])
  await pending
  assert.deepEqual(cache.value('bot', 'owner'), ['a', 'b', 'c', 'd'])
})
test('failed refresh keeps the directory and retries after a bounded backoff', async t => {
  t.mock.timers.enable({ apis: ['Date', 'setTimeout'], now: 0 })
  let calls = 0
  const cache = directory(async () => { if (++calls === 2) throw Error('offline'); return ['a', 'b'] })
  await cache.visit('bot', 'owner', 'first')
  t.mock.timers.tick(16000)
  await cache.visit('bot', 'owner', 'second')
  assert.deepEqual(cache.value('bot', 'owner'), ['a', 'b'])
  await cache.visit('bot', 'owner', 'second')
  assert.equal(calls, 2)
  t.mock.timers.tick(4000)
  await cache.visit('bot', 'owner', 'second')
  assert.equal(calls, 3)
})
test('acknowledged archive or deletion prunes retained and in-flight rows without crossing scopes', async () => {
  const next = deferred()
  let calls = 0
  const rows = ['archived', 'deleted', 'kept']
  const cache = directory(async () => ++calls === 1 ? rows : next.promise)
  await cache.visit('bot', 'owner', 'first')
  const pending = cache.visit('bot', 'owner', 'second')
  forgetChatTabRow('bot', 'other-owner', 'kept')
  assert.deepEqual(cache.value('bot', 'owner'), rows)
  for (const id of rows.slice(0, 2)) forgetChatTabRow('bot', 'owner', id)
  assert.deepEqual(cache.value('bot', 'owner'), ['kept'])
  next.resolve(rows)
  await pending
  assert.deepEqual(cache.value('bot', 'owner'), ['kept'])
  restoreChatTabRow('bot', 'other-owner', 'archived')
  assert.deepEqual(cache.value('bot', 'owner'), ['kept'])
  restoreChatTabRow('bot', 'owner', 'archived')
  assert.deepEqual(cache.value('bot', 'owner'), ['archived', 'kept'])
})
test('scope changes fence late success and never show another owner or Bot', async () => {
  const old = deferred()
  let calls = 0
  const cache = directory(async () => ++calls === 1 ? old.promise : ['new'])
  const pending = cache.visit('bot', 'gateway-a/account-a', 'first')
  await cache.visit('bot', 'gateway-b/account-b', 'first')
  old.resolve(['old'])
  await pending
  assert.equal(cache.value('bot', 'gateway-a/account-a'), undefined)
  assert.deepEqual(cache.value('bot', 'gateway-b/account-b'), ['new'])
  assert.equal(cache.value('other-bot', 'gateway-b/account-b'), undefined)
})
