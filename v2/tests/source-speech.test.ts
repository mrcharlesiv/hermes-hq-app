import test from 'node:test'
import assert from 'node:assert/strict'
import { GatewaySourceBroker, type GatewaySource } from '../electron/gatewaySourceBroker'

function fixture() {
  let choice = { choice: 'mac' as 'mac' | 'off' | 'gateway', revision: 'one' }
  let sources: GatewaySource[] = ['a', 'b'].map(id => ({ id, name: 'Studio', generation: id + ':account:1', permissions: 'write',
    speech: () => id === 'a' ? { choice: 'off' as const, revision: 'foreground' } : ({ ...choice, secret: 'must not cross' }), read: async () => ({ state: 'online', bots: [] }), close() {} }))
  const broker = new GatewaySourceBroker(() => sources)
  const lease = broker.conversation('b', () => ({}))
  return { broker, lease, change(value: typeof choice) { choice = value }, replace() { sources = sources.map(s => s.id === 'b' ? { ...s, generation: 'b:other-account:2' } : s) }, older() { delete sources[1].speech } }
}

test('speech answer is the effective choice only, scoped to the leased source', () => {
  const f = fixture()
  assert.deepEqual(f.lease.speech(), { choice: 'mac', revision: 'one' })
  assert.throws(() => f.broker.conversation('wrong-source', () => ({})))
  f.lease.close()
  assert.throws(() => f.lease.speech())
})
test('speech answer rejects stale generation and account change', () => {
  const f = fixture(); assert.equal(f.lease.speech()?.choice, 'mac'); f.replace()
  assert.throws(() => f.lease.speech())
})
test('speech choice changes and revocation do not leave a cached grant', () => {
  const f = fixture()
  f.change({ choice: 'gateway', revision: 'two' })
  assert.deepEqual(f.lease.speech(), { choice: 'gateway', revision: 'two' })
  f.change({ choice: 'off', revision: 'three' })
  assert.deepEqual(f.lease.speech(), { choice: 'off', revision: 'three' })
  f.broker.offline('b')
  assert.throws(() => f.lease.speech())
})
test('no choice and older sources never acquire microphone permission', () => {
  const f = fixture()
  f.change({ choice: 'off', revision: 'none' })
  assert.equal(f.lease.speech()?.choice, 'off')
  f.older()
  assert.equal(f.lease.speech(), undefined)
})
