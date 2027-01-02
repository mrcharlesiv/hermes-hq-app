import { useEffect, useMemo, useReducer, useState } from 'react'
import { openingMain, sessionDirectoryOwnerScope, sessionDirectoryRevision, sessionDirectoryScope, useHQ } from '../store'
import { confirmPins, pinClock, useSessionVersion } from '../sessionChanges'
import { shortcutRows } from '../sessionPage'
import { storedId } from '../shared/identity'
import type { SessionRow } from '../sessionActions'
import { botDirectory, type Listed } from '../shared/chatTabRead'
import { sessionListMarks } from '../sessionMetadata'
import { fetchSessionsPage, useGatewayScope } from './sessionDirectory'

const SETTLE_MS = 500
const watchers = new Map<string, Set<() => void>>()
const publish = (profile: string) => watchers.get(profile)?.forEach((run) => run())
const fetchConfirmed: typeof fetchSessionsPage = async (gateway, profile, kind, options) => {
  const started = pinClock(),
    owner = sessionDirectoryOwnerScope(profile)
  const page = await fetchSessionsPage(gateway, profile, kind, options)
  confirmPins(owner, started, page.sessions)
  return page
}
const { entryFor, value, read } = botDirectory(fetchConfirmed, publish, sessionListMarks)
// Kept and pinned chats that have slid off the first page.
const older = new Map<string, { scope: string; rows: SessionRow[] }>()
const olderRows = (profile: string, scope: string) => {
  const held = older.get(profile)
  return held?.scope === scope ? held.rows : undefined
}
const MAX_OLDER = 12

function useWatch(profile: string) {
  const [tick, wake] = useReducer((n: number) => n + 1, 0)
  useEffect(() => {
    const group = watchers.get(profile) ?? new Set()
    watchers.set(profile, group.add(wake))
    return () => {
      group.delete(wake)
      if (!group.size) watchers.delete(profile)
    }
  }, [profile])
  return [tick, wake] as const
}

// What the strip already holds, for a list that opens beside it. Never reads.
export function useHeldBotDirectory(profile: string) {
  useWatch(profile)
  const scope = sessionDirectoryScope(profile)
  const entry = value(profile, scope)
  return {
    stored: entry?.stored.value?.rows,
    live: entry?.live.value?.rows,
    older: olderRows(profile, scope),
  }
}

// Ask the gateway for each wanted chat by ID. A deleted, archived or hidden
// one is not returned, so nothing comes back from a saved title.
export function useOlderRows(profile: string, ids: string[], online: boolean) {
  useWatch(profile)
  const scope = sessionDirectoryScope(profile)
  const version = useSessionVersion(sessionDirectoryOwnerScope(profile))
  const revision = sessionDirectoryRevision(profile)
  const wanted = JSON.stringify(ids.slice(0, MAX_OLDER))
  const [, done] = useState(0)
  useEffect(() => {
    const list: string[] = JSON.parse(wanted)
    if (!online || !list.length) return
    const controller = new AbortController()
    const started = pinClock(),
      owner = sessionDirectoryOwnerScope(profile)
    void shortcutRows(profile, list, [], undefined, controller.signal)
      .then((rows) => {
        if (controller.signal.aborted || sessionDirectoryScope(profile) !== scope) return
        confirmPins(owner, started, rows)
        older.set(profile, { scope, rows })
        publish(profile)
        done((n) => n + 1)
      })
      .catch(() => {
        /* Keep the last rows. A later change reads them again. */
      })
    return () => controller.abort()
  }, [profile, scope, online, version, revision, wanted])
  return olderRows(profile, scope)?.filter((row) => ids.includes(storedId(row)!))
}

// The strip and children in the sidebar share one directory per Bot. A
// refresh retains the last list, but an account or handle change cannot.
export function useBotDirectory(
  profile: string,
  online: boolean,
  activity: number,
  revalidate = false,
): Listed | undefined {
  const [tick, wake] = useWatch(profile)
  const gateway = useGatewayScope()
  const version = useSessionVersion(sessionDirectoryOwnerScope(profile))
  const scope = sessionDirectoryScope(profile)
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined
    const off = window.hq.listen(event => {
      if (event.kind === 'usageChanged' && event.accounts && event.profile === profile) return wake()
      if (event.kind !== 'refresh' || event.rooms || event.jobs || event.tasks || event.profile !== profile) return
      timer ??= setTimeout(() => { timer = undefined; wake() }, SETTLE_MS)
    })
    return () => {
      off()
      clearTimeout(timer)
    }
  }, [profile])
  useEffect(() => {
    const entry = entryFor(profile, scope)
    for (const list of [entry.stored, entry.live]) {
      if (!list.reading && (revalidate || list.failures || !online)) {
        list.stamp = undefined
        list.failures = 0
      }
    }
  }, [profile, scope, revalidate, online])
  const defer = useHQ(openingMain)
  useEffect(() => {
    if (!online || defer) return
    const entry = entryFor(profile, scope)
    const stamp = JSON.stringify([version, activity, sessionDirectoryRevision(profile)])
    void read(profile, gateway, entry, 'stored', stamp)
    void read(profile, gateway, entry, 'live', stamp)
  }, [profile, gateway, scope, online, defer, version, activity, tick])
  const entry = value(profile, scope)
  const stored = entry?.stored.value
  const live = entry?.live.value
  return useMemo(
    () =>
      stored && {
        ...stored,
        rows: [...stored.rows, ...(live?.rows ?? [])],
        began: Math.min(stored.began ?? 0, live?.began ?? Infinity),
      },
    [stored, live],
  )
}
