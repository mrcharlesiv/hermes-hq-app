import { chatPort, withdrawOnClose, type ChatPort } from './chatSources'
import type { ChatOwner } from './chatOwner'
import type { State } from './store'
import type { Viewing } from './shared/types'
import { chatLayout, isForeground, narrowQuery, overlayQuery, panelChatShown } from './shared/notifications'
import type { ViewingReason } from './shared/diagnostics'
import { threadMeta } from './threadViews'
import { windowHidden, onVisibilityChange, offVisibilityChange } from './windowVisibility'

export function viewingState(s: State, focused: boolean): { chats: Viewing[]; reason: ViewingReason } {
  const empty = (reason: ViewingReason) => ({ chats: [], reason })
  const visible = (chats: Viewing[]) => ({ chats, reason: 'visible' as const })
  if (!focused) return empty('no focus')
  if (!s.host) return empty('no owner')
  // Preview/viewer are retained file metadata, not visibility. The file modal
  // is covered by chatLayout just like every other dialog.
  if (s.modal === 'linkedChat')
    return s.gatewayOpen ? empty('covered') : s.linkedViewing ? visible([s.linkedViewing]) : empty('no owner')
  const layout = chatLayout(s)
  if (!layout.mainVisible && !layout.replyVisible) return empty('covered')
  if (s.gatewayTabs?.presentation && s.allGatewayTarget && !panelChatShown(s)) {
    if (!layout.mainVisible) return empty('covered')
    if (!s.allGatewaySections?.some(g => g.id === s.allGatewayTarget?.target.id && g.state === 'online'))
      return empty('not online')
    return s.linkedViewing ? visible([s.linkedViewing]) : empty('no owner')
  }
  if (s.gatewayTabs?.presentation &&
      !s.allGatewaySections?.some(g => g.id === s.gatewayTabs?.id && g.state === 'online'))
    return empty('not online')
  if (s.status !== 'online') return empty('not online')
  if (s.host.engine === 'openclaw' || s.host.readOnly) return empty('no owner')
  const chats: Viewing[] = []
  for (const key of [s.key, s.reply?.key]) {
    if (!key || !isForeground(key, s, focused)) continue
    const t = s.threads[key]
    // A runtime subscription ID need not identify a saved conversation.
    const bot = s.bots.find(b => b.id === t?.profile && !b.members && !b.hidden)
    if (!t?.sid || !t.storedId || t.subscriptionOnly || t.error || t.loading || t.cachedAt || !bot ||
        (!t.requested && bot.session && bot.session !== t.storedId)) continue
    if (!chats.some(c => c.profile === t.profile && c.session === t.storedId))
      chats.push({ profile: t.profile, session: t.storedId })
  }
  return chats.length ? visible(chats) : empty('not ready')
}

function viewingSlice(s: State) {
  const meta = threadMeta(s)
  return [
    s.chatOwner, s.gatewayTabs, s.allGatewayTarget, s.allGatewaySections,
    s.status,
    s.host,
    s.preview,
    s.viewer,
    s.modal,
    s.linkedViewing,
    s.gatewayOpen,
    s.key,
    s.reply?.key,
    s.workspace,
    s.manage,
    s.sidebarOpen,
    s.browserOpen,
    s.floatInfo,
    s.noChat,
    s.sessionPanel,
    s.prefs?.compact,
    s.bots,
    meta[s.key],
    s.reply?.key ? meta[s.reply.key] : undefined,
  ]
}

export function viewingChats(s: State, focused: boolean): Viewing[] {
  return viewingState(s, focused).chats
}

// Equal Bot/session strings on another owner still require withdrawal on
// the old port. A late rejection cannot reset the next owner's heartbeat.
export class ChatViews {
  private off?: () => void
  private last?: { owner?: ChatOwner; port: ChatPort; signature: string }
  report(owner: ChatOwner | undefined, chats: Viewing[], renew = false) {
    if (!chats.length) return this.clear()
    const port = chatPort(owner)
    if (this.last?.owner !== owner || this.last?.port !== port) this.clear()
    const signature = JSON.stringify(chats)
    if (!renew && signature === this.last?.signature) return
    this.off ??= withdrawOnClose(owner, () => this.clear())
    const lease = this.last = { owner, port, signature }
    void port.call('gatewayViewing', chats).catch(() => {
      if (this.last === lease) lease.signature = ''
    })
  }
  clear() {
    const lease = this.last
    this.last = undefined
    this.off?.()
    this.off = undefined
    if (lease) void lease.port.call('gatewayViewing', []).catch(() => {})
  }
}
export function startViewing(get: () => State, subscribe: (listener: () => void) => () => void) {
  const views = new ChatViews()
  let prevSlice: unknown[] | undefined
  let reason: ViewingReason | undefined
  const note = (next: ViewingReason) => {
    if (reason === next) return
    reason = next
    void window.hq.call('diagnostics', { action: 'viewing', state: next === 'visible' ? 'start' : 'stop', reason: next }).catch(() => {})
  }
  const send = (renew = false) => {
    const state = get()
    prevSlice = viewingSlice(state)
    const { chats, reason } = viewingState(state, document.hasFocus() && !windowHidden())
    note(reason)
    views.report(state.chatOwner, chats, renew)
  }
  const refresh = () => send()
  const onStore = () => {
    const next = viewingSlice(get())
    if (prevSlice && prevSlice.length === next.length && next.every((v, i) => Object.is(v, prevSlice![i]))) {
      return
    }
    prevSlice = next
    send()
  }
  const clear = () => {
    note('no focus')
    views.clear()
  }
  const stop = subscribe(onStore)
  const offEvents = window.hq.listen(event => { if (event.kind === 'awake' || event.kind === 'viewingRefresh') send(true) })
  const media = [matchMedia(narrowQuery), matchMedia(overlayQuery)]
  media.forEach(query => query.addEventListener('change', refresh))
  window.addEventListener('blur', clear)
  window.addEventListener('focus', refresh)
  window.addEventListener('pagehide', clear)
  onVisibilityChange(refresh)
  const timer = setInterval(() => send(true), 15_000)
  refresh()
  return () => {
    clearInterval(timer)
    stop()
    offEvents()
    media.forEach(query => query.removeEventListener('change', refresh))
    offVisibilityChange(refresh)
    window.removeEventListener('blur', clear)
    window.removeEventListener('focus', refresh)
    window.removeEventListener('pagehide', clear)
    clear()
  }
}
