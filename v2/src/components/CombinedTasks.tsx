import { uiText } from '../shared/localization'
import { errorWords } from '../shared/errorWords'
import { createPortal } from 'react-dom'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { Circle, CircleCheck, RefreshCw } from 'lucide-react'
import type { TaskSourceRow, TaskSourceSnapshot } from '../shared/combinedTasks'
import type { HQTask, TaskList } from '../shared/tasks'
import { taskCalendar } from '../shared/taskSchedule'
import { taskGroups, type TaskView } from '../shared/taskViews'
import { TaskRefresh } from '../shared/taskRefresh'
import { errorText } from '../shared/identity'
import { get, guardWorkspace, set, useHQ } from '../store'
import { CombinedGoals, type GoalPanel } from './CombinedGoals'
import { offVisibilityChange, onVisibilityChange, windowHidden } from '../windowVisibility'
import { TaskNavigation, viewTitle } from './TaskNavigation'
import { TaskRowCopy } from './TaskRowCopy'
import { useToday } from './useToday'
import { Button, Section, useMedia } from './ui'
import './tasks.css'
import './combinedTasks.css'

const status = {
  offline: 'Offline', unavailable: 'Gateway unavailable · Refresh task sources', disabled: 'Tasks is off',
  unsupported: 'Tasks is not supported on this gateway',
  denied: 'Sign in again or request access',
  addon: 'Install or update the HQ add-on',
  busy: 'Waiting for other gateways',
  slow: 'Taking longer than expected',
}
const listKey = (owner: string, id: string) => JSON.stringify([owner, id])
export function CombinedTasks({
  source,
  titleSlot,
  protect,
}: {
  source: string
  titleSlot: HTMLSpanElement | null
  protect: (key?: string) => void
}) {
  // Goals and proposals use the same reads: there is no second request or timer.
  const [panel, setPanel] = useState<GoalPanel | undefined>(() => {
    const wanted = get().workspace?.taskView
    return wanted === 'goals' || wanted === 'suggestions' ? wanted : undefined
  })
  const wanted = useHQ((s) => s.taskPanel)
  useEffect(() => {
    if (wanted) {
      setPanel(wanted)
      set({ taskPanel: undefined })
    }
  }, [wanted])
  const [sources, setSources] = useState<TaskSourceRow[]>([])
  const [snapshots, setSnapshots] = useState<Record<string, TaskSourceSnapshot>>({})
  const [refreshing, setRefreshing] = useState<Record<string, boolean>>({})
  const [error, fail] = useState('')
  const [query, search] = useState('')
  const [view, select] = useState<TaskView>('today')
  const [opening, setOpening] = useState<Record<string, boolean>>({})
  const generation = useRef(0)
  const sourceEpochs = useRef(new Map<string, number>())
  const currentSources = useRef(sources)
  currentSources.current = sources
  const wide = useMedia('(min-width: 840px)')
  const language = useHQ(s => s.prefs.language)
  const zone = useHQ(s => s.prefs.timezone)
  const today = useToday(zone)
  const dates = useMemo(() => taskCalendar(language, zone), [language, zone, today])
  const read = useCallback(async (row: TaskSourceRow, tick: number) => {
    const epoch = sourceEpochs.current.get(row.id)
    setRefreshing((prior) => ({ ...prior, [row.token]: true }))
    const result = await window.hq
      .call('combinedTaskRead', { token: row.token })
      .catch(() => ({ state: 'unavailable' as const }))
    if (generation.current === tick) {
      // A denial withdraws the list before this same request returns its
      // precise reason. Only refine that generic status, never restore data
      // across a withdrawal or overwrite a later disconnect.
      const current = epoch === sourceEpochs.current.get(row.id)
      const reason = result.state === 'denied' || result.state === 'disabled' || result.state === 'addon'
      setSnapshots((prior) => current || (reason && prior[row.token]?.state === 'unavailable')
        ? { ...prior, [row.token]: result } : prior)
      setRefreshing((prior) => ({ ...prior, [row.token]: false }))
      return result
    }
  }, [])
  const refreshEvents = useRef<TaskRefresh | undefined>(undefined)
  const refresh = useCallback(async () => {
    refreshEvents.current?.started()
    const tick = ++generation.current
    const epochs = new Map(sourceEpochs.current)
    setOpening({})
    fail('')
    try {
      const rows = await window.hq.call('combinedTaskSources', undefined)
      if (tick !== generation.current) return
      const visible = source === 'combined' ? rows : rows.filter((row) => row.id === source)
      setRefreshing({})
      currentSources.current = visible
      setSources(visible)
      const validTokens = new Set(visible.map(r => r.token))
      // SWR: keep existing snapshots painted while revalidating; prune only removed sources.
      setSnapshots(prior => {
        let pruned = false
        const next: Record<string, TaskSourceSnapshot> = {}
        for (const [k, v] of Object.entries(prior)) {
          if (validTokens.has(k)) next[k] = v
          else pruned = true
        }
        return pruned ? next : prior
      })
      if (!visible.length) fail('This gateway is no longer available. Choose another task source.')
      // Cap concurrent gateway reads to 3 workers.
      const queue = [...visible]
      const workers = Math.min(3, queue.length)
      await Promise.all(
        Array.from({ length: workers }, async () => {
          while (queue.length && generation.current === tick && !windowHidden()) {
            const row = queue.shift()!
            if (epochs.get(row.id) === sourceEpochs.current.get(row.id)) await read(row, tick)
          }
        }),
      )
    } catch (error) {
      if (tick === generation.current) {
        setSources([])
        setSnapshots({})
        setRefreshing({})
        fail(errorText(error))
      }
    }
  }, [source, read])
  useEffect(() => {
    const events = new TaskRefresh(() => {
      if (!windowHidden()) void refresh()
    })
    refreshEvents.current = events
    if (!windowHidden()) void refresh()
    const visible = () => {
      if (windowHidden()) events.close()
      else events.changed()
    }
    onVisibilityChange(visible)
    const stop = window.hq.listen((event) => {
      if (event.kind !== 'combinedTasksChanged') return
      if (event.state) {
        sourceEpochs.current.set(event.source, (sourceEpochs.current.get(event.source) ?? 0) + 1)
        for (const row of currentSources.current)
          if (row.id === event.source) {
            setSnapshots((prior) => ({ ...prior, [row.token]: { state: event.state! } }))
            setRefreshing((prior) => ({ ...prior, [row.token]: false }))
          }
      }
      if (!windowHidden()) events.changed()
    })
    return () => {
      generation.current++
      stop()
      offVisibilityChange(visible)
      events.close()
      refreshEvents.current = undefined
      void window.hq.call('combinedTaskClose', undefined).catch(() => {})
    }
  }, [refresh])
  const goalSources = sources.flatMap((row) => {
    const list = snapshots[row.token]?.list
    return list?.settings?.goals !== false && list?.goals ? [list] : []
  })
  const offers = sources.flatMap((row) => snapshots[row.token]?.list?.offers ?? [])
  // The Goals and Suggestions entries appear when any gateway has them.
  const navigation: TaskList = {
    rev: 0,
    tasks: [],
    ...(goalSources.length && { goals: [], settings: goalSources[0].settings }),
    ...(offers.length && { offers }),
    sections: sources.flatMap((row) => {
      const snapshot = snapshots[row.token]
      return snapshot?.state === 'online'
        ? (snapshot.list.sections ?? []).map((section) => ({
            ...section,
            id: listKey(row.id, section.id),
            name: section.name + ' · ' + row.name,
          }))
        : []
    }),
  }
  const selectedList = view.startsWith('list:')
    ? navigation.sections?.find((section) => 'list:' + section.id === view)
    : undefined
  const heading = selectedList?.name ?? viewTitle(view) ?? 'Choose a list'
  const online = sources.filter((row) => snapshots[row.token]?.state === 'online').length
  const nav = (
    <TaskNavigation
      list={navigation}
      dates={dates}
      active={view}
      busy={false}
      pending={false}
      heading={wide ? undefined : heading}
      switchView={select}
      launch={(next) => guardWorkspace(() => setPanel(next))}
    />
  )
  const openTask = async (row: TaskSourceRow, task: HQTask) => {
    setOpening((prior) => ({ ...prior, [row.token]: true }))
    fail('')
    const tick = generation.current
    try {
      await window.hq.call('combinedTaskOpen', { token: row.token, id: task.id, rev: task.rev })
    } catch (error) {
      if (tick === generation.current) {
        fail(errorText(error))
        await read(row, tick)
      }
    } finally {
      if (tick === generation.current) setOpening((prior) => ({ ...prior, [row.token]: false }))
    }
  }
  const state = (row: TaskSourceRow) => {
    const snapshot = snapshots[row.token]
    return (
      <div className="combined-task-status" role="status">
        <span>
          {!snapshot ? 'Loading tasks…' : snapshot.state === 'online' ? '' : status[snapshot.state]}
        </span>
        {snapshot && (
          <button
            onClick={() =>
              void (snapshot.state === 'unavailable' ? refresh() : read(row, generation.current))
            }
          >
            {uiText('Retry')}
          </button>
        )}
      </div>
    )
  }
  const header =
    titleSlot &&
    createPortal(
      <>
        {panel ? null : wide ? <span>{heading}</span> : nav}
        <Button
          plain
          icon={RefreshCw}
          label={uiText('Refresh combined tasks')}
          onClick={() => void refresh()}
        />
      </>,
      titleSlot,
    )
  if (panel)
    return (
      <div className="combined-tasks">
        {header}
        <div className="combined-tasks-controls">
          <p role="status">
            {online} of {sources.length} gateways
          </p>
        </div>
        {error && <p role="alert">{error}</p>}
        <CombinedGoals
          panel={panel}
          sources={sources}
          snapshots={snapshots}
          status={state}
          protect={protect}
          adopt={(token, snapshot) =>
            setSnapshots((prior) => (prior[token] ? { ...prior, [token]: snapshot } : prior))
          }
          read={(row) => read(row, generation.current)}
          openTask={(row, task) => void openTask(row, task)}
          back={() => setPanel(undefined)}
          review={() => guardWorkspace(() => setPanel('suggestions'))}
        />
      </div>
    )
  return (
    <div className="combined-tasks">
      {header}
      <div className="combined-tasks-controls">
        <p role="status">
          {online} of {sources.length} gateways · Read only
        </p>
        <input
          type="search"
          aria-label={uiText('Search combined tasks')}
          placeholder={uiText('Search tasks')}
          value={query}
          onChange={(e) => search(e.target.value)}
        />
      </div>
      {error && <p role="alert">{errorWords(error)}</p>}
      <div className="tasks-layout">
        {wide && nav}
        <div className="combined-tasks-results">
          {!sources.length && !error && <p role="status">{uiText('Loading task sources…')}</p>}
          {sources.map((row) => {
            const snapshot = snapshots[row.token]
            const list = snapshot?.state === 'online' ? snapshot.list : undefined
            const localList = list?.sections?.find(
              (section) => 'list:' + listKey(row.id, section.id) === view,
            )
            const groups = list
              ? taskGroups(
                  list,
                  localList ? `list:${localList.id}` : view.startsWith('list:') ? 'all' : view,
                  query,
                  dates,
                  (id) => id,
                )
              : []
            const filteredOut = view.startsWith('list:') && !localList
            return (
              <section className="combined-task-source" key={row.token} aria-label={'Tasks on ' + row.name}>
                <h3>{row.name}</h3>
                {list && refreshing[row.token] && (
                  <p className="combined-task-status" role="status">
                    {uiText('Refreshing tasks…')}
                  </p>
                )}
                {!snapshot || snapshot.state !== 'online' ? (
                  state(row)
                ) : filteredOut ? null : groups.length ? (
                  groups.map((group, index) => (
                    <Section key={index} title={group.label}>
                      {group.rows.map((task) => (
                        <div
                          key={task.id}
                          className={'task-row' + (task.status === 'done' ? ' completed' : '')}
                        >
                          <span
                            className="combined-task-state"
                            aria-label={task.status === 'done' ? uiText('Completed') : 'Not completed'}
                          >
                            {task.status === 'done' ? <CircleCheck size={20} /> : <Circle size={20} />}
                          </span>
                          <button
                            data-task={listKey(row.id, task.id)}
                            disabled={!!opening[row.token] || !!refreshing[row.token]}
                            onClick={() => void openTask(row, task)}
                          >
                            <TaskRowCopy
                              task={task}
                              description={[
                                row.name,
                                task.who !== 'me' &&
                                  task.bot &&
                                  (task.who === 'together' ? 'With ' : '') + task.bot,
                                list?.sections?.find((section) => section.id === task.section)?.name,
                                task.repeat,
                                ...(task.tags?.map((tag) => '#' + tag) ?? []),
                              ]
                                .filter(Boolean)
                                .join(' · ')}
                            />
                            {task.due && <small className="task-due">{dates.label(task.due)}</small>}
                          </button>
                        </div>
                      ))}
                      {(group.more ?? 0) > 0 && group.view && (
                        <button
                          onClick={() =>
                            select(('list:' + listKey(row.id, group.view!.slice(5))) as TaskView)
                          }
                        >
                          {uiText('Show')} {group.more} {uiText('more')}
                        </button>
                      )}
                    </Section>
                  ))
                ) : (
                  <p className="combined-task-status">{uiText('No tasks in this view')}</p>
                )}
              </section>
            )
          })}
        </div>
      </div>
    </div>
  )
}
