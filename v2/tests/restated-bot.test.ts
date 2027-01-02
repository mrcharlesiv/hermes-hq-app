import assert from 'node:assert/strict'
import test from 'node:test'
import { lastShownMessage, unreadMessages } from '../src/shared/chatPreview'
import { publicRows } from '../src/shared/continuity'
import { mergeMessages, toMessages } from '../src/shared/messages'
import { wholeChat } from '../src/shared/transcript'

// Compaction can append the latest message to the summary row. The copy loses
// its display kind, metadata and platform message ID.
const delivery = 'Message from 🤖 Nova (@nova): The fictional garden check passed.'
const summary = { role: 'system', row_kind: 'compaction', row_id: 9, timestamp: 100, text: '[CONTEXT COMPACTION] Fictional summary.', compacted_messages: 54 }
const carried = (text: string, extra: Record<string, unknown> = {}) =>
  ({ role: 'user', row_kind: 'message', row_id: 9, timestamp: 100, text, ...extra })
const rest = (text: string, extra: Record<string, unknown> = {}) => ({
  role: 'user', row_kind: 'message', row_id: 9, timestamp: 100, _compressed_summary: true,
  content: '[CONTEXT COMPACTION — REFERENCE ONLY] Fictional summary.', display_content: text,
  display_metadata: null, platform_message_id: null, absorbed_message_uids: '["fictional-uid"]', ...extra,
})
const shape = (rows: ReturnType<typeof toMessages>) => rows.map(m => [m.id, m.role, m.author ?? '', m.text])

test('a Bot message carried by a compaction row is Bot talk, once', () => {
  const rows = toMessages([summary, carried(delivery)])
  assert.deepEqual(shape(rows), [
    ['row:9:summary', 'note', '', 'Earlier context summarized'],
    ['row:9', 'assistant', 'Nova', 'The fictional garden check passed.'],
  ])
  assert.equal(rows[1].authorID, 'nova')
  assert.equal(rows[1].protectedTurn, true)
  assert.deepEqual(unreadMessages(rows), [])
  assert.equal(lastShownMessage(rows, true), undefined)
  assert.deepEqual(publicRows(rows).map(m => m.role), [])
})

test('the dashboard row shape is Bot talk too', () => {
  const rows = toMessages([rest(delivery)])
  assert.deepEqual(shape(rows), [['row:9', 'assistant', 'Nova', 'The fictional garden check passed.']])
  assert.deepEqual(unreadMessages(rows), [])
})

test('the person’s own words on a compaction row stay theirs, once', () => {
  for (const words of [
    'Please plan the fictional garden.',
    'Note for later: ' + delivery,
    'Message from agent \'nova\': not the strict delivery header.',
    'Message from 🤖 Nova: no handle.',
    'Message from 🤖 Nova (@nova):',
  ]) for (const input of [[summary, carried(words)], [rest(words)]]) {
    const people = toMessages(input).filter(m => m.role === 'user')
    assert.deepEqual(people.map(m => m.text), [words.trim()], words)
    assert.equal(people[0].author, undefined, words)
  }
})

test('a typed or pasted header without a compaction carrier stays the person’s', () => {
  const rows = toMessages([
    summary,
    carried('Please plan the fictional garden.'),
    { role: 'user', row_kind: 'message', row_id: 10, timestamp: 101, text: delivery },
    { role: 'user', row_kind: 'message', row_id: 11, timestamp: 102, display_content: delivery },
    { role: 'user', row_kind: 'message', timestamp: 103, text: delivery },
    { role: 'user', row_kind: 'message', row_id: 12, _compressed_summary: true, text: delivery },
  ])
  assert.deepEqual(rows.slice(1).map(m => m.role), ['user', 'user', 'user', 'user', 'user'])
  assert.equal(mergeMessages([], rows).filter(m => m.author).length, 0)
})

test('typed_ask and is_bot false win over the carried header', () => {
  for (const extra of [
    { typed_ask: delivery },
    { display_metadata: { typed_ask: delivery } },
    { turn_author: { is_bot: false } },
    { display_metadata: { author: { is_bot: false } } },
  ]) for (const input of [[summary, carried(delivery, extra)], [rest(delivery, extra)]]) {
    const person = toMessages(input).at(-1)!
    assert.equal(person.role, 'user', JSON.stringify(extra))
    assert.equal(person.author, undefined)
  }
})

test('a page boundary between the two rows keeps both and settles on the older page', async () => {
  const newer = toMessages([carried(delivery)])
  // Nothing on this page proves the row was carried: it stays the person's.
  assert.deepEqual(shape(newer), [['row:9', 'user', '', delivery]])
  const older = toMessages([summary])
  const merged = mergeMessages(older, newer)
  assert.deepEqual(shape(merged), shape(toMessages([summary, carried(delivery)])))
  // A later reload of the newest page over the joined rows stays joined.
  assert.deepEqual(shape(mergeMessages(merged, toMessages([carried(delivery)]))), shape(merged))
  const all = await wholeChat({ rows: newer, next: '1' }, async () => ({ rows: older }), () => true)
  assert.deepEqual(shape(all), shape(merged))
})

test('the summary and the carried message never share an ID', () => {
  const rows = toMessages([summary, carried(delivery, { reactions: [{ author: 'user', emoji: '👍' }] })])
  assert.equal(new Set(rows.map(m => m.id)).size, rows.length)
  assert.equal(rows[0].reaction, undefined)
  assert.equal(rows[1].reaction, '👍')
  assert.equal(rows[1].id, 'row:9')
})
