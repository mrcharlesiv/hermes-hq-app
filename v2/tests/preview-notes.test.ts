import test from 'node:test'
import assert from 'node:assert/strict'
import { GatewaySourceBroker } from '../electron/gatewaySourceBroker'
import { DirectoryReader } from '../electron/gatewayDirectory'

test('preview diagnostics settle once, contain counts only, and allow one changed note after ten minutes without RPCs', () => {
  let now = 0, reads = 0, enabled = true, state = 'connecting'
  const lines: string[] = []
  const bots = ['absent', 'quiet', 'empty', 'failed'].map(profile => ({ profile, name: 'Private fixture label', unread: 0, working: false }))
  const reasons = new Map(bots.map(bot => [bot.profile, bot.profile]))
  const broker = new GatewaySourceBroker(() => [{ id: 'private-source-id', name: 'Private gateway label', generation: 'one', permissions: 'read',
    presence: () => ({ state, bots }) as any, read: async () => { reads++; return { state: 'online', bots } },
    preview: () => undefined, previewReason: (profile: string) => reasons.get(profile) as 'absent' | 'quiet' | 'empty' | 'failed' | undefined, close() {} }], undefined, () => now)
  ;(broker.start as any)(1, 'view', () => {}, () => enabled, (line: string) => lines.push(line))
  assert.deepEqual([...lines], [])
  state = 'online'; broker.changed()
  assert.deepEqual([...lines], ['missing previews absent=1 quiet=1 empty=1 failed=1'])
  reasons.set('quiet', 'empty')
  for (let second = 1; second < 600; second++) { now = second * 1000; broker.changed() }
  assert.equal(lines.length, 1)
  now = 600_000; broker.changed()
  assert.deepEqual([...lines], ['missing previews absent=1 quiet=1 empty=1 failed=1', 'missing previews absent=1 quiet=0 empty=2 failed=1'])
  reasons.set('failed', 'empty'); now = 1_200_000; broker.changed()
  assert.equal(lines.length, 2)
  enabled = false; broker.changed()
  broker.stop(1, 'view')
  ;(broker.start as any)(1, 'next', () => {}, () => enabled, (line: string) => lines.push(line))
  assert.equal(lines.length, 2)
  enabled = true; broker.changed()
  assert.equal(lines.length, 3)
  assert.equal(reads, 0)
  for (const line of lines) assert.match(line, /^missing previews absent=\d+ quiet=\d+ empty=\d+ failed=\d+$/)
  broker.stop(1, 'next')
})

test('directory diagnostic reasons retain no snippet text and reset with the reader', async () => {
  let reads = 0
  const reader = new DirectoryReader(() => ({ start() {}, drain() {}, kill() {}, request: async () => {
    reads++
    return { profiles: [
      { name: 'absent', path: '' },
      { name: 'quiet', path: '', canonical_session: { id: 'quiet-main', preview: "Message from agent 'orbit': private words" } },
      { name: 'empty', path: '', canonical_session: { id: 'empty-main', preview: '' } },
      { name: 'ordinary', path: '', canonical_session: { id: 'ordinary-main', preview: 'A **visible** reply.' } },
    ] }
  } }) as any)
  await reader.read(true)
  assert.equal((reader as any).previewReason('absent'), 'absent')
  assert.equal((reader as any).previewReason('quiet'), 'quiet')
  assert.equal((reader as any).previewReason('empty'), 'empty')
  assert.equal((reader as any).previewReason('ordinary'), undefined)
  assert.equal(reads, 1)
  reader.close()
  assert.equal((reader as any).previewReason('quiet'), undefined)
})
