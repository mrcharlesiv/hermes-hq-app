import { test } from 'node:test'
import { strict as assert } from 'node:assert'
import { buildGroupedHistory, noMarkers, threadIndex } from '../src/components/historyData'
import { replyRef } from '../src/shared/threads'
import { emptyThread, toMessages } from '../src/shared/messages'
import { millis } from '../src/shared/identity'
import { listTime } from '../src/shared/listTime'
import type { Message } from '../src/shared/types'

test('history accepts seconds and milliseconds through both Date limits and omits invalid times', () => {
  const limit = 8_640_000_000_000_000
  for (const sign of [1, -1]) {
    assert.equal(millis(sign * 1_800_000_000), sign * 1_800_000_000_000)
    assert.equal(millis(sign * 1_800_000_000_000), sign * 1_800_000_000_000)
    assert.equal(millis(sign * limit), sign * limit)
    for (const bad of [limit + 1, 9e15, 1.8e18, Infinity, NaN]) {
      assert.equal(millis(sign * bad), 0)
      assert.equal(listTime(sign * bad), '')
    }
  }
  assert.ok(listTime(limit))
  assert.equal(millis('1800000000'), 0)
  const rows = toMessages([1_800_000_000, -9e15, 1_800_001_800, 1.8e18].map((timestamp, i) => ({
    row_id: i + 1, role: 'assistant' as const, text: 'Sample ' + i, timestamp,
  })))
  assert.deepEqual(rows.map(row => row.time), [1_800_000_000_000, 0, 1_800_001_800_000, 0])
  // Even older cached rows that bypass normalization must not reach a date formatter.
  rows[1].time = -9e15
  rows[3].time = 1.8e18
  const iso = (at: number) => new Date(at).toISOString()
  const { grouped } = buildGroupedHistory({
    rows, prompts: [], markers: noMarkers, expandedVoice: new Set(), showSteps: true,
    running: false, day: at => iso(at).slice(0, 10), stampText: iso,
  })
  assert.deepEqual(grouped.map(group => group.message?.text), rows.map(row => row.text))
  assert.deepEqual(grouped.map(group => group.stamp), [undefined, undefined, iso(rows[2].time), undefined])
})

test('marker placements survive deltas, but move to an exact anchor and update on completion or removal', () => {
  const row = (i: number): Message => ({ id: 'row:' + i, text: 'Sample ' + i, time: i, role: 'assistant' })
  const t = { ...emptyThread('jasper'), sid: 'parent', rows: [row(1), row(2), row(4)] }
  const owner = { replyLinks: {}, sessionPrefs: {} }
  assert.equal(threadIndex(owner, t), noMarkers)
  const ref = replyRef('jasper', t.sid, 'row:3')
  const links = { [ref]: { sid: 'one' }, [replyRef('jasper', t.sid, 'row:4')]: { sid: 'two' } }
  const initial = threadIndex({ ...owner, replyLinks: links }, t, noMarkers)
  assert.equal(initial.get('row:2')![0].info.link.sid, 'one')
  assert.equal(initial.get('row:4')![0].newest, true)
  for (let i = 0; i < 5; i++) {
    const rows = [...t.rows, { ...row(5), pending: true, text: 'x'.repeat(i + 1) }]
    assert.equal(
      threadIndex({ ...owner, replyLinks: structuredClone(links) }, { ...t, rows }, initial),
      initial,
    )
  }
  const rows = [row(1), row(2), row(3), row(4)]
  const moved = threadIndex({ ...owner, replyLinks: links }, { ...t, rows }, initial)
  assert.equal(moved.has('row:2'), false)
  assert.equal(moved.get('row:3')![0].info.link.sid, 'one')
  assert.equal(moved.get('row:4'), initial.get('row:4'))
  const settled = threadIndex({ ...owner, replyLinks: links }, { ...t, rows: [...rows, row(5)] }, moved)
  assert.equal(settled.get('row:4')![0].newest, false)
  assert.equal(settled.get('row:3'), moved.get('row:3'))
  const unread = threadIndex(
    { ...owner, replyLinks: { [ref]: { sid: 'one', unread: true } } },
    { ...t, rows },
    settled,
  )
  assert.equal(unread.size, 1)
  assert.equal(unread.get('row:3')![0].info.link.unread, true)
  assert.equal(threadIndex(owner, t, unread), noMarkers)
})
