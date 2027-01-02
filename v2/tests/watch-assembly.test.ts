import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import test from 'node:test'

test('optional watch workspace assembly preserves phone files and build-owned icons', () => {
  const result = spawnSync(
    'python3',
    [fileURLToPath(new URL('./watch-assembly.py', import.meta.url)), '-v'],
    {
      encoding: 'utf8',
      timeout: 30_000,
    },
  )
  assert.equal(result.status, 0, result.stdout + result.stderr)
  assert.match(result.stderr, /Ran 5 tests/)
})
