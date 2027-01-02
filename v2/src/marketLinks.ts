import { useMemo } from 'react'
import { create } from 'zustand'
import type { Listing } from '../electron/marketplace'
import { linkedListing, type AppLink } from './shared/appLinks'
import { isOpenClaw } from './shared/availability'
import { uiText } from './shared/localization'
import { get, modal, toast } from './store'

type MarketLink = Extract<AppLink, { to: 'plugin' | 'skill' | 'agent' }>
const useMarketLink = create<{ link?: MarketLink }>(() => ({}))
export function clearMarketLink() {
  if (useMarketLink.getState().link?.to !== 'agent') useMarketLink.setState({ link: undefined })
}
export const useLinkedAgent = () =>
  useMarketLink((state) => (state.link?.to === 'agent' ? state.link.id : undefined))
export function clearAgentLink() {
  if (useMarketLink.getState().link?.to === 'agent') useMarketLink.setState({ link: undefined })
}

/** The Marketplace website's Install in Hermes: the entry's own page. Nothing installs until the person asks there. */
export function openMarketEntry(link: MarketLink) {
  const { host, bots, active } = get()
  if (isOpenClaw(host)) return toast(uiText('This tool is unavailable on this gateway.'))
  if (!(link.to === 'plugin' ? link.name : link.id))
    return toast(
      uiText(link.to === 'plugin' ? 'That link doesn’t name a plugin.' : 'That link doesn’t name a skill.'),
    )
  const profile =
    bots.find((bot) => bot.id === active && !bot.members)?.id ??
    bots.find((bot) => !bot.members && !bot.hidden)?.id
  if (!profile) return toast('Choose an available Bot.')
  useMarketLink.setState({ link })
  modal(link.to === 'agent' ? 'market-agents' : 'marketplace', profile)
}

/** The entry a link asked for, once the catalog can say what it is. It stays open while another Bot is picked. */
export function useLinkedListing(rows: Listing[] | undefined, settled: boolean) {
  const link = useMarketLink((state) => state.link)
  const found = useMemo(
    () => (link && link.to !== 'agent' ? linkedListing(link, rows, settled) : undefined),
    [link, rows, settled],
  )
  return { listing: found?.listing, missing: found?.missing }
}
