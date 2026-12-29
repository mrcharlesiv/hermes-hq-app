import { bindChats, windowOwner, type ChatOwner } from './chatOwner'
import type { Bridge, DesktopEvent, HostInfo, Ops } from './shared/types'

export type ChatPort = Pick<Bridge,'listen'|'call'>
export type ChatStamp = { channel: string; profile: string; cycle: number; socket?: number; attempt?: string }
const ports = new WeakMap<ChatOwner,ChatPort>()
const retired = new WeakSet<ChatOwner>()
const withdrawals = new WeakMap<ChatOwner, Set<() => void>>()
export function withdrawOnClose(owner: ChatOwner | undefined, clear: () => void) {
  if (!owner) return
  let views = withdrawals.get(owner)
  if (!views) withdrawals.set(owner, views = new Set())
  views.add(clear)
  return () => views.delete(clear)
}
const unavailable: ChatPort = {
  async call() { throw Error('Reopen the original gateway.') },
  listen() { throw Error('Reopen the original gateway.') },
}
export function chatPort(owner?: ChatOwner) {
  if (!owner) return window.hq
  const port = ports.get(owner)
  if (port) return port
  return !retired.has(owner) && owner === windowOwner() ? window.hq : unavailable
}

// An admission is established by the host reply on this very port. The
// identifier on a frame is only a comparison, never a selector for a port.
export function admitPort(port: ChatPort, host: HostInfo, retire: (owner: ChatOwner, profile: string) => void) {
  if (!host.chatChannel) throw Error('Reopen the original gateway.')
  const owner = bindChats(host)
  if (ports.has(owner)) throw Error('This gateway is already attached.')
  ports.set(owner, port)
  retired.delete(owner)
  const clocks = new Map<string, { cycle: number; socket?: number; offline?: boolean }>()
  let closed = false
  function accept(ev: DesktopEvent) {
    const stamp = (ev as DesktopEvent & {chatStamp?: ChatStamp}).chatStamp
    if (closed || !stamp || stamp.channel !== host.chatChannel || !stamp.profile ||
        ('profile' in ev && ev.profile !== stamp.profile)) return
    // Correlated by its own open call and attempt, not by the socket clock.
    if (ev.kind === 'sendSaved') return stamp
    const { profile, cycle, socket } = stamp
    const last = clocks.get(profile)
    if (last && (cycle < last.cycle || (last.socket != null && (socket ?? -1) < last.socket))) return
    const link = ev.kind === 'connection'
    if (last?.offline && !link && ev.kind !== 'usageChanged') return
    if (last && !link && last.socket != null && socket !== last.socket) return
    if (last && link && last.socket != null && socket !== last.socket) retire(owner,profile)
    const offline = link ? ev.state !== 'online' : last?.offline
    const revoke = (link && offline) || (ev.kind === 'usageChanged' && ev.accounts)
    clocks.set(profile, {cycle: revoke ? cycle + 1 : cycle, socket, offline})
    return stamp
  }
  function close() {
    if (closed) return
    closed = true
    for (const clear of withdrawals.get(owner) ?? []) clear()
    withdrawals.delete(owner)
    ports.delete(owner)
    retired.add(owner)
    for (const profile of clocks.keys()) retire(owner,profile)
    clocks.clear()
  }
  return { owner, host, port, accept, close }
}

// The second production transport is the existing ticketed linked view,
// never another privileged home bridge. Keep one native subscription. Only
// deliver a snapshot to its original subscriber; never translate a ticket
// into a raw Bot, session, attachment or queue operation on the window host.
type Peer = Extract<DesktopEvent,{ kind:'linkedChat' }>
export class LinkedBook {
  private links = new Map<string,{ stream?: string }>()
  constructor(private port: ChatPort) {}
  listen(fn: (ev: Peer) => void) {
    return this.port.listen(ev => {
      if (ev.kind !== 'linkedChat') return
      const link = this.links.get(ev.token)
      if (!link || (link.stream && ev.view.stream && link.stream !== ev.view.stream)) return
      // A posted preview can arrive after the open reply. Its live alias
      // may now name another stored session; never replace the verified draft.
      if (link.stream && ev.view.opening) return
      if (link.stream && !ev.view.stream && !ev.view.disconnected &&
          !ev.view.ready && !ev.view.moved && !ev.view.blocked) return
      fn(ev)
    })
  }
  async request(q: Ops['linkedChat'][0]) {
    if (q.action === 'close') this.links.delete(q.token)
    if (q.action !== 'open') return this.port.call('linkedChat',q)
    const link: { stream?: string } = {}
    this.links.set(q.token, link)
    try {
      const view = await this.port.call('linkedChat',q)
      if (link !== this.links.get(q.token)) return
      link.stream = view?.stream
      if (q.resume) this.links.delete(q.resume)
      return view
    } catch (error) {
      if (link === this.links.get(q.token)) this.links.delete(q.token)
      throw error
    }
  }
}
