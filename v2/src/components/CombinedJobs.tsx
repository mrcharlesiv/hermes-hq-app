import { computerText } from '../computerText'
import { uiText } from '../shared/localization'
import { placeTone } from '../icons/catalog'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { CalendarClock, Plus, RefreshCw, Search, X } from 'lucide-react'
import { errorText } from '../shared/identity'
import type { JobFields } from '../shared/jobs'
import { jobAttention, jobKey } from '../shared/jobAttention'
import { dismissJob, restoreJob, useJobsBadge } from '../jobsBadge'
import {
  jobSourceStatus,
  type JobSourceBot,
  type JobSourceRow,
  type JobSourceSnapshot,
} from '../shared/combinedJobs'
import { TaskRefresh } from '../shared/taskRefresh'
import { toast, useHQ } from '../store'
import { anchor, Button, Menu, menuGroups, Select, ViewMenu, type MenuPoint } from './ui'
import { PageActionField } from './PageActionField'
import { JobEditor } from './JobEditor'
import { JobHistory } from './JobHistory'
import {
  JobRow,
  jobStates,
  jobStatus,
  scheduleLabel,
  type JobState,
} from './Jobs'
import { gatewayJobs } from './jobPort'
import './jobs.css'
import './combinedJobs.css'

// Jobs of every gateway in a window showing All Gateways. Each gateway is its
// own section; a job keeps its gateway and Bot, so equal names never merge.
type Editing = { source: string; profile: string; job?: string; seed?: JobFields }
const place = (source: string, profile: string, job = '') => JSON.stringify([source, profile, job])

export function CombinedJobs({ protect }: { protect?: (kind?: 'job') => void }) {
  const [sources, setSources] = useState<JobSourceRow[]>()
  const [snapshots, setSnapshots] = useState<Record<string, JobSourceSnapshot>>({})
  const [reading, setReading] = useState<Record<string, boolean>>({})
  const [error, fail] = useState('')
  const [busy, wait] = useState(false)
  const [query, type] = useState('')
  const [filter, select] = useState<JobState>('All')
  const [open, expand] = useState('')
  const [remove, confirm] = useState('')
  const [run, confirmRun] = useState('')
  const [history, showHistory] = useState('')
  const [editing, edit] = useState<Editing>()
  const [menu, showMenu] = useState<MenuPoint>()
  const ignored = useJobsBadge((s) => s.dismissed)
  const draft = useRef<JobFields | undefined>(undefined)
  const generation = useRef(0)
  const writing = useRef(false)
  const mounted = useRef(true)
  const latest = useRef({ sources, snapshots })
  latest.current = { sources, snapshots }
  const language = useHQ((s) => s.prefs.language)
  const timezone = useHQ((s) => s.prefs.timezone)
  const date = useMemo(
    () =>
      new Intl.DateTimeFormat(language || undefined, {
        timeZone: timezone || undefined,
        month: 'short',
        day: 'numeric',
        hour: 'numeric',
        minute: '2-digit',
      }),
    [language, timezone],
  )
  const time = (value?: string | null) =>
    value && Number.isFinite(Date.parse(value)) ? date.format(new Date(value)) : ''

  const read = useCallback(async (row: JobSourceRow, tick: number) => {
    setReading((prior) => ({ ...prior, [row.token]: true }))
    const ask = () =>
      window.hq.call('combinedJobs', { action: 'read', token: row.token }).then(
        (reply) => reply.snapshot ?? { state: 'unavailable' as const },
        () => ({ state: 'unavailable' as const }),
      )
    let result = await ask()
    if (generation.current !== tick) return
    if (result.state === 'slow') {
      // Say so, then wait once more for the same read. No second request leaves this Mac.
      setSnapshots((prior) => ({ ...prior, [row.token]: result }))
      result = await ask()
      if (generation.current !== tick) return
    }
    setSnapshots((prior) => ({ ...prior, [row.token]: result }))
    setReading((prior) => ({ ...prior, [row.token]: false }))
  }, [])
  const events = useRef<TaskRefresh | undefined>(undefined)
  /** `all` reads every gateway again; otherwise only those without listed jobs. */
  const refresh = useCallback(
    async (all: boolean) => {
      if (all) events.current?.started()
      const tick = ++generation.current
      fail('')
      try {
        const rows = (await window.hq.call('combinedJobs', { action: 'sources' })).sources ?? []
        if (tick !== generation.current) return
        const known = latest.current.snapshots
        const kept = Object.fromEntries(
          rows.flatMap((row) => (known[row.token] ? [[row.token, known[row.token]]] : [])),
        )
        setSnapshots(kept)
        setReading({})
        setSources(rows)
        await Promise.all(
          rows.filter((row) => all || kept[row.token]?.state !== 'online').map((row) => read(row, tick)),
        )
      } catch (error) {
        if (tick === generation.current) {
          setSources([])
          setSnapshots({})
          setReading({})
          fail(errorText(error))
        }
      }
    },
    [read],
  )
  useEffect(() => {
    mounted.current = true
    const coalesced = new TaskRefresh(() => {
      if (!writing.current) void refresh(true)
    })
    events.current = coalesced
    void refresh(true)
    let soon: ReturnType<typeof setTimeout> | undefined
    const stop = window.hq.listen((event) => {
      if (event.kind !== 'combinedPagesChanged') return
      if (event.source !== undefined) {
        // That gateway came or went: its rows leave now, and only it is read again.
        const gone =
          latest.current.sources?.filter((row) => row.id === event.source).map((row) => row.token) ?? []
        setSnapshots((prior) =>
          Object.fromEntries(Object.entries(prior).filter(([token]) => !gone.includes(token))),
        )
        clearTimeout(soon)
        soon = setTimeout(() => {
          void refresh(false)
        }, 300)
      } else if (event.page === 'jobs') coalesced.changed()
    })
    return () => {
      mounted.current = false
      generation.current++
      stop()
      clearTimeout(soon)
      coalesced.close()
      events.current = undefined
      // A change already on its way finishes with its owner; then the view ends.
      if (!writing.current) void window.hq.call('combinedJobs', { action: 'close' }).catch(() => {})
    }
  }, [refresh])

  const all = useMemo(
    () =>
      (sources ?? []).flatMap((source) => {
        const snapshot = snapshots[source.token]
        return snapshot?.state !== 'online'
          ? []
          : snapshot.bots.flatMap((bot) =>
              bot.jobs.map(({ ticket, job }) => {
                const key = place(source.id, bot.profile, job.job_id)
                // This window's gateway keeps the dismissals made in its own Jobs page.
                const note = source.own ? bot.profile : place(source.id, bot.profile)
                const { issue, dismissed: hidden } = jobAttention(
                  job,
                  Date.now(),
                  ignored[jobKey(note, job.job_id)],
                )
                const searchBlob = [
                  source.name,
                  bot.name,
                  bot.profile,
                  job.name,
                  job.job_id,
                  job.prompt_preview,
                  job.schedule,
                  scheduleLabel(job.schedule),
                ]
                  .join(' ')
                  .toLocaleLowerCase()
                return {
                  source,
                  bot,
                  ticket,
                  job,
                  key,
                  note,
                  hidden,
                  issue: jobStatus(job) === 'Running' ? '' : issue,
                  state: jobStatus(job),
                  searchBlob,
                }
              }),
            )
      }),
    [sources, snapshots, ignored],
  )
  const search = query.trim().toLocaleLowerCase()
  const shown = useMemo(
    () =>
      all.filter(
        ({ state, issue, searchBlob }) =>
          (filter === 'All' || (filter === 'Issues' ? issue : state === filter)) &&
          (!search || searchBlob.includes(search)),
      ),
    [all, filter, search],
  )
  const counts = useMemo(() => {
    const result = Object.fromEntries(jobStates.map((state) => [state, 0])) as Record<JobState, number>
    result.All = all.length
    for (const item of all) {
      result[item.state]++
      if (item.issue) result.Issues++
    }
    return result
  }, [all])
  function resetSelection() {
    expand('')
    confirm('')
    confirmRun('')
    showHistory('')
    fail('')
  }
  async function act(item: (typeof all)[number], action: 'pause' | 'resume' | 'remove' | 'run') {
    if (busy) return
    wait(true)
    writing.current = true
    fail('')
    try {
      const { saved } = await window.hq.call('combinedJobs', { action, ticket: item.ticket })
      if (action === 'run')
        toast(
          item.source.remote || saved?.dispatch === 'claimed'
            ? 'Hermes accepted the run. Open history to check the result.'
            : 'Run queued for the next scheduler check.',
        )
      else if (saved?.warning) toast(saved.warning)
      if (mounted.current) resetSelection()
    } catch (error) {
      if (mounted.current) {
        fail(errorText(error))
        confirm('')
        confirmRun('')
      }
    } finally {
      writing.current = false
      if (mounted.current) {
        wait(false)
        void read(item.source, generation.current)
      } else void window.hq.call('combinedJobs', { action: 'close' }).catch(() => {})
    }
  }

  // Where a new job may go: every Bot of every gateway that accepts changes now.
  const destinations = (sources ?? []).flatMap((source) => {
    const snapshot = snapshots[source.token]
    return snapshot?.state === 'online' && snapshot.writable
      ? snapshot.bots.filter((bot) => !bot.failed).map((bot) => ({ source, bot }))
      : []
  })
  const held = (target: Editing) => {
    const source = sources?.find((row) => row.id === target.source)
    const snapshot = source && snapshots[source.token]
    const bot =
      snapshot?.state === 'online' ? snapshot.bots.find((row) => row.profile === target.profile) : undefined
    return {
      source,
      bot,
      ticket: target.job ? bot?.jobs.find((row) => row.job.job_id === target.job)?.ticket : undefined,
    }
  }
  if (editing) {
    const { source, bot, ticket } = held(editing)
    const here = place(editing.source, editing.profile)
    const gone = !source || !bot || (!!editing.job && !ticket)
    const done = () => {
      draft.current = undefined
      edit(undefined)
      resetSelection()
    }
    return (
      <div className="jobs-workspace combined-jobs">
        {!editing.job && (
          <label className="combined-job-destination">
            <span>{uiText('Gateway and Bot')}</span>
            <Select
              label={uiText('Gateway and Bot')}
              value={here}
              options={[
                ...(gone ? [[here, uiText('No longer available')] as [string, string]] : []),
                ...destinations.map(({ source, bot }): [string, string] => [
                  place(source.id, bot.profile),
                  source.name + ' · ' + bot.name,
                ]),
              ]}
              change={(value) => {
                const next = destinations.find(({ source, bot }) => place(source.id, bot.profile) === value)
                // Models and blueprints belong to the Bot; the text the person typed moves along.
                if (next)
                  edit({
                    source: next.source.id,
                    profile: next.bot.profile,
                    seed: draft.current && { ...draft.current, model: '', provider: '' },
                  })
              }}
            />
          </label>
        )}
        {gone ? (
          <>
            <p role="alert">
              {uiText('This gateway is no longer available for this job. Nothing was saved.')}
            </p>
            <button className="secondary" onClick={done}>
              {uiText('Cancel')}
            </button>
          </>
        ) : (
          <JobEditor
            key={here + (editing.job ?? '')}
            bot={{ id: here, name: source!.name + ' · ' + bot!.name }}
            id={editing.job}
            seed={editing.seed}
            draft={draft}
            protect={protect}
            cancel={done}
            port={gatewayJobs(source!.remote, ticket ? { ticket } : { bot: bot!.bot })}
            onSave={() => {
              done()
              if (!editing.job) {
                type('')
                select('All')
              }
              void read(source!, generation.current)
            }}
          />
        )}
      </div>
    )
  }

  const section = (source: JobSourceRow) => {
    const snapshot = snapshots[source.token]
    const rows = shown.filter((item) => item.source.token === source.token)
    const total = all.filter((item) => item.source.token === source.token).length
    const notes =
      snapshot?.state === 'online'
        ? snapshot.bots.flatMap((bot: JobSourceBot) =>
            bot.failed
              ? [uiText('Could not load jobs for %@.').replace('%@', () => bot.name)]
              : bot.warning
                ? [bot.name + ' · ' + bot.warning]
                : [],
          )
        : []
    return (
      <section
        className="combined-job-source"
        key={source.token}
        aria-label={uiText('Jobs on %@').replace('%@', () => source.name)}
      >
        <h3>
          {source.name}
          {snapshot?.state === 'online' && !snapshot.writable && <small> · {uiText('Read only')}</small>}
        </h3>
        {!snapshot || snapshot.state !== 'online' ? (
          <div className="combined-job-status" role="status">
            <span>{snapshot ? uiText(jobSourceStatus[snapshot.state]) : uiText('Loading jobs…')}</span>
            {snapshot?.state === 'closed' && (
              <button
                className="secondary"
                onClick={() =>
                  void window.hq
                    .call('gatewayUse', { id: source.id })
                    .catch((error) => fail(errorText(error)))
                }
              >
                {uiText('Open window')}
              </button>
            )}
            {snapshot && !['closed', 'sleeping', 'unsupported'].includes(snapshot.state) && (
              <button
                className="secondary"
                disabled={!!reading[source.token]}
                onClick={() => void refresh(false)}
              >
                {uiText('Retry')}
              </button>
            )}
          </div>
        ) : (
          <>
            {notes.map((note, index) => (
              <p className="hint" key={index}>
                {note}
              </p>
            ))}
            {rows.length ? (
              <div className="jobs-list box">
                <div className="jobs-heading" aria-hidden="true">
                  <span>{uiText('Job')}</span>
                  <span>{uiText('Schedule')}</span>
                  <span>{uiText('Next run')}</span>
                  <span>{uiText('Status')}</span>
                </div>
                {rows.map((item) => {
                  const { job, key } = item,
                    id = job.job_id
                  return (
                    <JobRow
                      key={key}
                      job={job}
                      ownerName={source.name + ' · ' + item.bot.name}
                      prefix={item.bot.name + ' · '}
                      issue={item.issue}
                      workspace
                      busy={busy}
                      time={time}
                      open={open === key}
                      removing={remove === key}
                      running={run === key}
                      historyOpen={history === key}
                      toggle={() => {
                        resetSelection()
                        expand(open === key ? '' : key)
                      }}
                      edit={() => {
                        edit({ source: source.id, profile: item.bot.profile, job: id })
                        resetSelection()
                      }}
                      askRun={() => {
                        confirmRun(key)
                        confirm('')
                      }}
                      cancelRun={() => confirmRun('')}
                      run={() => void act(item, 'run')}
                      toggleHistory={() => showHistory(history === key ? '' : key)}
                      flip={(paused) => void act(item, paused ? 'resume' : 'pause')}
                      remove={() => (remove === key ? void act(item, 'remove') : confirm(key))}
                      dismiss={() => {
                        if (!dismissJob(item.note, job))
                          toast(computerText('This dismissal could not be saved on this Mac.'))
                      }}
                      restore={
                        item.hidden
                          ? () => {
                              if (!restoreJob(item.note, id))
                                toast(computerText('This dismissal could not be saved on this Mac.'))
                            }
                          : undefined
                      }
                      history={
                        <JobHistory
                          profile={place(source.id, item.bot.profile)}
                          id={id}
                          port={gatewayJobs(source.remote, { ticket: item.ticket })}
                        />
                      }
                    />
                  )
                })}
              </div>
            ) : (
              !total && (
                <p className="combined-job-status" role="status">
                  {uiText('No jobs yet')}
                </p>
              )
            )}
          </>
        )}
      </section>
    )
  }
  return (
    <div className="jobs-workspace combined-jobs">
      <div className="jobs-toolbar">
        <ViewMenu
          label={uiText('Filter jobs')}
          title={filter === 'All' ? uiText('All jobs') : filter}
          items={jobStates.flatMap((state) =>
            !counts[state] && state !== 'All' && filter !== state
              ? []
              : [
                  {
                    label: state === 'All' ? uiText('All jobs') : state,
                    hint: String(counts[state]),
                    checked: state === filter,
                    action: () => {
                      select(state)
                      resetSelection()
                    },
                  },
                ],
          )}
        />
        <label className="search-field">
          <Search size={15} />
          <input
            data-focus
            aria-label={uiText('Search jobs')}
            type="search"
            placeholder={uiText('Search jobs')}
            value={query}
            onChange={(e) => {
              type(e.target.value)
              resetSelection()
            }}
          />
          {query && (
            <Button icon={X} label={uiText('Clear search')} plain size={15} onClick={() => type('')} />
          )}
        </label>
        <Button
          data-page-refresh
          label={uiText('Refresh jobs')}
          icon={RefreshCw}
          plain
          size={16}
          disabled={busy || Object.values(reading).some(Boolean)}
          onClick={() => {
            resetSelection()
            void refresh(true)
          }}
        />
        <button
          className="primary"
          aria-haspopup="menu"
          disabled={busy || !destinations.length}
          title={destinations.length ? undefined : uiText('No gateway accepts new jobs right now')}
          onClick={(event) => showMenu(anchor(event))}
        >
          <Plus size={16} />
          {uiText('New job')}
        </button>
        {menu && (
          <Menu
            at={menu}
            close={() => showMenu(undefined)}
            items={menuGroups(
              ...(sources ?? []).map((source) =>
                destinations
                  .filter((row) => row.source.token === source.token)
                  .map(({ bot }) => ({
                    label: source.name + ' · ' + bot.name,
                    action: () => {
                      draft.current = undefined
                      edit({ source: source.id, profile: bot.profile })
                      resetSelection()
                    },
                  })),
              ),
            )}
          />
        )}
      </div>
      {error && (
        <div className="error" role="alert">
          {error}
        </div>
      )}
      {!sources && !error && <p role="status">{uiText('Loading jobs…')}</p>}
      {sources?.map(section)}
      {!!all.length && !shown.length && (
        <div className="jobs-empty" role="status">
          <CalendarClock size={28} data-hq-tone={placeTone('jobs')} />
          <h3>{uiText('No matching jobs')}</h3>
          <button
            className="secondary"
            onClick={() => {
              type('')
              select('All')
            }}
          >
            {uiText('Clear filters')}
          </button>
        </div>
      )}
      <PageActionField
        page="jobs"
        query={query}
        search={(value) => {
          type(value)
          resetSelection()
        }}
      />
    </div>
  )
}
