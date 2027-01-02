import assert from 'node:assert/strict'
import test from 'node:test'
import { emptyThread, eventIn, toMessages } from '../src/shared/messages'
import { mergeSentHistory, sentHistory } from '../src/shared/sentHistory'
import type { Message } from '../src/shared/types'

test('main merge keeps pooled send identities while restoring a compact step and a quiet finished reply', () => {
  const base = { ...emptyThread('atlas', 'sample'), sid: 'sample', storedId: 'sample', epoch: 'one', generation: 3 }
  for (const owner of ['own-scope', 'peer-lease']) {
    const sent = sentHistory(base, owner, 100)
    const step: Message = { id: 'tool:run:k', callId: 'k', run: 'run', role: 'tool', name: 'terminal', text: 'Command', args: JSON.stringify({ command: 'sample' }, null, 2), result: 'done', time: 100 }
    const previous = { ...base, rows: [
      { id: 'blue', role: 'user' as const, text: 'Blue', time: 100, sent },
      { id: 'green', role: 'user' as const, text: 'Green', time: 100, sent }, step,
    ] }
    const rows = toMessages([
      { row_id: 42, role: 'user', content: 'Blue\n[Attached to this message: image 1]\n\nGreen\n[Attached to this message: image 2]\n\n@image:/fixture/blue.png\n@image:/fixture/green.png', display_metadata: { submission_ids: ['blue', 'green'] } },
      { role: 'tool', tool_call_id: 'k', name: 'terminal', args: { command: 'sample' }, compact_exit_code: 0, is_error: false },
      { row_id: 44, role: 'assistant', content: 'Ready.' },
    ])
    const page = { ...base, rows }
    const merged = mergeSentHistory(previous, page, owner)
    assert.deepEqual(merged.map(m => m.id), rows.map(m => m.id))
    assert.equal(merged.filter(m => m.role === 'user').length, 1)
    assert.equal(merged[0].text, 'Blue\n\nGreen')
    assert.deepEqual(merged[0].inputIds, ['blue', 'green'])
    assert.equal(merged[1].result, 'done')
    assert.deepEqual(mergeSentHistory({ ...base, rows: merged }, page, owner), merged)
    const event = (type: string, payload: Record<string, unknown>, seq: number) => ({ kind: 'chat' as const, profile: 'atlas', sid: 'sample', epoch: 'one', generation: 3, run: 'run', type, payload, seq })
    let live = eventIn(base, event('tool.start', { tool_id: 'k', name: 'terminal', args: 'sample' }, 1))
    live = eventIn(live, event('message.complete', { text: 'Ready.' }, 2))
    live = eventIn(live, event('tool.complete', { tool_id: 'k', name: 'terminal', result_text: 'done' }, 3))
    assert.equal(live.running, false)
    assert.equal(live.activity, undefined)
    assert.equal(merged.at(-1)?.text, 'Ready.')
  }
})
