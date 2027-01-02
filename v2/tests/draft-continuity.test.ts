import assert from 'node:assert/strict'
import test from 'node:test'
import { draftFlush, draftWrites } from '../src/draftFlush'
import { pendingReply, replyKey, resolveDraftReply, saveDraftReply } from '../src/draftReply'
import { emptyThread } from '../src/shared/messages'

test('draft storage flushes once per burst, at most a second into continuous edits, and on exit', (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  let count = 0
  const writes = draftFlush(() => count++)
  writes.changed()
  t.mock.timers.tick(100)
  writes.changed()
  t.mock.timers.tick(149)
  assert.equal(count, 0)
  t.mock.timers.tick(1)
  assert.equal(count, 1)
  for (let i = 0; i < 10; i++) {
    writes.changed()
    t.mock.timers.tick(100)
  }
  assert.equal(count, 2)
  writes.changed()
  writes.flush()
  writes.flush()
  t.mock.timers.tick(2000)
  assert.equal(count, 3)
})

test('a reply resolves against one verified row of the same chat, preserving only the selected words', (t) => {
  const previous = Object.getOwnPropertyDescriptor(globalThis, 'localStorage')
  const data = new Map<string, string>()
  Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: {
    getItem: (k: string) => data.get(k) ?? null,
    setItem: (k: string, v: string) => data.set(k, v),
    removeItem: (k: string) => data.delete(k),
  } })
  t.after(() => {
    draftWrites.flush()
    if (previous) Object.defineProperty(globalThis, 'localStorage', previous)
    else Reflect.deleteProperty(globalThis, 'localStorage')
  })
  const owner = 'fixture-owner'
  const key = 'ivy::'
  const row = { id: 'row:11', role: 'assistant' as const, time: 1, text: 'Please bring both samples.' }
  const quoted = { ...row, text: 'both samples', excerpt: true }
  const thread = { ...emptyThread('ivy'), sid: 'morning', rows: [row], quoted }
  saveDraftReply(key, owner, thread)
  assert.doesNotMatch(data.get(replyKey(key))!, /fixture-owner|both samples/)
  assert.ok(pendingReply(key)?.missingReply)
  assert.equal(pendingReply('ivy::afternoon'), undefined)
  const restored = resolveDraftReply(key, owner, thread)
  assert.equal(restored?.text, quoted.text)
  assert.equal(restored?.excerpt, true)
  assert.equal(restored?.id, 'row:11')
  for (const other of [
    { ...thread, sid: 'afternoon' },
    { ...thread, storedId: 'rewritten' },
    { ...thread, rows: [] },
    { ...thread, rows: [row, row] },
    { ...thread, rows: [{ ...row, text: 'Please bring two drawings.' }] },
    { ...thread, rows: [{ ...row, role: 'user' as const }] },
  ]) assert.ok(resolveDraftReply(key, owner, other)?.missingReply)
  assert.ok(resolveDraftReply(key, 'other-owner', thread)?.missingReply)
  saveDraftReply(key, owner, { ...thread, quoted: undefined })
  assert.equal(pendingReply(key), undefined)
})
