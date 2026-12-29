import test from 'node:test'
import assert from 'node:assert/strict'
import { ownerOf } from '../src/chatOwner'
import { Admissions, partition, settlementKey } from '../src/deliveryBook'
import { emptyThread } from '../src/shared/messages'

const a = ownerOf({ gatewayId: 'desk', pluginAccountScope: 'one' })
const b = ownerOf({ gatewayId: 'desk', pluginAccountScope: 'two' })
const c = ownerOf({ gatewayId: 'studio', pluginAccountScope: 'one' })

test('Repeated admissions and sessions cannot pick up files from another Bot, chat or owner', () => {
  let owner = a
  const queue = new Admissions(() => owner)
  const cache = partition(() => owner, () => new Map<string, number>())
  const payload = { profile: 'otto', sid: 'chat', id: 'original', files: [], text: 'One' }
  queue.set('run', payload, 'replacement')
  cache().set('otto::chat', 1)
  assert.equal(queue.get(payload, 'run', 'replacement')?.id, 'original')
  assert.equal(queue.get(payload, 'run', 'stale'), undefined)
  assert.equal(queue.get({ ...payload, profile: 'wren' }, 'run'), undefined)
  assert.equal(queue.get({ ...payload, sid: 'else' }, 'run'), undefined)
  for (owner of [b, c]) {
    assert.equal(cache().size, 0)
    assert.equal(queue.get(payload, 'run'), undefined)
    queue.delete(payload, 'run')
  }
  owner = a
  assert.equal(cache().size, 1)
  assert.equal(queue.get(payload, 'run'), payload)
})

test('Settlement timer is specific to owner, conversation, generation, admission and original input', () => {
  const thread = { ...emptyThread('otto'), sid: 'one' }
  const row = { time: 1, id: 'one', run: 'admission', role: 'user' as const, text: 'same' }
  const id = (owner = a, t = thread, m = row) => settlementKey(owner, 'otto::', t, m)
  assert.equal(new Set([id(), id(b), id(c), id(a, { ...thread, sid: 'two' }),
    id(a, { ...thread, generation: thread.generation + 1 }), id(a, thread, { ...row, run: 'other' }),
    id(a, thread, { ...row, id: 'two' })]).size, 7)
})
