import { macOrWindows } from '../shared/computer'
import { uiText } from '../shared/localization'
import { TaskSourcePicker } from './TaskSourcePicker'
import { CombinedTasks } from './CombinedTasks'
import { CombinedJobs } from './CombinedJobs'
import { PageHeading } from './PageHeading'
import { lazy, Suspense, useLayoutEffect, useRef, useState } from 'react'
import { ChevronLeft, ChevronDown, Maximize2, Search, SquarePen } from 'lucide-react'
import { startFiltered } from '../filteredStart'
import {
  guardWorkspace,
  modal,
  navigate,
  openAgent,
  openSessionDraft,
  set,
  settings,
  startDraft,
  useHQ,
  recordingHeld,
} from '../store'
import type { Bot, Thread } from '../shared/types'
import type { Workspace } from '../workspace'
import { hasProjects, isHQ } from '../shared/availability'
import { workspaceLabel } from '../workspaceLabel'
import { ClawSections } from './agent/ClawSections'
import type { FeatureProps } from './agent/AgentHub'
import { Inbox, Projects } from './agent/Projects'
import { Conversation } from './agent/Conversation'
import { Memories, TaskBoard } from './agent/Workspace'
import { HQMemory } from './HQKnowledge'
import { BotFiles } from './ChatFiles'
import { Routines } from './Details'
import { faceSize } from './Face'
import { GroupFace } from './Sidebar'
import {QuickActions} from './quick/QuickActions'
import { WorkspaceChats, ChatProjects, useProjectSelection } from './ChatDirectory'
import { Button, Spinner } from './ui'
import { load } from '../lazy'
import '../agent.css'

const WorkspaceFiles = lazy(load.workspaceFiles)
const ShellPage = lazy(() => load.shellPage().then((m) => ({ default: m.ShellPage })))
const Tiles = lazy(() => load.tiles().then((m) => ({ default: m.Tiles })))
const Tasks = lazy(() => load.tasks().then((m) => ({ default: m.Tasks })))

const protect = (kind?: string) => set({ workEdit: kind })
export default function WorkPage({
  route,
  active,
  t,
  showSearch,
  panel = false,
}: {
  route: Workspace
  active: Bot
  t: Thread
  showSearch: boolean
  panel?: boolean
}) {
  const bots = useHQ((s) => s.bots)
  const readOnly = useHQ(s => s.host?.readOnly)
  const askProject = useHQ(s => hasProjects(s.host) && s.prefs.askNewProject !== false)
  const recording = useHQ((s) => !!s.recording)
  const hq = useHQ((s) => isHQ(s.host))
  const { page, profile } = route
  const groupFiles = page === 'files' && !!active.members && profile === active.id
  const bot = groupFiles ? active : bots.find((b) => b.id === profile && !b.members)
  const title = useRef<HTMLHeadingElement>(null)
  const [taskTitle, setTaskTitle] = useState<HTMLSpanElement | null>(null)
  const [taskSource, setTaskSource] = useState(
    () => localStorage.getItem('hq.tasks.allGateways.source') ?? 'combined',
  )
  const taskSources = useHQ(
    (s) =>
      macOrWindows(s.host?.platform) &&
      !!s.host?.canSwitchGateways &&
      s.gatewayTabs?.presentation === true &&
      !window.hq.utility,
  )
  const combined = page === 'tasks' && taskSources && taskSource !== 'single' && !route.task
  // Work pages follow a window that shows All Gateways. One gateway: the pages as they always were.
  const allGatewayPages = useHQ(
    (s) =>
      macOrWindows(s.host?.platform) &&
      !!s.host?.canSwitchGateways &&
      (s.host?.engine !== 'openclaw' || (isHQ(s.host) && (page === 'sessions' || page === 'tiles'))) && s.gatewayTabs?.presentation === true &&
      !window.hq.utility,
  )
  const combinedJobs = page === 'jobs' && allGatewayPages && !hq
  // Chats combines gateways in All Gateways. Projects lists them in sections; an open project is this window's own.
  const [projectList, showProjectList] = useState(false)
  // Tasks consumes a deep link after opening the editor. Keep that editor
  // mounted without replacing the saved scope for the next visit.
  // A combined row opens its owner's editor. Remember the way back.
  const [combinedBack, setCombinedBack] = useState<string>()
  useLayoutEffect(() => {
    if (page !== 'tasks' || !route.task) return
    if (taskSource !== 'single') setCombinedBack(taskSource)
    setTaskSource('single')
  }, [page, route.task])
  const changeTaskSource = (source: string) =>
    !recordingHeld() &&
    guardWorkspace(() => {
      localStorage.setItem('hq.tasks.allGateways.source', source)
      if (route.task) set({ workspace: { ...route, task: undefined } })
      setCombinedBack(undefined)
      setTaskSource(source)
    })
  useLayoutEffect(() => {
    // The workspace can finish loading after the user has opened More again.
    if (document.querySelector('#workspace-more:popover-open')) return
    if (page === 'sessions' && bot) return
    title.current?.focus({ preventScroll: true })
  }, [page])
  const label = workspaceLabel(route)
  function content(bot: Bot) {
    const props: FeatureProps = {
      bot,
      t: t.profile === bot.id ? t : undefined,
      preferences: (tab) => settings(tab, bot.id),
      go: (next, query) => openAgent(next, query, bot.id),
      leave: guardWorkspace,
      protect,
      // Configuration is fetched afresh each time the Hermes dialog opens.
      invalidate: () => {},
    }
    switch (page) {
      case 'openclaw':
        return <ClawSections key={bot.id} work profile={bot.id} initial={route.section} protect={protect} go={props.go} />
      case 'sessions':
        return (
          <Sessions bot={bot} panel={panel} onProjects={showProjectList} allGateways={!!allGatewayPages} />
        )
      case 'terminal':
        return <ShellPage/>
      case 'quick-actions':
        return <QuickActions bot={bot} protect={protect} allGateways={!!allGatewayPages} />
      case 'board':
        return <TaskBoard {...props} workspace />
      case 'jobs':
        return combinedJobs ? (
          <CombinedJobs protect={protect} />
        ) : (
          <Routines bot={bot} workspace protect={protect} />
        )
      case 'files':
        return hq ? <BotFiles bot={bot} /> : <WorkspaceFiles bot={bot} t={t} />
      case 'tiles':
        return <Tiles bot={bot} protect={protect} allGateways={!!allGatewayPages} />
      case 'tasks':
        return combined ? (
          <CombinedTasks key={taskSource} source={taskSource} titleSlot={taskTitle} protect={protect} />
        ) : (
          <Tasks bot={bot} protect={protect} titleSlot={taskTitle} showSearch={showSearch} />
        )
      case 'projects':
        return <Projects {...props} />
      case 'memory':
        return hq ? <HQMemory bot={bot} protect={protect} leave={guardWorkspace} /> : <Memories {...props} />
      case 'activity':
        return <Conversation {...props} activity />
      case 'inbox':
        return <Inbox {...props} openJobs={() => navigate('jobs', bot.id)} />
    }
  }
  const Page = page === 'sessions' ? 'div' : 'main'
  return (
    <Page
      role={panel ? 'complementary' : 'main'}
      id={panel ? 'session-list' : undefined}
      className={'agent-dialog ' + (panel ? 'sidebar sessions-surface' : page === 'sessions' ? 'work-page sessions-surface' : 'work-page')}
      aria-label={label}
    >
      <header className="work-header window-drag">
        <PageHeading
          ref={title}
          title={label}
          allGateways={
            (page === 'sessions' && !projectList) ||
            combinedJobs ||
            ((page === 'tiles' || page === 'quick-actions') && !!allGatewayPages)
          }
          scope={page === 'tasks' || page === 'tiles' ? uiText('Shared across Bots') : undefined}
          source={
            page === 'tasks' && taskSources ? (
              <TaskSourcePicker value={route.task ? 'single' : taskSource} change={changeTaskSource} />
            ) : undefined
          }
        />
        {page === 'tasks' && <span ref={setTaskTitle} className="task-header-view" />}
        {page === 'tasks' && taskSources && combinedBack && !combined && (
          <button
            type="button"
            className="task-combined-back"
            onClick={() =>
              !recordingHeld() &&
              guardWorkspace(() => {
                if (route.task) set({ workspace: { ...route, task: undefined } })
                setCombinedBack(undefined)
                setTaskSource(combinedBack)
              })
            }
          >
            <ChevronLeft size={16} /> {uiText('Back to All Gateways')}
          </button>
        )}
        {showSearch && page !== 'tasks' && (
          <Button icon={Search} label={uiText('Search')} onClick={() => modal('search')} plain />
        )}
        {panel ? (
          <Button
            plain
            icon={Maximize2}
            label={uiText('Expand Sessions')}
            onClick={() => navigate('sessions', profile)}
          />
        ) : page === 'terminal' ? (
          <small>{uiText('Gateway computer')}</small>
        ) : page === 'tasks' || page === 'tiles' || combinedJobs ? null : groupFiles ? (
          <span className="work-profile">
            <GroupFace bot={active} size={faceSize.inline} />
            <span className="ellipsis">{active.name}</span>
          </span>
        ) : (
          <label className="work-profile">
            {bot && <GroupFace bot={bot} size={faceSize.inline} />}
            <span className="ellipsis">{bot?.name || uiText("Choose a Bot")}</span>
            <ChevronDown size={14} />
            <select
              value={bot?.id || ''}
              aria-label={uiText("Workspace Bot")}
              onChange={(e) => page === 'openclaw' ? openAgent('system', route.section?.split('/')[0], e.target.value) : navigate(page, e.target.value)}
            >
              {!bot && (
                <option value="" disabled>
                  {uiText("Choose a Bot")}
                </option>
              )}
              {bots
                .filter((b) => !b.members)
                .map((b) => (
                  <option value={b.id} key={b.id}>
                    {b.name} · @{b.id}
                  </option>
                ))}
            </select>
          </label>
        )}
        {page === 'sessions' && bot && !readOnly && (
          <Button
            plain
            icon={SquarePen}
            className="sessions-new"
            label={uiText("New chat")}
            disabled={recording}
            onClick={() => startFiltered() ? undefined : panel ? openSessionDraft() : askProject ? modal('newChatWith', bot.id) : startDraft(bot.id, '', undefined, true)}
          />
        )}
      </header>
      <div className="work-canvas">
        <div className="agent-scroll work-scroll" key={page === 'sessions' ? page : page + ':' + bot?.id}>
          <div className={'agent-fields work-body work-' + page}>
            {bot ? (
              <Suspense fallback={<div className="progress"><Spinner /></div>}>
                {content(bot)}
              </Suspense>
            ) : (
              <p role="status">{uiText("This Bot is no longer available. Choose another Bot to continue.")}</p>
            )}
          </div>
        </div>
      </div>
    </Page>
  )
}

function Sessions({
  bot,
  panel,
  onProjects,
  allGateways,
}: {
  bot: Bot
  panel: boolean
  allGateways: boolean
  /** Projects is showing this window's own gateway only. */
  onProjects: (shown: boolean) => void
}) {
  const projects = useHQ((s) => hasProjects(s.host) && !s.prefs.hideSessionProjects)
  const [choice, select] = useState<'Chats' | 'Projects'>('Chats')
  const view = projects ? choice : 'Chats'
  const [visited, visit] = useState(false)
  const selection = useProjectSelection(projects)
  const [total, count] = useState(0)
  // The combined list of several gateways says nothing about what is new.
  const unread = useHQ((s) => s.gatewayTabs?.presentation) ? 0 : total
  // In All Gateways the project list covers every gateway; an open project is this gateway's own.
  const ownProjects = view === 'Projects' && (!allGateways || !!selection.project)
  useLayoutEffect(() => {
    onProjects(ownProjects)
    return () => onProjects(false)
  }, [ownProjects])
  // Another window showing All Gateways asked for one of this gateway's projects.
  const target = useHQ((s) => s.projectTarget)
  useLayoutEffect(() => {
    if (!target) return
    set({ projectTarget: undefined })
    if (!projects) return
    select('Projects')
    visit(true)
    selection.setProject(target)
  }, [target])
  const root = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    if (panel || document.querySelector('#workspace-more:popover-open')) return
    const section = root.current?.querySelector<HTMLElement>(':scope > div:not([hidden]):not(.sessions-tabs)')
    // Inside a project the chats come first; its search field waits for a click.
    const field = section?.querySelector('.project-heading') ? null : section?.querySelector<HTMLInputElement>('input[type="search"]')
    let target = field || section?.querySelector<HTMLElement>('[aria-current="true"]') || section?.querySelector('button')
    // Expanding a long project keeps the scroll position. Don't strand keyboard
    // focus on Back or a selected chat above the visible rows.
    if (target && section?.scrollTop && section.querySelector('.project-heading')) {
      const viewport = section.getBoundingClientRect()
      const visible = (element: HTMLElement) => {
        const row = element.getBoundingClientRect()
        return row.top >= viewport.top && row.bottom <= viewport.bottom
      }
      if (!visible(target)) {
        target = Array.from(section.querySelectorAll<HTMLElement>('.project-conversation')).find(visible) ?? target
      }
    }
    target?.focus({ preventScroll: true })
    field?.select()
  }, [panel])
  return (
    <div className="sessions-page" ref={root}>
      {projects && (
        <div className="sessions-tabs segment-strip" role="group" aria-label={uiText("Session list")}>
          {(['Chats', 'Projects'] as const).map(name => (
            <button key={name} data-session-list={name === 'Chats' ? '' : undefined} aria-pressed={view === name}
              aria-label={uiText(name)} aria-description={name === 'Chats' && unread ? unread + ' ' + uiText('unread') : undefined} onClick={() => {
              if (name === 'Projects' && view === name) selection.setProject('')
              select(name)
              if (name === 'Projects') visit(true)
            }}>{uiText(name)}{name === 'Chats' && unread > 0 && <span className="tab-count" aria-hidden="true">{unread}</span>}</button>
          ))}
        </div>
      )}
      <div hidden={view !== 'Chats'}>
        <WorkspaceChats visible={view === 'Chats'} onUnread={count} />
      </div>
      {projects && visited && (
        <div hidden={view !== 'Projects'}>
          <ChatProjects
            bot={bot}
            {...selection}
            workspace
            visible={view === 'Projects'}
            allGateways={allGateways}
          />
        </div>
      )}
    </div>
  )
}
