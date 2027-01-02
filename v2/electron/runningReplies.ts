import type { GatewayClient } from '../vendor/hermes/node/gateway-client'
import { record, string } from '../src/shared/identity'

type Frame = { type: string; session_id?: string; payload?: unknown }
type Flight = { sid: string; changed: boolean }

const counts = new WeakMap<object, RunningReplies>()
export const repliesOf = (client: object) => counts.get(client)

/** The replies one connection knows are being written. A busy gateway can be slow to answer a check, so the
 * connection is given a second chance while this is above zero. */
export class RunningReplies {
  private running = new Set<string>()
  private flights = new Set<Flight>()
  private sending = 0
  /** Every connection to the same gateway, this one included. One busy Bot slows the answers to all of them. */
  total = () => this.size

  get size() {
    return this.running.size + this.sending
  }

  follow(client: GatewayClient) {
    counts.set(client, this)
    client.on('event', (event: Frame) => this.event(event))
    client.on('exit', () => this.running.clear())
  }

  event({ type, session_id: sid, payload }: Frame) {
    if (type === 'gateway.reconnecting') this.running.clear()
    // This one goes to every connection, and only its contents name the chat.
    if (type === 'session.reclaimed') return this.set(string(record(payload).stored_session_id) || sid || '', false)
    if (!sid) return
    if (type === 'message.start') this.set(sid, true)
    else if (type === 'message.complete' || type === 'error') this.set(sid, false)
    else if (type === 'session.info') {
      const { running } = record(payload)
      if (typeof running === 'boolean') this.set(sid, running)
    }
  }

  /** Opening a chat says whether it is replying. A message on its way counts until the gateway has answered it. */
  async request<T>(method: string, params: Record<string, unknown>, send: () => Promise<T>): Promise<T> {
    const submit = method === 'prompt.submit'
    if (!submit && method !== 'session.resume') return send()
    const sid = string(params.session_id)
    const flight = { sid, changed: false }
    this.flights.add(flight)
    if (submit) this.sending++
    try {
      const result = await send()
      const { running, status } = record(result)
      // An event that came meanwhile is newer than this answer.
      if (sid && !flight.changed) {
        if (submit ? status === 'started' : typeof running === 'boolean') this.set(sid, submit || running === true)
      }
      return result
    } finally {
      this.flights.delete(flight)
      if (submit) this.sending--
    }
  }

  private set(sid: string, running: boolean) {
    for (const flight of this.flights) if (flight.sid === sid) flight.changed = true
    if (running) this.running.add(sid)
    else this.running.delete(sid)
  }
}
