import { record } from '../../src/shared/identity'
import type { MailFilter } from './googleApps'
import { HostError } from './types'

export const mailSetup = 'Connect Gmail in Apple Mail for the owner Bot in Connect Apps on the Mac, then save again.'
export const mailReview = 'Keep HQ in front on the Mac and approve inbox checks there.'
export const mailFailure = 'Check Mail and the owner Bot’s access on the Mac. HQ will try again.'
export const mailChanged = 'Access changed. Review the owner Bot and save the workflow again.'

export function senderAddress(raw: unknown) {
  if (typeof raw !== 'string' || raw.length > 254 || raw.includes('..') || raw.includes('.@') ||
      !/^[a-zA-Z0-9_+%-][a-zA-Z0-9._+%-]{0,63}@[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+$/.test(raw))
    throw new HostError('INVALID_REQUEST', 'Enter one full sender email address.')
  return raw.toLowerCase()
}

/** The address filters untrusted metadata. It is never proof of identity or permission. */
export function mailInputs(raw: unknown, filter: MailFilter) {
  if (!Array.isArray(raw) || raw.length > 50) throw Error()
  return raw.flatMap(item => {
    const { id, sender, received, subject } = record(item)
    if (sender !== filter.sender || typeof received !== 'number' || !Number.isSafeInteger(received) ||
        received <= filter.since || received > filter.until || typeof id !== 'string' || !/^[0-9]{1,20}$/.test(id) ||
        typeof subject !== 'string' || subject.length > 500) return []
    return [{ id, received, input: JSON.stringify({ sender, subject, received: new Date(received).toISOString() }) }]
  }).sort((a, b) => a.received - b.received)
}
