import assert from 'node:assert/strict'
import test from 'node:test'
import { DirectoryReader } from '../electron/gatewayDirectory'
import { GatewaySourceBroker, type GatewaySource } from '../electron/gatewaySourceBroker'
import { botRowPreview } from '../src/shared/chatPreview'
import { safePresence, shownPreviews, type BrowseSection } from '../src/shared/gateways'

const reply = (text: string, id = text) => ({ id, role: 'assistant' as const, text, time: 1 })
const tick = () => new Promise(resolve => setTimeout(resolve, 0))

test('a row shows the last message meant for the person, cleaned and bounded', () => {
  assert.equal(botRowPreview('**Kiln** is [booked](https://example.invalid/k).'), 'Kiln is booked.')
  for (const quiet of ['[SILENT]', 'Nothing to report — this run was silent', "Message from agent 'atlas': between us",
    '[ASYNC DELEGATION BATCH COMPLETE]', '```hq-card\n{"raw":true}', '', undefined])
    assert.equal(botRowPreview(quiet), '', String(quiet))
  assert.equal(botRowPreview('[SILENT]', [reply('The earlier answer.'), reply('[SILENT]')]), 'The earlier answer.')
  assert.equal(botRowPreview('x'.repeat(900)).length, 180)
})

test('menu presence never carries message text', () => {
  const bot = { profile: 'jasper', name: 'Jasper', unread: 0, working: false, preview: 'Private words' }
  assert.doesNotMatch(JSON.stringify(safePresence({ state: 'online', bots: [bot] }, true)), /Private words/)
  assert.deepEqual([...shownPreviews([bot, { ...bot, profile: 'long', preview: 'y'.repeat(900) }, { ...bot, profile: 'none', preview: 7 as any }])]
    .map(([id, text]) => [id, text.length]), [['jasper', 13], ['long', 180]])
})

test('text reaches only a live, allowed view and leaves with its source', async () => {
  let generation = '1', state: 'online' | 'offline' = 'online', allowed = true
  const bot = { profile: 'jasper', name: 'Jasper', unread: 0, working: false }
  const reported: unknown[] = []
  const source = (): GatewaySource => ({ id: 'studio', name: 'Studio', generation, permissions: 'list',
    read: async () => ({ state, bots: [bot] }), preview: () => 'Studio words ' + generation, close() {} })
  const broker = new GatewaySourceBroker(() => [source()], undefined, undefined, (_id, value) => reported.push(value))
  const sent: BrowseSection[][] = []
  broker.start(1, 'view', rows => sent.push(rows), () => allowed)
  await tick()
  const shown = () => sent.at(-1)![0].bots[0]?.preview
  assert.equal(shown(), 'Studio words 1')
  // Generic presence, the linked picker and background reporting get none.
  assert.doesNotMatch(JSON.stringify([broker.sections(), reported]), /Studio words/)
  const without: BrowseSection[][] = []
  broker.start(2, 'plain', rows => without.push(rows))
  await tick()
  assert.doesNotMatch(JSON.stringify(without), /Studio words/)
  allowed = false
  broker.changed()
  assert.equal(shown(), undefined)
  allowed = true
  generation = '2' // Another sign-in or account.
  broker.changed()
  assert.doesNotMatch(JSON.stringify(broker.snapshot(1, 'view')), /Studio words 1/)
  await tick()
  assert.equal(shown(), 'Studio words 2')
  state = 'offline'
  broker.offline('studio')
  assert.doesNotMatch(JSON.stringify(broker.snapshot(1, 'view')), /Studio words/)
  broker.stop(1, 'view')
  assert.throws(() => broker.snapshot(1, 'view'))
})

test('a closed gateway takes previews from the list it already reads and forgets them', async () => {
  const calls: string[] = []
  const reader = new DirectoryReader(() => ({
    start() {}, drain() {}, kill() {},
    request: async (method: string) => {
      calls.push(method)
      return { profiles: [['jasper', 'The kiln is booked.'], ['tulip', '[SILENT]']].map(([name, preview]) =>
        ({ name, path: '', canonical_session: { id: name + '-main', last_active: 1, preview } })) }
    },
  }) as any)
  const presence = await reader.read(true)
  assert.doesNotMatch(JSON.stringify(presence), /kiln/)
  assert.deepEqual([reader.preview('jasper'), reader.preview('tulip')], ['The kiln is booked.', undefined])
  assert.deepEqual(calls, ['profiles.list'])
  reader.close()
  assert.equal(reader.preview('jasper'), undefined)
})
