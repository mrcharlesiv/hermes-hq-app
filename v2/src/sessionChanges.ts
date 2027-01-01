import { create } from 'zustand'
import { keyFor, storedId } from './shared/identity'
import type { SessionRow } from './sessionActions'
import type { Ops } from './shared/types'

// Separate from chat threads so the Undo window outlives either sessions panel.
type Deletion = Ops['sessionAction'][1] & { profile: string; sid: string; name: string }
export const useSessionChanges = create<{
  pending: Deletion[]
  busy: string[]
  version: number
  // Keep the all-Bot revision for combined lists, but let a one-Bot list
  // ignore gateway events belonging to another Bot's directory.
  eventVersion?: number
  ownerVersions?: Record<string, number>
  localRevision?: number
  pins?: Record<string, PinChange>
  // Saved projects changed in this window.
  projects?: number
  // `snoozed` names the chat when Undo wakes it instead of restoring it. `done` was marked on a project's page.
  restore?: {
    profile: string
    sid: string
    row: SessionRow
    snoozed?: string
    done?: boolean
    scope?: string
  }
}>(() => ({ pending: [], busy: [], version: 0 }))

export function useSessionVersion(owner: string) {
  return useSessionChanges(s => s.version - (s.eventVersion ?? 0) + (s.ownerVersions?.[owner] ?? 0))
}

export function lockedSession(profile: string, sid: string) {
  const { pending, busy } = useSessionChanges.getState()
  return busy.includes(keyFor(profile, sid)) || pending.some((x) => x.profile === profile && x.sid === sid)
}

// A list row read before a pin still says the old thing. The choice made here
// wins until a list read that started after the gateway accepted it.
type PinChange = { value: boolean; settled?: number }
let reads = 0
export const pinClock = () => ++reads
const pinKey = (scope: string, sid: string) => JSON.stringify([scope, sid])
export function pinnedNow(scope: string, sid: string, listed?: boolean | null) {
  return useSessionChanges.getState().pins?.[pinKey(scope, sid)]?.value ?? listed
}
export function setPin(scope: string, sid: string, change?: PinChange) {
  useSessionChanges.setState((s) => {
    const pins = { ...s.pins }
    if (change) pins[pinKey(scope, sid)] = change
    else delete pins[pinKey(scope, sid)]
    return { pins }
  })
}
export function confirmPins(scope: string, started: number, rows: SessionRow[]) {
  for (const row of rows) {
    const sid = storedId(row)
    const change = sid ? useSessionChanges.getState().pins?.[pinKey(scope, sid)] : undefined
    if (change?.settled !== undefined && change.settled < started) setPin(scope, sid!)
  }
}
