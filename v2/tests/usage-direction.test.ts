import { test } from 'node:test'
import assert from 'node:assert/strict'
import { allowanceReading, usageDirection, usageDirectionKey } from '../src/shared/usageDirection'
import { allowedSetting } from '../src/shared/sync'
import { resetTheme } from '../src/shared/macTheme'

test('provider direction defaults left, stays device local and resets with Appearance only', () => {
  assert.equal(usageDirection(undefined), 'left')
  assert.equal(usageDirection('invalid'), 'left')
  assert.equal(usageDirection('used'), 'used')
  assert.equal(allowedSetting(usageDirectionKey), false)
  const values = { [usageDirectionKey]: 'used', 'hqn.workingRing': true }
  assert.equal(resetTheme(values, false)[usageDirectionKey], 'used')
  assert.equal(resetTheme(values, false, true)[usageDirectionKey], undefined)
})

test('provider figures complement at reported precision; unknown never becomes zero', () => {
  for (const left of [0, 8, 24, 62, 84.5, 100]) {
    const a = allowanceReading(left, 'left', 0)!
    const b = allowanceReading(left, 'used', 0)!
    assert.equal(Number.parseFloat(a.percent) + Number.parseFloat(b.percent), 100)
    assert.equal(a.fill + b.fill, 100)
    assert.equal(b.text, b.percent + ' used')
  }
  assert.equal(allowanceReading(84.25, 'used', 2)?.percent, '15.75%')
  for (const left of [undefined, null, NaN, Infinity]) {
    assert.equal(allowanceReading(left, 'used', 0), undefined)
  }
  assert.equal(allowanceReading(100, 'used', 0)?.fill, 0)
})
