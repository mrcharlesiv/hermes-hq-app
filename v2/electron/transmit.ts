import { errorText } from '../src/shared/identity'
import { randomUUID } from 'node:crypto'
import { GatewayTransportError } from '../vendor/hermes/gateway-failure'
import { JsonRpcGatewayError } from '../vendor/hermes/json-rpc-channel'
import type { Outgoing, Receipt, SendFailure } from '../src/shared/types'
import type { Recovery } from './recovery'

export type Assign = (sid: string, submitted?: string, exact?: import('../vendor/hermes/gateway-contract.generated').CanonicalSubmitParams) => void
import { uploadBackoff as delays } from '../src/shared/settlingSend'

/** A retry capability is spent synchronously in Recovery.track, before any
 * upload or await. A stale renderer, another window or a delayed reviewer
 * therefore cannot dispatch a second copy, even on a legacy gateway. */
export function transmit(
  journal: Recovery,
  q: Outgoing,
  work: (assigned: Assign) => Promise<Receipt>,
  warn: () => void,
): Promise<Receipt> {
  const previous = q.retryToken && journal.evidence(q.profile, q.sid ?? '').find(e => e.id === q.id)
  if (q.retryToken && (!previous || previous.failure?.token !== q.retryToken ||
      !previous.failure.retry || previous.text !== q.text || previous.submitted))
    return Promise.reject(Error('This message is no longer waiting.'))
  const attempt = previous ? (previous.failure?.attempt ?? 0) + 1 : 0
  let sid = q.sid ?? ''
  let submitted = false
  const unsent = (transient: boolean): SendFailure => {
    const retry = !!sid && transient && attempt < delays.length && !q.voice && !q.command &&
      !q.stopReply && !q.page && !q.reviewedShare && !q.files.some(f => f.missing)
    return { stage: 'unsent', retry, attempt,
      ...(transient && attempt >= delays.length && { exhausted: true }),
      ...(retry && { token: randomUUID(), due: Date.now() + delays[attempt] }) }
  }
  return journal.track<Receipt>(q, async save => {
    try {
      const result = await work((assigned, text, exact) => {
        sid = assigned
        save(sid, text, exact)
        if (text !== undefined) submitted = true
      })
      return result.status === 'unknown'
        ? { ...result, failure: { stage: 'unanswered', retry: false } }
        : result
    } catch (error) {
      const transport = error instanceof GatewayTransportError
      const refusal = error instanceof JsonRpcGatewayError && error.code !== -32603
      const failure: SendFailure = !submitted ? unsent(transport)
        : { stage: refusal ? 'refused' : 'unanswered', retry: false }
      if (failure.stage !== 'unanswered') failure.reason = error instanceof Error
        ? errorText(error instanceof JsonRpcGatewayError ? String(error) : error) : 'Not sent'
      return { sid, status: failure.stage === 'unanswered' ? 'unknown' : failure.stage, run: '', failure }
    }
  }, warn, () => unsent(true))
}
