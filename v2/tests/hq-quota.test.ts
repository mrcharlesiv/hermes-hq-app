import assert from 'node:assert/strict'
import test from 'node:test'
import { quotaReset } from '../electron/hqHost/quota'

const now = Date.UTC(2027, 0, 1, 12)
test('only matching, explicit zero/reset pairs with bounded, unambiguous durations count', () => {
  const read = (remaining: string, reset: string) => quotaReset('openai', new Headers({
    'X-RateLimit-Remaining-Requests': remaining, 'X-RateLimit-Reset-Requests': reset,
  }), now)
  for (const remaining of ['', '0.0', '0, 0', '1', '-1', '00', 'zero']) assert.equal(read(remaining, '1m'), undefined)
  for (const reset of ['', '0s', '-1s', '12', '1ms, 1ms', '60 seconds', '1h1ms', '1s1m', '1m1m', '1e3s', 'Infinity'])
    assert.equal(read('0', reset), undefined)
  assert.equal(read('0', '1m2.25s'), now + 62_250)
  assert.equal(read('0', '1h'), now + 3_600_000)
  assert.equal(read('0', '350ms'), now + 350)
  const headers = new Headers({
    'retry-after': '20', 'x-ratelimit-remaining-tokens': '0', 'x-ratelimit-reset-requests': '2m',
  })
  assert.equal(quotaReset('openai', headers, now), undefined)
  headers.set('x-ratelimit-reset-tokens', '2s')
  assert.equal(quotaReset('openai', headers, now), now + 2000)
  headers.set('x-ratelimit-remaining-requests', '0')
  assert.equal(quotaReset('openai', headers, now), now + 120_000)
  assert.equal(quotaReset('anthropic', headers, now), undefined)
})

test('Anthropic UTC resets must be valid, future, within an hour and for the exhausted dimension', () => {
  const read = (unit: string, reset: string, at = now) => quotaReset('anthropic', new Headers({
    ['anthropic-ratelimit-' + unit + '-remaining']: '0', ['anthropic-ratelimit-' + unit + '-reset']: reset,
  }), at)
  for (const unit of ['requests', 'input-tokens', 'output-tokens', 'tokens']) {
    assert.equal(read(unit, '2027-01-01T12:01:00.5Z'), now + 60_500)
    assert.equal(read(unit, '2027-01-01T12:01:00Z'), now + 60_000)
  }
  for (const reset of ['1h', '2027-01-01T12:00:00Z', '2027-01-01T12:01:00', '2027-01-01T13:00:01Z'])
    assert.equal(read('requests', reset), undefined)
  assert.equal(read('tokens', '2027-02-30T12:02:00Z', Date.UTC(2027, 2, 2, 12)), undefined)
})
