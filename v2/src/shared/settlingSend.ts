import type { Message } from './types'

export const uploadBackoff = [2500, 7500, 20000, 45000]
export const receiptBackoff = [1500, 4000, 10000, 25000, 60000]

export const unconfirmedSend = 'We couldn’t tell whether your message arrived.'

// Old journal rows have no stage proof. They may only be read back, never replayed.
// A decision is not an ordinary send, even when it has an admission ID.
export const settlingSend = (m: Message) => !m.decision && !m.failure?.readOnly && !!m.delivery &&
  (m.failure ? (m.failure.retry || (m.failure.stage === 'unanswered' && !m.failure.exhausted))
    : m.delivery === 'unknown')
