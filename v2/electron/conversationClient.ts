import { unconfirmedDelivery } from '../src/shared/linkedBots'
import type { LinkedClient } from './linkedChat'
import type { GatewaySourceBroker } from './gatewaySourceBroker'

/** All methods are bound to one main-owned transport. No renderer-provided
 * method/host/path is accepted here. Recheck before and after each adapter call. */
export function conversationClient(broker: GatewaySourceBroker, account: string, id: string,
  create: (id: string, check: () => void, speech: () => import('../src/shared/sourceSpeech').SourceSpeech | undefined) => LinkedClient): LinkedClient {
  const lease = broker.conversation(id, create)
  return new Proxy(lease.client, {
    get(target, key) {
      if (key === 'owner') return { account, generation: lease.generation }
      if (key === 'check') return lease.check
      if (key === 'speechChoice') return () => {
        try { return target.hermes ? lease.speech() : undefined } catch { return undefined }
      }
      // Local grant metadata only, read while retiring a revoked lease.
      if (key === 'keep') return target.keep?.bind(target)
      if (key === 'cancelDictation') return () => target.cancelDictation?.()
      // This synchronous, result-free owner navigation can itself open the
      // source window and revoke this lease. Check before it, never reroute.
      if (key === 'speechSettings') return target.speechSettings ? () => { lease.check(); target.speechSettings!() } : undefined
      if (key === 'close') return () => { target.cancelDictation?.(); lease.close(); target.close() }
      const method = Reflect.get(target, key)
      if (typeof method !== 'function') return method
      // Projecting a read-only update must still close active recording UI
      // when a permission change has already revoked the adapter.
      if (key === 'supportsSide') return () => {
        try { lease.check() } catch { return false }
        return target.supportsSide?.() === true
      }
      return async (...args: unknown[]) => {
        let returned = false
        let proof: import('../src/shared/types').Receipt | undefined
        try {
          return await lease.run(async client => {
            const result = await Reflect.apply(Reflect.get(client, key), client, args)
            returned = true
            if (key === 'send') {
              const receipt = result as import('../src/shared/types').Receipt
              if (receipt?.confirmed === true) proof = receipt
            }
            return result
          })
        } catch (error) {
          // Retire only the original pending job; never forward peer metadata.
          if (proof) return {sid:proof.sid, status:'terminal', run:'', confirmed:true}
          if (key === 'send' && returned) throw Error(unconfirmedDelivery)
          throw error
        }
      }
    },
  })
}
