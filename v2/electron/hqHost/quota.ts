import { say } from '../dialogText'
import type { DriverEnd, HQProviderID } from './types'

const hour = 3_600_000

// OpenAI durations have units (e.g. 1m2.5s or 250ms). A bare number could mean seconds or an epoch.
function duration(value: string) {
  const parts = /^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+(?:\.\d{1,3})?)s)?(?:(\d+)ms)?$/.exec(value)
  if (!parts) return 0
  const [, h = 0, m = 0, s = 0, ms = 0] = parts
  return Number(h) * hour + Number(m) * 60_000 + Math.round(Number(s) * 1000) + Number(ms)
}

// Reject normalized invalid calendar dates and local times.
function utc(value: string) {
  const match = /^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d{1,3}))?Z$/.exec(value)
  if (!match) return 0
  const at = Date.parse(value)
  return Number.isFinite(at) && new Date(at).toISOString() === match[1] + '.' + (match[2] ?? '').padEnd(3, '0') + 'Z' ? at : 0
}

/** A complete zero/reset pair on the same successful model response. Never guess from a retry delay. */
export function quotaReset(provider: HQProviderID, headers: Headers, now: number): number | undefined {
  const anthropic = provider === 'anthropic'
  let until = 0
  for (const unit of anthropic ? ['requests', 'tokens', 'input-tokens', 'output-tokens'] : ['requests', 'tokens']) {
    const remaining = anthropic ? 'anthropic-ratelimit-' + unit + '-remaining' : 'x-ratelimit-remaining-' + unit
    if (headers.get(remaining) !== '0') continue
    const reset = headers.get(remaining.replace('remaining', 'reset'))
    if (!reset || reset.length > 32) continue
    const at = anthropic ? utc(reset) : now + duration(reset)
    if (at > now && at <= now + hour) until = Math.max(until, at)
  }
  return until || undefined
}

export function rateLimited(clean: boolean, fallback: boolean): DriverEnd {
  return { reason: 'failed', error: { code: 'rateLimit', clean, ...(fallback && { fallback: true }),
    message: say('The model is rate limited. Try again after the limit resets.') } }
}
