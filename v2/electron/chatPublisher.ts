import { AsyncLocalStorage } from 'node:async_hooks'
import { randomUUID } from 'node:crypto'
import type { DesktopEvent } from '../src/shared/types'

// A channel is a receipt of admission, never an address a caller can supply.
// A new window/account gets a new one. The cycle also covers engines without
// a socket number, and gaps before the first lazy client is allocated.
export class ChatPublisher {
  readonly channel = randomUUID()
  private cycles = new Map<string, number>()
  private calls = new AsyncLocalStorage<{ profile: string; cycle: number; socket?: number; attempt?: string }>()
  constructor(private valid: () => boolean, private socket: (profile: string) => number | undefined) {}
  private stamp(profile: string) {
    return { profile, cycle: this.cycles.get(profile) ?? 0, socket: this.socket(profile) }
  }
  run<T>(q: { profile: string; uploadAttempt?: string }, send: () => T) {
    if (!this.valid()) throw Error('Reopen the original gateway.')
    return this.calls.run({ ...this.stamp(q.profile), attempt: q.uploadAttempt }, send)
  }
  event(ev: DesktopEvent) {
    if (ev.kind !== 'upload' && ev.kind !== 'sendSaved' && ev.kind !== 'openingHistory' &&
        ev.kind !== 'connection' && ev.kind !== 'chat' && ev.kind !== 'request' &&
        ev.kind !== 'usageChanged') return ev
    // A lost admission ends the content, never the notice that the socket is gone.
    if (!this.valid() && !(ev.kind === 'connection' && ev.state !== 'online')) return
    // Files emits profile-less progress, occasionally after cancellation. Do
    // not look up a running send by message ID or tag it with today's socket.
    const call = ev.kind === 'upload' || ev.kind === 'sendSaved' || ev.kind === 'openingHistory' ? this.calls.getStore() : undefined
    const profile = ev.kind === 'upload' ? call?.profile : ev.profile
    if (!profile || (call && call.profile !== profile) || (ev.kind === 'sendSaved' && !call)) return
    const now = this.stamp(profile)
    // The journal notice reports this Mac's own disk. It keeps the stamp of
    // its call; progress and pages of a replaced socket or account end here.
    const stale = !!call && (call.cycle !== now.cycle || (call.socket !== undefined && call.socket !== now.socket))
    if (stale && ev.kind !== 'sendSaved') return
    if (stale) return { ...ev, chatStamp: { channel: this.channel, profile, cycle: call!.cycle, socket: call!.socket, attempt: call!.attempt } }
    if ((ev.kind === 'connection' && ev.state !== 'online') || (ev.kind === 'usageChanged' && ev.accounts))
      this.cycles.set(profile, now.cycle + 1)
    return { ...ev, chatStamp: { channel: this.channel, ...now, attempt: call?.attempt } }
  }
}
