import { useEffect, useMemo } from 'react'
import { create } from 'zustand'
import { sessionDirectoryScope, useHQ, type State } from '../store'
import { useSessionChanges } from '../sessionChanges'
import { recentSessions, type SessionRow } from '../sessionActions'
import { pinnedRows } from '../sessionPage'
import { storedId } from '../shared/identity'

// Pinned chats for the Bots list, without reading any Bot's full chat lists.
// One low-priority read per Bot, after the selected chat has loaded and two at
// a time. A Bot is read again only after its own change or refresh. No polling.
const PARALLEL = 2
const SETTLE_MS = 500

type Held = {
  scope: string
  rows?: SessionRow[]
  complete?: boolean
  local?: boolean // changed on this device: show its marks until the read lands
  replaced?: boolean // another account or gateway took over: never show marks
}
const usePins = create<Record<string, Held>>(() => ({}))
// `at` is when the last read began, so only newer activity reads again.
type Job = { scope: string; at?: number; users: number; queued?: boolean; reading?: boolean; again?: boolean
  timer?: ReturnType<typeof setTimeout> }
const jobs = new Map<string, Job>()
const queue: string[] = []
let running = 0

export function chatLoaded(s: State) {
  const thread = s.threads[s.key]
  return s.status === 'online' && (thread ? !thread.loading : !s.key || !!s.noChat)
}

function jobFor(profile: string) {
  const scope = sessionDirectoryScope(profile)
  let job = jobs.get(profile)
  if (job?.scope !== scope) {
    const replaced = !!job
    job = { scope, users: job?.users ?? 0 }
    jobs.set(profile, job)
    usePins.setState({ [profile]: { scope, replaced } })
  }
  return job
}

function want(profile: string) {
  const job = jobFor(profile)
  if (job.reading) job.again = true
  else if (!job.queued) {
    job.queued = true
    queue.push(profile)
    pump()
  }
}

// A turn announces itself more than once. Settle before reading it.
function soon(profile: string) {
  const job = jobFor(profile)
  job.timer ??= setTimeout(() => { job.timer = undefined; want(profile) }, SETTLE_MS)
}

function pump() {
  while (running < PARALLEL && queue.length && chatLoaded(useHQ.getState())) {
    const profile = queue.shift()!
    const job = jobFor(profile)
    job.queued = false
    if (!job.users) {
      job.at = undefined
      continue
    }
    void read(profile, job)
  }
}

const marked = (profile: string) => recentSessions(profile, 'pinned', '')

async function read(profile: string, job: Job) {
  running++
  job.reading = true
  job.again = false
  // Nobody watched changes while the list was off screen. Do not reuse a
  // short-lived directory fallback from the previous visit on return.
  const returning = job.at === undefined && !!usePins.getState()[profile]?.rows
  job.at = Date.now()
  try {
    let complete = true
    const rows = await pinnedRows(profile, new AbortController().signal, () => {
      complete = false
      const held = usePins.getState()[profile]
      return [...held?.rows ?? [], ...held?.replaced ? [] : marked(profile)]
    }, returning)
    if (jobs.get(profile) === job && sessionDirectoryScope(profile) === job.scope)
      {
      const held = usePins.getState()[profile]
      usePins.setState({ [profile]: { scope: job.scope, rows, complete, local: job.again && held?.local, replaced: held?.replaced } })
    }
  } catch {
    // Keep the pins already shown. The Bot's next refresh tries again.
  } finally {
    running--
    job.reading = false
    if (job.again && jobs.get(profile) === job) want(profile)
    pump()
  }
}

let started = false
function start() {
  if (started) return
  started = true
  useHQ.subscribe(() => { if (queue.length) pump() })
  // A finished change on this device refreshes only its own Bot.
  useSessionChanges.subscribe((state, old) => {
    for (const key of old.busy) {
      if (state.busy.includes(key)) continue
      const profile = key.slice(0, key.indexOf('::'))
      touchPins(profile)
    }
  })
}

export function touchPins(profile: string) {
  if (!jobs.get(profile)?.users) return
  const held = usePins.getState()[profile]
  if (held) usePins.setState({ [profile]: { ...held, local: true } })
  want(profile)
}

export function useBotPins(profile: string, activity: number, enabled: boolean) {
  const online = useHQ((s) => s.status === 'online')
  const scope = sessionDirectoryScope(profile)
  const held = usePins((s) => s[profile])
  const local = useSessionChanges((s) => s.localRevision)
  useEffect(() => {
    if (!enabled) return
    start()
    const job = jobFor(profile)
    job.users++
    const off = window.hq.listen((event) => {
      // Another account drops these rows at once and reads its own.
      if (event.kind === 'usageChanged' && event.accounts && event.profile === profile) return want(profile)
      if (event.kind !== 'refresh' || event.rooms || event.jobs || event.tasks || event.profile !== profile) return
      soon(profile)
    })
    return () => {
      off()
      const current = jobs.get(profile)
      // Changes are not followed while nothing shows them, so read on return.
      if (current && !--current.users) current.at = undefined
    }
  }, [profile, enabled])
  useEffect(() => {
    if (!enabled) return
    const job = jobFor(profile)
    // Reconnecting reads again. Until then the rows stay as they are.
    if (!online) job.at = undefined
    else if (job.at === undefined) want(profile)
  }, [profile, scope, online, enabled])
  // A newer reply in a Bot whose connection sends no refresh.
  useEffect(() => {
    const job = enabled ? jobFor(profile) : undefined
    if (job?.at && job.at < activity) soon(profile)
  }, [profile, activity, enabled])
  return useMemo(() => {
    if (!enabled || held && held.scope !== scope) return []
    const rows = held?.rows ?? []
    // This device's own marks stand in until the gateway has answered.
    if (held?.replaced || held?.complete && !held.local) return rows
    const seen = new Set(rows.map(storedId))
    return [...marked(profile).filter((row) => !seen.has(storedId(row))), ...rows]
  }, [profile, scope, held, local, enabled])
}
