import { useCallback, useEffect, useRef, useState } from 'react'
import type { PageSourceRow } from '../shared/combinedPages'
import { TaskRefresh } from '../shared/taskRefresh'
import { errorText } from '../shared/identity'

type Ask<S> = (request: { action: 'sources' | 'close' } | { action: 'read'; token: string; refresh?: boolean }) =>
  Promise<{ sources?: PageSourceRow[]; snapshot?: S }>
const unavailable = { state: 'unavailable' as const }

/**
 * The gateways of one work page in a window showing All Gateways.
 * Reads on entry, on refresh, when a gateway comes or goes, and after a gateway
 * reports a change to this page (at most once per fifteen seconds). No timer.
 */
export function useGatewayPage<S extends { state: string }>(page: 'projects' | 'tiles' | 'favorites', ask: Ask<S>, enabled = true) {
  const [sources, setSources] = useState<PageSourceRow[]>()
  const [snapshots, setSnapshots] = useState<Record<string, S | typeof unavailable>>({})
  const [reading, setReading] = useState<Record<string, boolean>>({})
  const [error, fail] = useState('')
  const generation = useRef(0)
  const latest = useRef({ sources, snapshots })
  latest.current = { sources, snapshots }
  const request = useRef(ask)
  request.current = ask
  const events = useRef<TaskRefresh | undefined>(undefined)
  const read = useCallback(async (row: PageSourceRow, tick: number, force: boolean) => {
    setReading(prior => ({ ...prior, [row.token]: true }))
    const once = () => request.current({ action: 'read', token: row.token, ...(force && { refresh: true }) })
      .then(reply => reply.snapshot ?? unavailable, () => unavailable)
    let result = await once()
    if (generation.current !== tick) return
    if (result.state === 'slow') {
      // Say so, then wait once more for the same read. No second request leaves this Mac.
      setSnapshots(prior => ({ ...prior, [row.token]: result }))
      result = await once()
      if (generation.current !== tick) return
    }
    setSnapshots(prior => ({ ...prior, [row.token]: result }))
    setReading(prior => ({ ...prior, [row.token]: false }))
  }, [])
  /** `all` reads every gateway again; otherwise only those without a listed answer. */
  const refresh = useCallback(async (all: boolean, force = false) => {
    if (all) events.current?.started()
    const tick = ++generation.current
    fail('')
    try {
      const rows = (await request.current({ action: 'sources' })).sources ?? []
      if (tick !== generation.current) return
      const known = latest.current.snapshots
      const kept = Object.fromEntries(rows.flatMap(row => known[row.token] ? [[row.token, known[row.token]]] : []))
      setSnapshots(kept)
      setReading({})
      setSources(rows)
      await Promise.all(rows.filter(row => all || kept[row.token]?.state !== 'online').map(row => read(row, tick, force)))
    } catch (error) {
      if (tick === generation.current) { setSources([]); setSnapshots({}); setReading({}); fail(errorText(error)) }
    }
  }, [read])
  useEffect(() => {
    if (!enabled) return
    const coalesced = new TaskRefresh(() => { void refresh(true) })
    events.current = coalesced
    void refresh(true)
    let soon: ReturnType<typeof setTimeout> | undefined
    const stop = window.hq.listen(event => {
      if (event.kind !== 'combinedPagesChanged') return
      if (event.source !== undefined) {
        // That gateway came or went: its rows leave now, and only it is read again.
        const gone = latest.current.sources?.filter(row => row.id === event.source).map(row => row.token) ?? []
        setSnapshots(prior => Object.fromEntries(Object.entries(prior).filter(([token]) => !gone.includes(token))))
        clearTimeout(soon)
        soon = setTimeout(() => { void refresh(false) }, 300)
      } else if (event.page === page) coalesced.changed()
    })
    return () => {
      generation.current++; stop(); clearTimeout(soon); coalesced.close(); events.current = undefined
      setSources(undefined); setSnapshots({}); setReading({})
      void request.current({ action: 'close' }).catch(() => {})
    }
  }, [enabled, page, refresh])
  return { sources, snapshots, reading, error, fail, refresh }
}
