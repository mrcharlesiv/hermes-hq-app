import test from 'node:test'
import assert from 'node:assert/strict'
import { SourceSpeechChoices } from '../electron/sourceSpeechChoices'
import { speechChoice, type SourceSpeech } from '../src/shared/sourceSpeech'
import type { HostInfo } from '../src/shared/types'

const host = { platform: 'darwin', gatewayName: 'Studio' } as HostInfo

test('choice projection uses the single microphone rule and never defaults to gateway audio', () => {
  assert.equal(speechChoice(host, {}), 'off')
  assert.equal(speechChoice(host, { recognition: 'mac' }), 'mac')
  assert.equal(speechChoice(host, { gatewayTranscription: true }), 'gateway')
  assert.equal(speechChoice(host, { recognition: 'mac', gatewayTranscription: true }), 'mac')
  assert.equal(speechChoice({ ...host, readOnly: true }, { gatewayTranscription: true }), 'off')
  // OpenClaw chats use speech recognition on this Mac.
  assert.equal(speechChoice({ ...host, engine: 'openclaw' }, { recognition: 'mac' }), 'mac')
})
test('saved narrow answers survive closed owner windows, but not account replacement', () => {
  let data: Record<string, SourceSpeech> | undefined
  const file = { read: () => data, save(value: Record<string, SourceSpeech>) { data = structuredClone(value) }, clear() { data = undefined } }
  const store = new SourceSpeechChoices(file)
  assert.equal(store.read('older-source'), undefined)
  const mac = store.publish('studio:account-one', 'mac')
  assert.deepEqual(new SourceSpeechChoices(file).read('studio:account-one'), mac)
  assert.equal(new SourceSpeechChoices(file).read('studio:account-two'), undefined)
  const off = store.publish('studio:account-one', 'off')
  assert.notEqual(off.revision, mac.revision)
  assert.deepEqual(new SourceSpeechChoices(file).read('studio:account-one'), off)
})
test('a failed revocation save cannot revive a previous persisted grant', () => {
  let data: Record<string, SourceSpeech> | undefined = { account: { choice: 'gateway', revision: 'old' } }
  const file = { read: () => data, save() { throw Error('locked') }, clear() { data = undefined } }
  const store = new SourceSpeechChoices(file)
  assert.throws(() => store.publish('account', 'off'))
  assert.equal(data, undefined)
  assert.equal(store.read('account')?.choice, 'off')
  assert.equal(new SourceSpeechChoices(file).read('account'), undefined)
})
