import assert from 'node:assert/strict'
import test from 'node:test'
import { emptyThread, eventIn } from '../src/shared/messages'

for (const type of ['status.update', 'tool.generating']) test(`${type} takes over a hidden interrupted generation even without start or complete`, () => {
  const chat = { ...emptyThread('jasper'), sid: 'main', generation: 1, epoch: 'one', running: true,
    activity: 'Stopping…', turn: { id: 'notice', since: 1 },
    queued: [{ admission_id: 'chosen' }, { admission_id: 'later' }] as never,
    rows: [{ id: 'one', role: 'user' as const, run: 'chosen', text: 'Check the plan', delivery: 'queued' as const, time: 12 }] }
  const frame = { kind: 'chat' as const, profile: 'jasper', sid: 'main', epoch: 'one', generation: 2, run: 'chosen', type, payload: { text: 'Reading' } }
  const next = eventIn(chat, frame, 50)
  assert.notEqual(next.activity, 'Stopping…')
  assert.equal(next.turn?.id, 'chosen')
  assert.equal(next.turn?.since, 50)
  assert.deepEqual(next.queued.map(q => q.admission_id), ['later'])
  assert.equal(next.rows[0].delivery, undefined)
  assert.equal(eventIn(next, { ...frame, generation: 1, run: 'notice', type: 'message.complete' }), next)
})

test('status can advance the turn before the first admission arrives', () => {
  const chat = { ...emptyThread('jasper'), sid: 'main', generation: 1, epoch: 'one', running: true,
    activity: 'Stopping…', turn: { id: 'notice', since: 1 },
    queued: [{ admission_id: 'chosen' }] as never }
  const frame = { kind: 'chat' as const, profile: 'jasper', sid: 'main', epoch: 'one', generation: 2, type: 'status.update', payload: {} }
  const advanced = eventIn(chat, frame, 50)
  assert.notEqual(advanced.activity, 'Stopping…')
  assert.equal(advanced.queued.length, 1)
  const started = eventIn(advanced, {...frame, type:'tool.generating', run:'chosen'}, 55)
  assert.equal(started.queued.length, 0)
  const snapshot = eventIn(chat, {...frame, type:'session.info', payload:{running:true, pending:[{admission_id:'chosen',status:'started'}]}}, 55)
  assert.equal(snapshot.turn?.id, 'chosen')
  assert.equal(snapshot.queued.length, 0)
  assert.notEqual(snapshot.activity, 'Stopping…')
})
