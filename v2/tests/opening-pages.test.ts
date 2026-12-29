import assert from 'node:assert/strict'
import test from 'node:test'
import { setImmediate } from 'node:timers/promises'
import { previewSlot } from '../electron/openingPages'
import { alertMessages, botRowPreview } from '../src/shared/chatPreview'
import { publicRows } from '../src/shared/continuity'
import { missingText } from '../src/shared/openingText'
import { emptyThread } from '../src/shared/messages'

test('a reaction cannot make a stored Bot-only answer a public line, opening or unread reply', () => {
  const rows = [{ id: 'row:7', role: 'assistant' as const, text: 'Not for the person', time: 12, forBot: true, reaction: '👍' }]
  assert.deepEqual([botRowPreview('', rows), publicRows(rows), alertMessages(rows)], ['', [], []])
})

const original = Array.from({ length: 600 }, (_, n) => ({
  id: `row:${n}`, time: n, text: `line ${n}`, role: 'assistant' as const,
}))
const reply = { ...original[599], id: 'row:600', text: 'Last words' }
const thread = { ...emptyThread('jasper'), sid: 'live', storedId: 'stored', rows: original, draft: 'My draft' }
const page = [...original.slice(-7), reply]

test('a slow page only appends missing text to a retained long history; it cannot change the draft or anchor rows', () => {
  const before = structuredClone(thread)
  assert.deepEqual(missingText(thread, 'stored', page), [reply])
  assert.deepEqual(thread, before)
  assert.equal(missingText(thread, 'live', page), undefined)
  assert.equal(missingText({ ...thread, requested: 'child' }, 'stored', page), undefined)
  assert.equal(missingText({ ...thread, running: true }, 'stored', page), undefined)
  assert.equal(missingText({ ...thread, rows: page }, 'stored', page), undefined)
  assert.equal(missingText(thread, 'stored', original.slice(100, 110)), undefined)
})

for (const slow of ['home', 'peer']) test(`15 s ${slow} source cannot stall the other gateway or hold its own slots forever`, async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  t.after(async () => { t.mock.timers.tick(30000); await setImmediate() })
  let fast = 0, queued = 0
  const held = [0, 1].map(() => previewSlot(() => new Promise(resolve => setTimeout(resolve, 15000)), slow))
  const next = previewSlot(async () => ++queued, slow)
  const other = previewSlot(async () => ++fast, slow === 'home' ? 'peer' : 'home')
  await setImmediate()
  assert.deepEqual([fast, queued], [1, 0])
  t.mock.timers.tick(10001)
  await setImmediate()
  assert.equal(queued, 1)
  assert.deepEqual(await Promise.all(held), [undefined, undefined])
  t.mock.timers.tick(5000)
  await Promise.all([next, other])
})

test('ordinary first fill still admits three reads per window', async () => {
  let peak = 0, active = 0
  await Promise.all(Array.from({ length: 10 }, () => previewSlot(async () => {
    peak = Math.max(peak, ++active)
    await setImmediate()
    active--
  }, 'first', true)))
  assert.equal(peak, 3)
})

test('overflow drops a display request without dispatch or a preview error', async () => {
  let release!: () => void
  const wait = new Promise<void>(resolve => { release = resolve })
  const work = Array.from({ length: 130 }, () => previewSlot(() => wait, 'crowded'))
  try { assert.equal(await previewSlot(async () => 'should not run', 'crowded'), undefined) }
  finally { release(); await Promise.allSettled(work) }
})

test('ten simultaneous display reads share two slots, even across a failure', async () => {
  let peak = 0, count = 0, started = 0
  const all = await Promise.allSettled(Array.from({ length: 10 }, (_, n) => previewSlot(async () => {
    started++
    peak = Math.max(peak, ++count)
    await setImmediate()
    count--
    if (n === 1) throw Error('Disconnected')
  })))
  assert.deepEqual([peak, started, count, all.filter(r => r.status === 'fulfilled').length], [2, 10, 0, 9])
})
