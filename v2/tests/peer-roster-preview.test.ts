import test from 'node:test'
import assert from 'node:assert/strict'
import { DirectoryReader } from '../electron/gatewayDirectory'
import { GatewaySourceBroker } from '../electron/gatewaySourceBroker'

const rows = [
  { name: 'default', path: '', canonical_session: { id: 'default-main', resolved_id: 'default-main', preview: 'The default reply.' } },
  { name: 'missing', path: '', canonical_session: null },
  { name: 'empty', path: '', canonical_session: { id: 'empty-main', resolved_id: 'empty-main', preview: '' } },
  { name: 'quiet', path: '', canonical_session: { id: 'quiet-main', resolved_id: 'quiet-main', preview: "Message from agent 'orbit': internal exchange" } },
  { name: 'scheduled', path: '', canonical_session: { id: 'scheduled-main', resolved_id: 'scheduled-main', preview: '[Scheduled wake: daily-check]\nCheck lights.' } },
  { name: 'ordinary', path: '', canonical_session: { id: 'ordinary-main', resolved_id: 'ordinary-main', preview: 'The **ordinary** reply.' } },
]

test('closed peer previews preserve ordinary secondary Bots but do not invent absent or quiet text', async () => {
  const calls: string[] = []
  const reader = new DirectoryReader(() => ({ start() {}, drain() {}, kill() {}, request: async (method: string) => {
    calls.push(method)
    return { profiles: rows }
  } }) as any)
  const presence = await reader.read(true)
  assert.doesNotMatch(JSON.stringify(presence), /default reply|ordinary.*reply|internal exchange|Check lights/)
  assert.equal(reader.preview('default'), 'The default reply.')
  assert.equal(reader.preview('ordinary'), 'The ordinary reply.')
  for (const profile of ['missing', 'empty', 'quiet', 'scheduled']) assert.equal(reader.preview(profile), undefined, profile)
  assert.deepEqual(calls, ['profiles.list'])
  reader.close()
  assert.equal(reader.preview('default'), undefined)
  assert.equal(reader.preview('ordinary'), undefined)
})

test('view.previews gates the whole peer view, not just its default Bot', async () => {
  let words = false
  const presence = { state: 'online' as const, bots: rows.map(row => ({ profile: row.name, name: row.name, unread: 0, working: false })) }
  const broker = new GatewaySourceBroker(() => [{ id: 'peer', name: 'This Mac', generation: 'one', permissions: 'list', presence: () => presence,
    read: async () => presence, preview: profile => profile === 'default' || profile === 'ordinary' ? 'A visible reply.' : undefined, close() {} }])
  broker.start(1, 'view', () => {}, () => words)
  await new Promise(resolve => setTimeout(resolve, 0))
  assert(broker.snapshot(1, 'view')[0].bots.every(bot => !bot.preview))
  words = true
  broker.changed()
  const shown = broker.snapshot(1, 'view')[0].bots.filter(bot => bot.preview).map(bot => bot.profile).sort()
  assert.deepEqual(shown, ['default', 'ordinary'])
  broker.stop(1, 'view')
})
