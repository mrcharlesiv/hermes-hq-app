import { useState } from 'react'
import { ChevronLeft, Plus } from 'lucide-react'
import { uiText } from '../shared/localization'
import type { CombinedGoalRequest, TaskSourceRow, TaskSourceSnapshot } from '../shared/combinedTasks'
import type { TaskChange } from '../shared/taskActions'
import type { HQTask, TaskList } from '../shared/tasks'
import { errorText } from '../shared/identity'
import { guardWorkspace, toast, useHQ } from '../store'
import type { Bot } from '../shared/types'
import { goalDetail, goalStatus, TaskGoals, type GoalOwner } from './TaskGoals'
import { Suggestions } from './TaskTools'
import { Row, Section } from './ui'

export type GoalPanel = 'goals' | 'suggestions'
type Props = {
  panel: GoalPanel
  sources: TaskSourceRow[]
  snapshots: Record<string, TaskSourceSnapshot>
  /** The state line of a gateway that has nothing to show. */
  status: (row: TaskSourceRow) => React.ReactNode
  /** Keep the answer to a change as that gateway's current list. */
  adopt: (token: string, snapshot: TaskSourceSnapshot) => void
  read: (row: TaskSourceRow) => Promise<TaskSourceSnapshot | undefined>
  openTask: (row: TaskSourceRow, task: HQTask) => void
  protect: (key?: string) => void
  back: () => void
  review: () => void
}
const nothing: TaskList = { rev: 0, tasks: [] }
const goalsOf = (snapshot?: TaskSourceSnapshot) =>
  snapshot?.state === 'online' && snapshot.list.settings?.goals !== false && snapshot.list.goals ? snapshot : undefined
// The owner's Bots, under the owner's names. Only name and handle are read here.
const roster = (bots: { profile: string; name: string }[] = []) => bots.map(bot => ({ id: bot.profile, name: bot.name }) as Bot)

/** Goals and proposals of every gateway, each kept with its owner. Reads come from the combined Tasks view. */
export function CombinedGoals(props: Props) {
  const { panel, sources, snapshots, protect } = props
  const [query, search] = useState('')
  // A goal is its gateway and id together. `token` changes with the gateway's sign-in.
  const [selected, select] = useState<{ token?: string; goal: string | null }>()
  const [busy, wait] = useState(false)
  const [error, fail] = useState('')
  const zone = useHQ(s => s.prefs.timezone)
  const row = sources.find(source => source.token === selected?.token)
  const held = row ? goalsOf(snapshots[row.token]) : undefined
  const goal = held?.list.goals?.find(item => item.id === selected?.goal)
  const targets = sources.filter(source => goalsOf(snapshots[source.token])?.writable)

  const ask = (request: CombinedGoalRequest) => window.hq.call('combinedGoals', request)
  const run = (request: CombinedGoalRequest) => void ask(request).catch(error => toast(errorText(error)))
  async function apply(source: TaskSourceRow, change: TaskChange, message: string) {
    if (busy) return false
    wait(true); fail('')
    try {
      const { snapshot } = await ask({ action: 'change', token: source.token, change, timezone: zone || Intl.DateTimeFormat().resolvedOptions().timeZone })
      if (snapshot) props.adopt(source.token, snapshot)
      toast((snapshot?.state === 'online' && snapshot.list.warning) || message + ' · ' + source.name)
      return true
    } catch (error) {
      const text = errorText(error)
      fail(source.name + ': ' + text)
      if (/changed/.test(text)) await props.read(source)
      return false
    } finally { wait(false) }
  }
  const back = () => guardWorkspace(() => {
    fail('')
    if (selected) select(undefined)
    else props.back()
  })

  // A gateway that went away takes its goal and its editor with it.
  const lost = selected?.token !== undefined && (!held || !!selected.goal && !goal)
  const owner: GoalOwner | undefined = selected && !lost ? {
    key: row?.token, name: row?.name, own: !!row?.own, writable: row ? !!held?.writable : true,
    openThere: () => row && run({ action: 'open', token: row.token }),
    chat: id => row && run({ action: 'chat', token: row.token, goal: id }),
    picker: selected.goal === null ? <div className="task-fields"><label className="task-notes">
      {uiText('Gateway')}
      <select className="field" aria-label={uiText('Gateway')} required value={selected.token ?? ''} disabled={busy}
        onChange={e => select({ goal: null, token: e.target.value || undefined })}>
        <option value="" disabled>{uiText('Choose a gateway')}</option>
        {targets.map(source => <option key={source.token} value={source.token}>{source.name}</option>)}
      </select>
    </label></div> : <p className="combined-task-status">{row?.name}{!held?.writable && ' · ' + uiText('Read only')}</p>,
  } : undefined

  return <div className="tasks-workspace combined-goals" onKeyDown={e => {
    if (e.key === 'Escape' && !e.nativeEvent.isComposing && !busy) { e.preventDefault(); back() }
  }}>
    <div className="task-inline">
      <button type="button" className="secondary" disabled={busy} onClick={back}>
        <ChevronLeft size={16} />{selected && panel === 'goals' ? uiText('Goals') : uiText('Tasks')}
      </button>
      <h3>{panel === 'goals' ? uiText('Goals') : uiText('Suggestions')}</h3>
      {panel === 'goals' && !selected && <button type="button" className="secondary" onClick={props.review}>{uiText('Review proposals')}</button>}
    </div>
    {error && <p role="alert" className="feedback">{error}</p>}
    {lost && <p role="alert">{uiText('This goal’s gateway is no longer available.')}</p>}
    {panel === 'goals' && owner ? <TaskGoals key={selected!.goal === null ? 'new' : selected!.token + ':' + selected!.goal}
      list={held?.list ?? nothing} bots={roster(held?.bots)} busy={busy} owner={owner}
      draft={goal ?? null} closed={() => select(undefined)} back={back} protect={protect}
      // A goal's tasks are read here and changed on their own gateway.
      tasks={{ add: async () => false, patch: () => {}, toggle: () => {} }}
      link={async goal => goal}
      apply={async (change, message) => !!row && await apply(row, change, message)}
      open={task => row && props.openTask(row, task)} />
    : <>
      {panel === 'goals' && <div className="task-quick">
        <input type="search" className="field" aria-label={uiText('Search goals')} placeholder={uiText('Search goals')} value={query} onChange={e => search(e.target.value)} />
        <button type="button" className="primary" disabled={!targets.length} onClick={() => select({ goal: null })}><Plus size={16} /> {uiText('New goal')}</button>
      </div>}
      {sources.map(source => {
        const snapshot = snapshots[source.token]
        const list = snapshot?.state === 'online' ? snapshot.list : undefined
        const goals = goalsOf(snapshot)?.list.goals?.filter(g =>
          [g.title, g.why, g.lead, ...g.helpers, ...g.milestones.map(m => m.title)].join(' ').toLowerCase().includes(query.toLowerCase()))
        return <section className="combined-task-source" key={source.token} aria-label={(panel === 'goals' ? 'Goals on ' : 'Proposals on ') + source.name}>
          <h3>{source.name}</h3>
          {!list ? props.status(source)
            : panel === 'suggestions' ? <Suggestions list={list} busy={busy || !snapshot?.writable} bots={roster(snapshot?.bots)} proposalsOnly back={back} protect={protect}
              apply={(change, message) => apply(source, change, message)}
              latest={async () => {
                const latest = await props.read(source)
                if (latest?.state !== 'online') throw Error('This gateway changed. Refresh and try again.')
                return latest.list
              }} />
            : list.settings?.goals === false ? <p className="combined-task-status" role="status">{uiText('Goals is turned off in HQ.')}</p>
            : !goals ? <p className="combined-task-status" role="status">{uiText('Goals need a newer HQ add-on on this gateway.')}</p>
            : !goals.length ? <p className="combined-task-status">{query ? uiText('No matching goals.') : uiText('No goals yet')}</p>
            : Object.entries(goalStatus).map(([id, label]) => {
              const matches = goals.filter(g => g.status === id)
              return matches.length ? <Section key={id} title={label}>
                {matches.map(g => <Row key={g.id} action={() => { fail(''); select({ token: source.token, goal: g.id }) }}
                  detail={goalDetail(g, list.tasks)}>{g.title}</Row>)}
              </Section> : null
            })}
        </section>
      })}
    </>}
  </div>
}
