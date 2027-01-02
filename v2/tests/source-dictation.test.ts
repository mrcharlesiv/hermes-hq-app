import test from 'node:test'
import assert from 'node:assert/strict'
import { SourceDictation } from '../electron/sourceDictation'
import type { OpenRecognizer } from '../electron/liveWords'
import type { SourceSpeech } from '../src/shared/sourceSpeech'
const id = '11111111-1111-1111-1111-111111111111'
const start = { action: 'start' as const, id, profile: 'jasper', source: 'gateway' as const, language: 'system', conversation: false }
function fixture(choice: SourceSpeech['choice']) {
  let value: SourceSpeech | undefined = { choice, revision: 'one' }
  let valid = true
  const destinations: string[] = [], languages: string[] = [], audio: number[] = []
  const open: OpenRecognizer = async (q, report) => {
    destinations.push(q.source)
    languages.push(q.language)
    return { audio: bytes => audio.push(bytes.length), finish: () => report('{"type":"final","transcript":"Owner words"}'), cancel() {} }
  }
  const words = new SourceDictation(() => { if (!valid) throw Error('revoked') }, () => value, open)
  return { words, destinations, languages, audio, revoke() { value = { choice: 'off', revision: 'two' } }, replace() { valid = false }, older() { value = undefined } }
}
for (const choice of ['mac', 'gateway'] as const) test(`${choice} chooses only its owner-approved recognizer, ignoring the supplied source`, async () => {
  const f = fixture(choice)
  await f.words.run(start, 'one')
  await f.words.run({ action: 'audio', id, profile: 'jasper', data: new ArrayBuffer(3200) }, 'one')
  const answer = await f.words.run({ action: 'finish', id, profile: 'jasper' }, 'one')
  assert.deepEqual(f.destinations, [choice])
  assert.deepEqual(f.audio, [3200])
  assert.equal(answer.text, 'Owner words')
})
test('off, missing choice, older source and stale choice send no audio', async () => {
  const f = fixture('off')
  await assert.rejects(f.words.run(start, 'one'))
  f.older()
  await assert.rejects(f.words.run(start, 'one'))
  assert.deepEqual(f.destinations, [])
  const enabled = fixture('gateway')
  await assert.rejects(enabled.words.run(start, 'stale'))
  assert.deepEqual(enabled.destinations, [])
})
test('revocation and account replacement discard an active take before audio or text can cross', async () => {
  for (const replace of [false, true]) {
    const f = fixture('gateway')
    await f.words.run(start, 'one')
    if (replace) f.replace(); else f.revoke()
    await assert.rejects(f.words.run({ action: 'audio', id, profile: 'jasper', data: new ArrayBuffer(3200) }, 'one'))
    await assert.rejects(f.words.run({ action: 'finish', id, profile: 'jasper' }, 'one'))
    assert.deepEqual(f.audio, [])
  }
})
test('the chosen recognition language reaches the recognizer without affecting the destination', async () => {
  for (const language of ['pl-PL', 'system']) {
    const f = fixture('mac')
    await f.words.run({ ...start, language }, 'one')
    assert.deepEqual(f.languages, [language])
    assert.deepEqual(f.destinations, ['mac'])
    f.words.close()
  }
  const f = fixture('mac')
  await assert.rejects(f.words.run({ ...start, language: '--install' }, 'one'))
  assert.deepEqual(f.destinations, [])
})
