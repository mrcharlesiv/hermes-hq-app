import { uiText } from '../shared/localization'
import { windowHidden } from '../windowVisibility'
import { usageSource } from '../gatewayUsage'
import { useEffect, useId, useLayoutEffect, useRef, useState } from 'react'
import type { ProfileUsage } from './railUsage'
import { useCombinedUsage } from './useCombinedUsage'
import type { UsageGateway } from '../../electron/combinedUsage'
import { threadFor, useStatus, useUsage, useUsageProfile } from './useUsage'
import { RefreshCw } from 'lucide-react'
import { openingMain, useHQ } from '../store'
import { providerMark } from '../shared/header-model'
import { providerOff } from '../shared/providerMenus'
import { activePlanWindows, type ProviderLimits } from '../shared/usageLimits'
import { PinnedUsageDialog, usageAccounts, UsageMeter, type PinnedMeter } from './UsageMeter'
import { Button } from './ui'
import './UsageLimits.css'

const emptyUsage: ProviderLimits = { slug: '', name: 'Usage', windows: [], notes: [], shares: [], precision: 0, warn: 80, danger: 95 }

function MeterList({
  groups,
  gateways,
  loading,
  reload,
}: {
  groups: ProviderLimits[]
  gateways?: UsageGateway[]
  loading: boolean
  reload: () => void
}) {
  const [list, setList] = useState<HTMLDivElement | null>(null)
  const [pinned, setPinned] = useState<PinnedMeter | null>(null)
  const pinnedId = useId()
  const closePinnedRef = useRef<() => void>(() => setPinned(null))
  const accounts = usageAccounts(groups)
  // Cap the capsule at three marks, including the overflow count.
  const visible = groups.length > 3 ? 2 : groups.length
  const visibleAccounts = accounts.slice(0, visible)
  const hasMore = visible < groups.length
  const slotKeys = [...visibleAccounts.map((a) => a.key), ...(hasMore ? ['more'] : [])]
  const activeTriggerKey = pinned
    ? slotKeys.includes(pinned.triggerKey)
      ? pinned.triggerKey
      : slotKeys.find((k) => k === pinned.sourceKey) ?? slotKeys[slotKeys.length - 1]
    : undefined
  const pinnedSource =
    (pinned && accounts.find((a) => a.key === pinned.sourceKey)?.item) ?? accounts[0]?.item ?? (gateways ? emptyUsage : undefined)

  return (
    <div className="limit-list" ref={setList}>
      <div className="limit-stack">
        {!groups.length && <button type="button" className="limit-meter" aria-label={uiText('Usage limits')}
          aria-haspopup="dialog" aria-expanded={!!pinned} onClick={event => {
            if (pinned) closePinnedRef.current()
            else setPinned({ triggerKey: 'empty', sourceKey: '', button: event.currentTarget })
          }}><span className="limit-mark"><RefreshCw size={18} aria-hidden="true" /></span></button>}
        {visibleAccounts.map(({ key, item }) => (
          <UsageMeter
            key={key}
            triggerKey={key}
            sourceKey={key}
            host={list}
            groups={[item]}
            pinnedId={pinnedId}
            isPinned={activeTriggerKey === key}
            onPin={setPinned}
            onClosePinned={() => closePinnedRef.current()}
          />
        ))}
        {hasMore && (
          <UsageMeter
            key="more"
            triggerKey="more"
            sourceKey={accounts[visible].key}
            host={list}
            groups={groups.slice(visible)}
            pinnedId={pinnedId}
            isPinned={activeTriggerKey === 'more'}
            onPin={setPinned}
            onClosePinned={() => closePinnedRef.current()}
          />
        )}
      </div>
      {list && pinnedSource && (
        <PinnedUsageDialog
          id={pinnedId}
          host={list}
          pinned={pinned}
          accounts={accounts}
          gateways={gateways}
          source={pinnedSource}
          loading={loading}
          reload={reload}
          onClose={() => setPinned(null)}
          closeRef={closePinnedRef}
        />
      )}
    </div>
  )
}

// A provider switched off leaves the rail and its panel. Usage & Limits still lists every one.
function useShown(groups: ProviderLimits[]) {
  const menus = useHQ((s) => s.prefs.providerPrefs)
  const shown = groups.filter((group) => !providerOff(menus, group.slug))
  return { shown, allOff: !!groups.length && !shown.length }
}

function Limits({ profile, sid, entry }: {
  profile: string
  sid?: string
  entry: ProfileUsage
}) {
  const running = useHQ((s) => threadFor(s, profile)?.running)
  const current = useHQ((s) => {
    const t = threadFor(s, profile)
    return t?.modelOverride?.provider || t?.provider || s.bots.find((b) => b.id === profile)?.provider
  })
  const gauge = useHQ((s) => threadFor(s, profile)?.usage?.plan_gauge)
  const defer = useHQ(openingMain)
  const { requested, stats, groups, limits } = useUsage(entry, { sid, current, gauge, offline: defer })

  const previous = useRef({ sid, running })
  useEffect(() => {
    if (previous.current.sid === sid && previous.current.running && running === false) entry.refresh()
    previous.current = { sid, running }
  }, [sid, running, entry])
  const loading = limits.loading || (!groups.length && stats.loading)
  const failed = !!limits.error
  const { shown, allOff } = useShown(groups)
  if (allOff || (!groups.length && !failed && !requested && !loading)) return null
  const reload = () => { if (!loading) limits.reload() }
  return <RailMeters groups={shown} loading={loading} failed={failed} reload={reload} />
}

function RailMeters({ groups, gateways, loading, reload, failed, refreshing, delayed }: {
  groups: ProviderLimits[]
  gateways?: UsageGateway[]
  loading: boolean
  reload: () => void
  failed: boolean
  refreshing?: boolean
  delayed?: boolean
}) {
  const rail = useRef<HTMLElement>(null)
  const restore = useRef(false)
  useLayoutEffect(() => {
    if (groups.length && restore.current) {
      restore.current = false
      if (document.activeElement === document.body)
        rail.current?.querySelector<HTMLButtonElement>('.limit-meter')?.focus({ preventScroll: true })
    }
  }, [groups.length])
  const title = failed
    ? 'Couldn’t load limits. Try refreshing.'
    : loading
      ? 'Loading usage limits…'
      : delayed
        ? 'Provider limits are still updating. Refresh to check again.'
        : refreshing
          ? 'Provider is refreshing usage limits. Refresh usage limits.'
          : 'No limits reported. Refresh usage limits.'
  return (
    <section ref={rail} className="rail-limits" aria-label={uiText("Usage limits")}>
      {groups.length || gateways?.length ? (
        <>
          <MeterList groups={groups} gateways={gateways} reload={reload} loading={loading} />
          {!loading && delayed && (
            <>
              <Button
                icon={RefreshCw}
                label={uiText("Refresh usage limits")}
                busy={loading}
                aria-disabled={loading}
                title={title}
                onClick={() => { if (!loading) reload() }}
              />
              <span className="sr-only" role="status">
                Provider limits are still updating. Try refreshing again.
              </span>
            </>
          )}
        </>
      ) : (
        <>
          <Button
            icon={RefreshCw}
            label={uiText("Refresh usage limits")}
            busy={loading}
            aria-disabled={loading}
            onFocus={() => { restore.current = true }}
            onBlur={() => { restore.current = false }}
            title={title}
            onClick={() => { if (!loading) reload() }}
          />
          {!loading && (refreshing || delayed) && (
            <span className="sr-only" role="status">
              {delayed
                ? 'Provider limits are still updating. Try refreshing again.'
                : 'Updating provider limits…'}
            </span>
          )}
        </>
      )}
    </section>
  )
}

function OpenClawLimits({ profile, entry }: { profile: string; entry: ProfileUsage }) {
  const running = useHQ((s) => threadFor(s, profile)?.running)
  const current = useHQ((s) => {
    const t = threadFor(s, profile)
    return t?.modelOverride?.provider || t?.provider || s.bots.find((b) => b.id === profile)?.provider || ''
  })
  const wasRunning = useRef(running)
  const result = useStatus(entry)
  const reload = () => {
    if (windowHidden()) return
    entry.statusTries = 0
    entry.status.invalidate()
  }
  useEffect(() => {
    if (wasRunning.current && !running && (!result.value || Date.now() - result.value.at > 60000)) reload()
    wasRunning.current = running
  }, [running])
  const now = Date.now()
  const activeSlug = current.trim().toLowerCase()
  const activeBrand = activeSlug ? providerMark(activeSlug) : ''
  const isCurrent = (group: ProviderLimits) =>
    !!activeSlug &&
    (group.slug.toLowerCase() === activeSlug ||
      (!!activeBrand && providerMark(group.slug) === activeBrand))
  const groups = activePlanWindows(result.value?.groups ?? [], now)
    .sort((a, b) => Number(isCurrent(b)) - Number(isCurrent(a)))
  const { shown, allOff } = useShown(groups)
  if (allOff || (!groups.length && !result.error && !result.value?.refreshing && !result.loading)) return null
  const refreshing = !!result.value?.refreshing && !result.refreshExhausted
  const delayed = !!result.value?.refreshing && !!result.refreshExhausted
  return (
    <RailMeters
      groups={shown}
      failed={!!result.error}
      loading={result.loading}
      refreshing={refreshing}
      delayed={delayed}
      reload={reload}
    />
  )
}

function CombinedLimits() {
  const { groups, gateways, loading, reload } = useCombinedUsage()
  return <RailMeters groups={groups} gateways={gateways} loading={loading} reload={reload} failed={false} />
}

export function UsageLimits() {
  const combined = useHQ(s => s.gatewayTabs?.presentation === true)
  const hidden = useHQ(s => s.railHidden)
  return combined ? hidden ? null : <CombinedLimits /> : <SingleUsageLimits />
}

function SingleUsageLimits() {
  const profile = useHQ((s) => {
    const candidate = s.workspace?.profile || s.active
    if (s.bots.some((b) => b.id === candidate && !b.members)) return candidate
    return (
      s.bots.find((b) => b.primary && !b.members)?.id ??
      s.bots.find((b) => !b.members && !b.hidden)?.id ??
      candidate
    )
  })
  const sid = useHQ((s) => threadFor(s, profile)?.sid)
  const enabled = useHQ(
    (s) =>
      !s.railHidden &&
      s.status === 'online' &&
      !!profile &&
      s.bots.some((b) => b.id === profile && !b.members),
  )
  const source = useHQ((s) => usageSource(s.host))
  const entry = useUsageProfile(profile)
  if (!enabled || source === 'unavailable') return null
  if (source === 'status') return <OpenClawLimits key={entry.id} entry={entry} profile={profile} />
  return <Limits key={entry.id} profile={profile} sid={sid} entry={entry} />
}
