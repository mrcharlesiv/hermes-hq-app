import assert from 'node:assert/strict'
import test from 'node:test'
import { toMessages } from '../src/shared/messages'
import { findQuoteSource } from '../src/shared/quoteTarget'

test('a quote jump cannot find a withheld Bot reply', () => {
  const rows = toMessages([
    { role: 'user', content: 'Confirm the fictional seed order.', row_id: 1 },
    { role: 'assistant', content: '[SILENT]', row_id: 2,
      display_metadata: { bot_reply_withheld: true, silence_admission_id: 'fictional-run' } },
    { role: 'user', content: '> Twelve packets on Friday.\n\nWhen?', row_id: 3 },
  ] as never[])
  assert.equal(rows.length, 2)
  assert.ok(rows.every((row) => !/SILENT|packets on Friday\.$/.test(row.text) || row.role === 'user'))
  assert.equal(findQuoteSource(rows.slice(0, -1) as never[], 'Twelve packets on Friday.', undefined, true), 'none')
  assert.equal(findQuoteSource(rows.slice(0, -1) as never[], '[SILENT]', undefined, true), 'none')
})
