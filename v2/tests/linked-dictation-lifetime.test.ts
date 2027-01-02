import { test } from 'node:test'
import assert from 'node:assert/strict'
import { cancelLinkedDictation, retainLinkedDictation } from '../src/linkedDictationLifetime'

test('navigation cancels an embedded take once, without bypassing ordinary recording guards', () => {
  assert.equal(cancelLinkedDictation(), false)
  let cancelled = 0
  const release = retainLinkedDictation(() => cancelled++)
  assert.equal(cancelLinkedDictation(), true)
  assert.equal(cancelLinkedDictation(), false)
  release()
  assert.equal(cancelled, 1)
})

test('a stale unmount cannot unregister a successor embedded take', () => {
  let old = 0, current = 0
  const releaseOld = retainLinkedDictation(() => old++)
  const releaseCurrent = retainLinkedDictation(() => current++)
  releaseOld()
  assert.equal(cancelLinkedDictation(), true)
  assert.equal(old, 0)
  assert.equal(current, 1)
  releaseCurrent()
})
