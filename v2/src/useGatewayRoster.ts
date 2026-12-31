import { useEffect, useRef } from 'react'
import { get, set, toast } from './store'
import { offVisibilityChange, onVisibilityChange, windowHidden } from './windowVisibility'
import { thisComputer } from './shared/computer'
import { uiText } from './shared/localization'
import type { BrowseSection } from './shared/gateways'

// Stagger a restored view, not an explicit switch. The broker pushes changes;
// only a visible view needs a subscription, never a second polling loop.
export function useGatewayRoster(enabled: boolean, ready: boolean) {
  const boot = useRef(true)
  useEffect(() => {
    if (!ready) return
    if (!enabled) {
      boot.current = false
      return
    }
    let last = 0
    let pending: ReturnType<typeof setTimeout> | undefined
    let pendingFocus: ReturnType<typeof setTimeout> | undefined
    const clearFocus = () => {
      clearTimeout(pendingFocus)
      pendingFocus = undefined
    }
    let view = ''
    const stop = () => {
      clearFocus()
      clearTimeout(pending)
      pending = undefined
      const token = view
      view = ''
      set({ allGatewayView: undefined, allGatewaySections: undefined })
      if (token) void window.hq.call('gatewayBrowse', { action: 'stop', view: token }).catch(() => {})
    }
    const decorate = (sections: BrowseSection[]) =>
      sections.map((s) => ({
        ...s,
        name:
          s.id === ''
            ? uiText(thisComputer(get().host?.platform))
            : get().gatewayTabs?.gateways.find((g) => g.id === s.id)?.name || s.name,
      }))
    const visit = () => {
      if (windowHidden()) return stop()
      if (view || pending !== undefined) return
      if (boot.current) {
        pending = setTimeout(() => {
          pending = undefined
          boot.current = false
          visit()
        }, 1200)
        return
      }
      last = Date.now()
      view = crypto.randomUUID()
      const token = view
      set({ allGatewayView: token })
      void window.hq
        .call('gatewayBrowse', { action: 'start', view: token })
        .then((result) => {
          if (view === token && result.sections) set({ allGatewaySections: decorate(result.sections) })
        })
        .catch((error) => {
          if (view === token) toast(error)
        })
    }
    const off = window.hq.listen((event) => {
      if (event.kind === 'gatewayDirectoryChanged' && event.view === view) {
        clearFocus()
        set({ allGatewaySections: decorate(event.sections) })
      }
    })
    const refresh = () => {
      clearFocus()
      if (!view || windowHidden() || !document.hasFocus()) return
      last = Date.now()
      retryAllGateways()
    }
    const focus = () => {
      clearFocus()
      if (!view || windowHidden() || !document.hasFocus()) return
      if (Date.now() - last < 15_000) pendingFocus = setTimeout(refresh, 1200)
      else refresh()
    }
    onVisibilityChange(visit)
    window.addEventListener('focus', focus)
    visit()
    return () => {
      stop()
      off()
      offVisibilityChange(visit)
      window.removeEventListener('focus', focus)
    }
  }, [enabled, ready])
}
export const allGatewaysRetry = 'hq.allgateways.retry'
export function retryAllGateways() {
  window.dispatchEvent(new Event(allGatewaysRetry))
  const view = get().allGatewayView
  if (view)
    void window.hq.call('gatewayBrowse', { action: 'refresh', view }).catch((error) => {
      if (view === get().allGatewayView) toast(error)
    })
}
