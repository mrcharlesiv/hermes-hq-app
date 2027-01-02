import assert from 'node:assert/strict'
import test from 'node:test'
import { Delivery } from '../electron/delivery'
import type { Hermes } from '../electron/gateway'
import { sendDigest, type SendEvidence } from '../electron/recovery'
import { emptyThread, toMessages } from '../src/shared/messages'
import { mergeSentHistory, sentHistory } from '../src/shared/sentHistory'

test('pooled stored input IDs settle both sends and replace both own/peer echoes without another submit', async () => {
  const ids = ['send-blue', 'send-green']
  const rows = [{ row_kind: 'message' as const, row_id: 42, role: 'user' as const,
    content: 'Blue\n[Attached to this message: image 1]\n\nGreen\n[Attached to this message: image 2]\n\n@image:/fixture/blue.png\n@image:/fixture/green.png',
    display_metadata: { submission_id: ids[0], submission_ids: ids } }]
  const entries: SendEvidence[] = ids.map((id, i) => ({ id, profile: 'atlas', sid: 'sample',
    text: i ? 'Green' : 'Blue', files: [], time: 100, after: 40,
    submitted: sendDigest(i ? 'Green' : 'Blue'), failure: { stage: 'unanswered', retry: false } }))
  const calls: string[] = []
  const client = { request: async (method: string, input: { session_id: string; limit: number }) => {
    calls.push(method)
    assert.equal(method, 'session.transcript') // A check never submits either input again.
    assert.deepEqual(input, { session_id: 'sample', limit: 120, order: 'latest' })
    return { session_id: 'sample', rows, next_cursor: null }
  } }
  const hermes = { client: (profile: string) => { assert.equal(profile, 'atlas'); return client } } as unknown as Pick<Hermes, 'client'>
  assert.deepEqual([...await Delivery.confirm(hermes, 'atlas', 'sample', entries)], ids)
  assert.deepEqual(calls, ['session.transcript'])
  const base = { ...emptyThread('atlas', 'sample'), sid: 'sample', generation: 3 }
  const stored = { ...base, rows: toMessages(rows) }
  assert.deepEqual(stored.rows[0].inputIds, ids)
  for (const owner of ['own-scope', 'peer-lease']) {
    const sent = sentHistory(base, owner, 100)
    const previous = { ...base, rows: entries.map(entry => ({ id: entry.id, text: entry.text,
      role: 'user' as const, time: 100, sent })) }
    const merged = mergeSentHistory(previous, stored, owner)
    assert.deepEqual(merged.map(row => row.id), ['row:42'])
    assert.equal(merged[0].text, 'Blue\n\nGreen')
    assert.equal(merged[0].delivery, undefined)
    assert.deepEqual(mergeSentHistory({ ...base, rows: merged }, stored, owner), merged)
  }
  assert.deepEqual(calls, ['session.transcript'])
})
