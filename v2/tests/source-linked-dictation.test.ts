import test from 'node:test'
import assert from 'node:assert/strict'
import { GatewaySourceBroker } from '../electron/gatewaySourceBroker'
import { conversationClient } from '../electron/conversationClient'
import { LinkedChats } from '../electron/linkedChat'
import { SourceDictation } from '../electron/sourceDictation'
import type { Bot, Chat } from '../src/shared/types'

async function fixture(mode: 'writable' | 'old' | 'claw' | 'readonly' = 'writable') {
  const destinations: string[] = [], audio: number[] = []
  const sources = ['a', 'b'].map(id => ({ id, name: 'Studio', generation: id + ':one', permissions: 'write',
    speech: () => ({ choice: 'gateway' as const, revision: 'one' }),
    read: async () => ({ state: 'online' as const, bots: [{ profile: 'jasper', name: 'Jasper', unread: 0, working: false }] }), close() {} }))
  const broker = new GatewaySourceBroker(() => sources)
  const bot = { id: 'jasper', name: 'Jasper', shape: 'blob', color: '#123456' } as Bot
  const links = new LinkedChats('a', { read: () => [{ id: 'b', name: 'Studio', all: false, bots: [{ profile: 'jasper', name: 'Jasper', individual: true }] }], save() {} },
    async () => sources.map(s => ({ id: s.id, name: s.name, state: 'online' as const, bots: [{ profile: 'jasper', name: 'Jasper', unread: 0, working: false }] })),
    id => conversationClient(broker, id + ':account', id, (source, check, speech) => {
      const dictation = new SourceDictation(check, speech, async (_, report) => {
        destinations.push(source)
        return { audio: bytes => audio.push(bytes.length), finish: () => report('{"type":"final","transcript":"Original owner"}'), cancel() {} }
      })
      return { hermes: mode !== 'claw', roster: async () => [bot], mainSession: async () => 'jasper-main',
        open: async () => ({ sid: 'jasper-main', running: false, generation: 1, rows: [], prompts: [], queued: [] }) as Chat,
        send: async () => { throw Error('This fixture never sends') }, close() { dictation.close() },
        dictate: mode === 'old' ? undefined : (words, revision) => dictation.run(words, revision), cancelDictation: () => dictation.close(),
        speechSettings: () => { destinations.push('settings:' + source); sources[1].generation = 'b:opened-window' } }
    }), () => mode === 'readonly', () => {})
  await links.list({})
  const view = await links.request({ action: 'open', id: 'b', profile: 'jasper', token: 'view' })
  assert.ok(view?.owner)
  const words = { action: 'start' as const, id: '11111111-1111-1111-1111-111111111111', profile: 'jasper', source: 'gateway' as const, language: 'system', conversation: false }
  const q = { token: 'view', scope: view.scope, owner: view.owner, revision: 'one', words }
  return { links, view, q, sources, destinations, audio }
}

test('settings navigation is owner-bound, returns no data, and may retire its closed-source lease', async () => {
  const f = await fixture()
  await assert.rejects(f.links.request({ action: 'speechSettings', token: 'wrong', scope: f.view.scope, owner: f.view.owner }))
  assert.deepEqual(f.destinations, [])
  assert.equal(await f.links.request({ action: 'speechSettings', token: 'view', scope: f.view.scope, owner: f.view.owner }), undefined)
  assert.deepEqual(f.destinations, ['settings:b'])
  await assert.rejects(f.links.request({ action: 'speechSettings', token: 'view', scope: f.view.scope, owner: f.view.owner }))
  assert.deepEqual(f.destinations, ['settings:b'])
  await assert.rejects(f.links.dictate(f.q))
  f.links.close()
})

for (const mode of ['old', 'claw', 'readonly'] as const) test(`${mode} sources expose no dictation answer and reject audio`, async () => {
  const f = await fixture(mode)
  assert.equal(f.view.speech, undefined)
  await assert.rejects(f.links.dictate(f.q))
  assert.deepEqual(f.destinations, [])
  f.links.close()
})

test('linked dictation rejects wrong source, owner, token and generation before opening any audio transport', async () => {
  const f = await fixture()
  for (const owner of [{ ...f.q.owner!, account: 'a:account' }, { ...f.q.owner!, generation: 'stale' }, { ...f.q.owner!, session: 'other-chat' }])
    await assert.rejects(f.links.dictate({ ...f.q, owner }))
  await assert.rejects(f.links.dictate({ ...f.q, token: 'other-window' }))
  await assert.rejects(f.links.dictate({ ...f.q, scope: 'stale' }))
  assert.deepEqual(f.destinations, [])
  f.links.close()
})
test('identical Jasper IDs route audio and final text only through B; disconnect rejects the old recording', async () => {
  const f = await fixture()
  await f.links.dictate(f.q)
  await f.links.dictate({ ...f.q, words: { action: 'audio', id: f.q.words.id, profile: 'jasper', data: new ArrayBuffer(3200) } })
  assert.deepEqual(f.destinations, ['b'])
  assert.deepEqual(f.audio, [3200])
  const answer = await f.links.dictate({ ...f.q, words: { action: 'finish', id: f.q.words.id, profile: 'jasper' } })
  assert.equal(answer.text, 'Original owner')
  await f.links.dictate({ ...f.q, words: { ...f.q.words, id: '22222222-2222-2222-2222-222222222222' } })
  f.sources[1].generation = 'b:other-account:two'
  await assert.rejects(f.links.dictate({ ...f.q, words: { action: 'audio', id: '22222222-2222-2222-2222-222222222222', profile: 'jasper', data: new ArrayBuffer(3200) } }))
  assert.deepEqual(f.audio, [3200])
  f.links.close()
})
