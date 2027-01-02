import { createHash } from 'node:crypto'
import { JsonRpcGatewayError } from '../../vendor/hermes/json-rpc-channel'
import type { CanonicalSubmitParams as Params } from '../../vendor/hermes/gateway-contract.generated'

export const conflict = (typed: boolean) => new JsonRpcGatewayError('refused', {code:4001, data:{reason:'admission_conflict',
  ...(typed && {field:'request_id', detail:'this request id was already admitted with another payload'})}})

// The admission belongs to the principal and original target, not a socket,
// credential, attachment path, displayed text or current execution.
export class Authority {
  stored = new Map<string,{fingerprint:string; at:number}>()
  executions = 0
  calls: Params[] = []
  media = new Map<string,string>()
  now = Date.now()
  bare = false
  admit(p: Params, principal = 'owner', profile = 'jasper') {
    this.calls.push(structuredClone(p))
    const key = JSON.stringify([principal,p.session_id,p.input_id])
    const fingerprint = createHash('sha256').update(JSON.stringify({...p, attachments:p.attachments?.map(a => {
      if (!this.media.has(a.path)) throw Error('Missing fixture upload')
      return [this.media.get(a.path),a.mime]
    })},(_key,value)=>value && !Array.isArray(value) && typeof value === 'object'
      ? Object.fromEntries(Object.keys(value).sort().map(k=>[k,value[k]])) : value)).digest('hex')
    const prior = this.stored.get(key)
    if (!prior || this.now - prior.at >= 7 * 86400000) {
      this.stored.set(key,{fingerprint,at:this.now}); this.executions++
    } else if (this.bare || prior.fingerprint !== fingerprint) throw conflict(!this.bare)
    return {ref:{session_id:p.session_id,profile_id:profile}, admission_id:'run-'+p.input_id, status:'terminal' as const, outcome:'completed'}
  }
}
