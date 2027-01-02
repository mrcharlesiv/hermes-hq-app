import { useEffect, useRef, useState } from 'react'
import { useHQ, type State } from '../store'
import { primaryWindow, type ProviderLimits } from '../shared/usageLimits'
import type { UsageGateway } from '../../electron/combinedUsage'

type Snapshot = { gateways: UsageGateway[]; loading: boolean }
type Change = (previous: Snapshot) => Snapshot
// Presentation delivery only, not a second cache. With the last reader gone,
// no allowance data is retained here; the owning main-process cache is reused.
const readers = new Set<(selection: string, change: Change) => void>()
let stop: (() => void) | undefined
let revision = 0
const selectionFor = (state: State) => {
  const peer = state.allGatewayTarget?.target
  return JSON.stringify(peer ? { id: peer.id, profile: peer.profile } :
    { id: state.gatewayTabs?.id ?? '', profile: state.workspace?.profile || state.active })
}
function publish(selection: string, change: Change) {
  for (const reader of readers) reader(selection, change)
}
function read(selection: string, refresh = false) {
  const tick = ++revision
  publish(selection, previous => ({ ...previous, loading: true }))
  void window.hq.call('combinedUsage', { selected: JSON.parse(selection), refresh }).then(reply => {
    if (tick === revision) publish(selection, () => ({ gateways: reply.gateways, loading: false }))
  }, () => {
    if (tick === revision) publish(selection, () => ({ gateways: [], loading: false }))
  })
}
function watch() {
  return window.hq.listen(event => {
    // Main already projects the owning gateway's usage/account events here.
    if (event.kind !== 'combinedPagesChanged' || (event.source === undefined && event.page !== 'usage')) return
    const selection = selectionFor(useHQ.getState())
    if (event.source !== undefined) publish(selection, previous => ({ ...previous,
      gateways: previous.gateways.filter(row => row.id !== event.source) }))
    read(selection)
  })
}

export function useCombinedUsage() {
  const selected = useHQ(selectionFor)
  const selectedRef = useRef(selected)
  selectedRef.current = selected
  const currentProvider = useHQ(s => s.allGatewayTarget ? s.allGatewayTarget.usageProvider :
    s.threads[s.key]?.modelOverride?.provider || s.threads[s.key]?.provider || s.bots.find(bot => bot.id === s.active)?.provider)
  const [{ gateways, loading }, setSnapshot] = useState<Snapshot>({ gateways: [], loading: false })
  useEffect(() => {
    const receive = (selection: string, change: Change) => {
      if (selection === selectedRef.current) setSnapshot(change)
    }
    readers.add(receive)
    stop ??= watch()
    read(selected)
    return () => {
      readers.delete(receive)
      if (!readers.size) { stop?.(); stop = undefined; revision++ }
    }
  }, [selected])
  const active = JSON.parse(selected) as { id: string; profile: string }
  const groups = gateways.flatMap(gateway => gateway.groups.map(group => ({ ...group,
    gateway: { key: gateway.key, name: gateway.name } })))
  const preferred = gateways.find(gateway => gateway.id === active.id)
  const activeProvider = groups.some(group => group.gateway?.key === preferred?.key && group.slug === currentProvider)
    ? currentProvider : preferred?.provider
  const ordered = [...groups].sort((a, b) => {
    const current = (group: ProviderLimits) => group.gateway?.key === preferred?.key && group.slug === activeProvider
    return Number(current(b)) - Number(current(a)) || (primaryWindow(a)?.left ?? Infinity) - (primaryWindow(b)?.left ?? Infinity)
  })
  return { gateways, groups: ordered, loading, reload: () => read(selected, true) }
}

export const usageGatewayStatus = {
  online: 'No limits reported', offline: 'Offline', sleeping: 'Sleeping', locked: 'Locked',
  closed: 'Window closed', unavailable: 'Limits unavailable',
} as const
