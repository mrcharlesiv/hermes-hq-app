import { TabLeading, TabStatusDot, tabStatus } from './TabLeading'
import { uiText } from '../shared/localization'
import { pinAction } from './chatPin'
import { useBotTasks } from './useTaskChats'
import { isTaskRow } from '../shared/taskChatIndex'
import { chatWorking } from '../shared/kanbanCards'
import { threadMeta } from '../threadViews'
import { useBotDirectory, useOlderRows } from './botDirectory'
import { hiddenChatTabRows } from '../chatTabDirectory'
import { sessionName, showSession } from '../shared/sessionPresentation'
import { sessionTitleHint } from '../shared/sessionTitles'
import { draftInList } from '../sessionMetadata'
import { ordinaryChat, primaryChat, mergeSession } from '../shared/sessionVisibility'
import { memo, useLayoutEffect, useRef, useState, type KeyboardEvent, type MouseEvent } from 'react'
import { Archive, ArrowRight, Bot as BotMark, Mail, MailOpen, X, Pin, Plus } from 'lucide-react'
import {
  get,
  navigate,
  sessionDirectoryOwnerScope,
  hasUnread,
  newChatFor,
  openInspectorTab,
  selectBot,
  set,
  toast,
  useHQ,
} from '../store'
import { keyFor, millis, storedId } from '../shared/identity'
import { short } from '../shared/messages'
import { cleanPreviewText } from '../hq/bot-preview'
import { lastShownMessage } from '../shared/chatPreview'
import type { Bot, Thread } from '../shared/types'
import { dismissTab, rememberTabs, selectTabs, visitTab, tabUnread, type ChatTab } from '../shared/chatTabs'
import { chatTabBooks, chatTabReply } from '../chatTabState'
import { visibleWindowTabs, remoteTab } from '../windowTabSync'
import { changeSession, sessionListMarks, type SessionRow, type SideAction } from '../sessionActions'
import { pinnedNow, useSessionChanges } from '../sessionChanges'
import { fileSpring } from '../fileSpring'
import { anchor, Menu, type Action, type MenuPoint } from './ui'
import './ChatTabs.css'

function sortTime(r: SessionRow) {
  return millis(r.last_active_at ?? r.started_at)
}
function preview(text: string | undefined) {
  return short(cleanPreviewText(text), 120)
}
// The tabs rerender on keystrokes and network changes. Reuse the settled
// preview until that chat receives a new row array.
const tabPreviews=new WeakMap<Thread['rows'],string>()
function tabPreview(rows:Thread['rows']){
 const saved=tabPreviews.get(rows)
 if(saved!==undefined)return saved
 const detail=preview(lastShownMessage(rows,true)?.text)
 tabPreviews.set(rows,detail)
 return detail
}
function tabTitle(tab:ChatTab){
 return [tab.title,tab.needs?'Needs you':tab.working?'Working…':tab.unread?'Unread':'',tab.detail].filter(Boolean).join('\n')
}
function Dot({ tab }: { tab: ChatTab }) {
  return <TabStatusDot status={tabStatus(tab)} announce />
}
function move(e:KeyboardEvent<HTMLElement>){
 if(e.altKey||e.metaKey||e.ctrlKey||e.shiftKey)return
 const rows=Array.from(e.currentTarget.querySelectorAll<HTMLButtonElement>('button[data-chat]'))
 const i=rows.indexOf(e.target as HTMLButtonElement)
 if(i<0)return
 const n=rows.length
 const map:Record<string,number>={Home:0,End:n-1,ArrowLeft:(i+n-1)%n,ArrowRight:(i+1)%n}
 if(!Object.hasOwn(map,e.key))return
 e.preventDefault()
 e.stopPropagation()
 rows[map[e.key]].focus()
}

// The open chat streams many times a second. Only its identity matters here.
export const ChatTabs = memo(function ChatTabs({ bot, sid }: { bot: Bot; sid?: string }) {
  const profile = bot.id
  const key = useHQ((s) => s.key)
  const online = useHQ((s) => s.status === 'online')
  const readonly = useHQ((s) => !!s.host?.readOnly)
  const threads = useHQ(threadMeta)
  const cards = useHQ((s) => s.chatCards)
  const tasks = useBotTasks(profile)
  const sideUnread = useHQ((s) => s.sideUnread.get(profile))
  const unread = useHQ((s) => hasUnread(bot, s.prefs))
  const { pending, busy } = useSessionChanges()
  const [menu, open] = useState<{ id: string; at: MenuPoint }>()
  const [, refresh] = useState(0)
  const localTabs = useHQ((s) => s.windowTabs)
  const sharedTabs = useHQ((s) => s.gatewayTabs)
  const warned = useRef(false)
  const track = useRef<HTMLDivElement>(null)
  const current = key === keyFor(profile) ? undefined : sid
  const scope = sessionDirectoryOwnerScope(profile)
  const order = chatTabBooks().book(scope)
  const directory = useBotDirectory(profile, online, bot.lastActive)
  const marks = sessionListMarks(profile)
  const owner = sessionDirectoryOwnerScope(profile)
  const listed = new Map<string, SessionRow>()
  const main = threads[keyFor(profile)]
  const blocked = new Set([
    ...hiddenChatTabRows(profile, scope),
    ...pending.filter((p) => p.profile === profile).map((p) => p.sid),
  ])
  const ignore = (r: SessionRow) =>
    !ordinaryChat(r) || r.source === 'bot_room' || primaryChat(r, bot.session, main?.sid)
  const listedIds = new Set((directory?.rows ?? []).map(storedId))
  // A kept or pinned chat older than the first page is still one of the tabs.
  const beyond = directory?.more
    ? [
        ...new Set([...[...order.kept].reverse(), ...Object.keys(marks).filter((id) => marks[id]?.pinned)]),
      ].filter(
        (id) =>
          !listedIds.has(id) &&
          !blocked.has(id) &&
          !marks[id]?.archived &&
          id !== bot.session &&
          id !== main?.sid &&
          !tasks?.some((row) => row.id === id),
      )
    : []
  const older = useOlderRows(profile, beyond, online)
  for (const row of [...(directory?.rows ?? []), ...(older ?? [])]) {
    const id = storedId(row)
    if (id && !ordinaryChat(row)) blocked.add(id)
    if (!id || id === main?.sid || id === bot.session || ignore(row) || blocked.has(id)) continue
    listed.set(id, mergeSession(listed.get(id), row))
  }
  for (const row of tasks ?? []) {
    if (!ignore(row) && !blocked.has(row.id)) listed.set(row.id, row)
  }
  const all = new Map<string, ChatTab>()
  for (const [id, row] of listed) {
    const local = threads[keyFor(profile, id)]
    if (
      blocked.has(id) ||
      local?.archived ||
      marks[id]?.archived ||
      !ordinaryChat({ id, source: local?.source || marks[id]?.source })
    )
      continue
    if (
      !showSession(row, local, {
        selected: current === id,
        draft: draftInList(keyFor(profile, id), local),
        pinned: marks[id]?.pinned,
        working: chatWorking(cards, local, id, row.id, row.session_id),
      })
    )
      continue
    all.set(id, {
      id,
      title: isTaskRow(row) ? row.title : sessionName(row, sessionTitleHint(scope, id) ?? local?.title),
      working: (!!local?.running || row.running) || chatWorking(cards, local, id, row.id, row.session_id),
      needs: !!local?.prompts.length,
      unread:
        current !== id &&
        tabUnread(row.unread ?? undefined, local?.unread, !!sideUnread?.has(id), marks[id]?.unread, {
          reply: chatTabReply(scope, id),
          began: listedIds.has(id) ? (directory?.began ?? 0) : 0,
        }),
      pinned: !!pinnedNow(owner, id, row.pinned ?? marks[id]?.pinned),
      at: (isTaskRow(row) && local?.rows.at(-1)?.time) || sortTime(row),
      count: typeof row.message_count === 'number' ? row.message_count : undefined,
      reply: chatTabReply(scope, id),
      attention: local?.prompts.length ? JSON.stringify(local.prompts.map((p) => p.id).sort()) : undefined,
      detail: local?.rows.length
        ? tabPreview(local.rows)
        : preview(row.last_reply ?? row.preview ?? undefined),
    })
  }
  // The loaded chat may be older than the picker page, or created just now.
  for (const local of Object.values(threads)) {
    const id = local.sid
    if (
      !id ||
      !ordinaryChat({ id, source: local.source || marks[id]?.source }) ||
      !local.requested ||
      local.profile !== profile ||
      local.archived ||
      marks[id]?.archived ||
      blocked.has(id) ||
      all.has(id) ||
      !showSession({ message_count: local.loading ? undefined : local.rows.length }, local, {
        selected: id === current,
        draft: draftInList(keyFor(profile, id), local),
        pinned: marks[id]?.pinned,
        working: chatWorking(cards, local),
      }) ||
      (id !== current &&
        !local.running &&
        !chatWorking(cards, local) &&
        !local.unread &&
        !order.kept.has(id) &&
        !draftInList(keyFor(profile, id), local) &&
        !local.queued.length &&
        !local.prompts.length)
    )
      continue
    all.set(id, {
      id,
      title: sessionName(listed.get(id) ?? {}, sessionTitleHint(scope, id) ?? local.title),
      working: local.running || chatWorking(cards, local),
      needs: !!local.prompts.length,
      unread: current !== id && !!(local.unread || sideUnread?.has(id)),
      pinned: !!pinnedNow(owner, id, marks[id]?.pinned),
      at: local.rows.at(-1)?.time ?? 0,
      count: local.rows.length,
      reply: chatTabReply(scope, id),
      attention: local.prompts.length ? JSON.stringify(local.prompts.map((p) => p.id).sort()) : undefined,
      detail: tabPreview(local.rows),
    })
  }
  const upper = visibleWindowTabs(localTabs, sharedTabs).filter(
    (tab) => tab.profile === profile && tab.sid && !remoteTab(tab, sharedTabs),
  )
  const seeds = !order.initialized && directory ? upper.filter((tab) => !order.closed.has(tab.sid!)) : []
  // The first directory page need not contain an older, already-open upper tab.
  // Its saved label is display metadata, not permission to open a transcript.
  for (const tab of upper) {
    const id = tab.sid!
    if (
      all.has(id) ||
      listed.has(id) ||
      blocked.has(id) ||
      marks[id]?.archived ||
      (!order.kept.has(id) && !seeds.includes(tab))
    )
      continue
    all.set(id, {
      id,
      title: sessionName({}, tab.title),
      working: chatWorking(cards, undefined, id),
      needs: false,
      unread: !!sideUnread?.has(id),
      pinned: !!pinnedNow(owner, id, marks[id]?.pinned),
      at: tab.used ?? 0,
      reply: chatTabReply(scope, id),
    })
  }
  const seeded = seeds.length
    ? { ...order, kept: new Set([...order.kept, ...seeds.map((tab) => tab.sid!)]) }
    : order
  const selection = selectTabs([...all.values()], current, seeded)
  const { tabs } = selection
  const position = JSON.stringify(tabs.map((tab) => tab.id))
  useLayoutEffect(() => {
    if (directory || !online) {
      for (const tab of seeds) visitTab(order, tab.sid!, tab.used ?? 0)
      rememberTabs(order, selection)
      if (directory) order.initialized = true
      persist()
    }
  })
  function persist() {
    if (!chatTabBooks().save(scope, order) && !warned.current) {
      warned.current = true
      toast('Could not save the local session index.')
    }
  }
  useLayoutEffect(() => {
    track.current
      ?.querySelector('[aria-current="true"]')
      ?.scrollIntoView({ inline: 'nearest', block: 'nearest' })
  }, [position, current])
  if (!all.size && !current) return null
  const mainTab: ChatTab = {
    id: '',
    title: bot.name,
    working: !!main?.running || chatWorking(cards, main, bot.session),
    needs: !!main?.prompts.length,
    unread: key !== keyFor(profile) && unread,
    pinned: true,
    at: bot.lastActive,
    detail: preview(bot.preview),
  }
  const onMain = key === keyFor(profile)
  const switchTo = (id?: string) => {
    if (id ? id === current : onMain) return
    void selectBot(profile, id)
  }
  const close = async (id: string) => {
    const tab = all.get(id),
      index = tabs.findIndex((row) => row.id === id)
    if (!tab || index < 0) return
    const neighbour = tabs[index + 1] ?? tabs[index - 1]
    if (id === current) {
      await selectBot(profile, neighbour?.id)
      const state = get(),
        active = state.threads[state.key]
      if (
        sessionDirectoryOwnerScope(profile) !== scope ||
        (active?.profile === profile && (active.sid ?? active.requested) === id)
      )
        return
    }
    if (sessionDirectoryOwnerScope(profile) !== scope) return
    dismissTab(order, id, tab)
    persist()
    useSessionChanges.setState((state) => ({ localRevision: (state.localRevision ?? 0) + 1 }))
    refresh((n) => n + 1)
    if (get().active === profile)
      requestAnimationFrame(() => {
        const buttons = Array.from(
          document.querySelectorAll<HTMLButtonElement>('.chat-tabs button[data-chat]'),
        )
        buttons.find((button) => button.dataset.chat === (neighbour?.id ?? ''))?.focus()
      })
  }
  const context = (e: MouseEvent<HTMLElement>, id: string) => {
    e.preventDefault()
    open({ id, at: anchor(e) })
  }
  function actions(id: string): Action[] {
    const row = listed.get(id),
      tab = all.get(id)
    if (!tab) return []
    const canChange = !!row && !isTaskRow(row) && online && !readonly && !busy.includes(keyFor(profile, id))
    const change = (type: SideAction) => {
      if (row)
        void changeSession(profile, row, type)
          .then(() => {
            const thread = keyFor(profile, id)
            if (type === 'read' || type === 'unread')
              set((s) =>
                s.threads[thread]
                  ? {
                      threads: {
                        ...s.threads,
                        [thread]: { ...s.threads[thread], unread: type === 'unread' },
                      },
                    }
                  : {},
              )
          })
          .catch(toast)
    }
    if (row && isTaskRow(row))
      return [
        { label: uiText('Open task'), icon: BotMark, action: () => navigate('tasks', profile, row.task_id) },
        { label: uiText('Close tab'), icon: X, action: () => void close(id) },
      ]
    return [
      pinAction(profile, id, !!tab.pinned, !canChange, change),
      {
        label: tab.unread ? uiText('Mark as read') : uiText('Mark as unread'),
        icon: tab.unread ? MailOpen : Mail,
        disabled: !canChange || tab.working || tab.needs,
        action: () => change(tab.unread ? 'read' : 'unread'),
      },
      {
        label: uiText('Archive chat'),
        divider: true,
        icon: Archive,
        disabled: !canChange || tab.working || tab.needs,
        action: () => change('archive'),
      },
      { label: uiText('Close tab'), icon: X, divider: true, action: () => void close(id) },
    ]
  }
  return (
    <div className="chat-tabs" role="group" aria-label={'Chat tabs for ' + bot.name} onKeyDown={move}>
      <div className="chat-tab-item chat-tab-main">
        <button
          className="chat-tab main-tab"
          data-chat=""
          title={tabTitle(mainTab)}
          {...fileSpring({ profile }, () => selectBot(profile))}
          aria-current={onMain}
          onClick={() => switchTo()}
        >
          <TabLeading session={false} status={tabStatus(mainTab)} announce />
          <span className="ellipsis">{uiText('Bot Chat')}</span>
        </button>
      </div>
      <div
        className="chat-track"
        ref={track}
        onWheel={(e) => {
          const el = e.currentTarget
          if (!e.deltaX && el.scrollWidth > el.clientWidth) el.scrollLeft += e.deltaY
        }}
      >
        {tabs.map((tab) => (
          <div
            key={tab.id}
            className="chat-tab-item"
            onMouseDown={(e) => {
              if (e.button === 1) e.preventDefault()
            }}
            onAuxClick={(e) => {
              if (e.button === 1) {
                e.preventDefault()
                void close(tab.id)
              }
            }}
          >
            <button
              data-chat={tab.id}
              {...fileSpring({ profile, sid: tab.id }, () => selectBot(profile, tab.id))}
              className="chat-tab"
              title={tabTitle(tab)}
              aria-keyshortcuts="Delete"
              aria-haspopup="menu"
              aria-expanded={menu?.id === tab.id}
              aria-current={current === tab.id}
              onContextMenu={(e) => context(e, tab.id)}
              onKeyDown={(e) => {
                if (
                  !e.altKey &&
                  !e.ctrlKey &&
                  !e.metaKey &&
                  !e.shiftKey &&
                  (e.key === 'Delete' || e.key === 'Backspace')
                ) {
                  e.preventDefault()
                  e.stopPropagation()
                  void close(tab.id)
                } else if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) {
                  e.preventDefault()
                  e.stopPropagation()
                  const r = e.currentTarget.getBoundingClientRect()
                  open({ id: tab.id, at: { x: r.left, y: r.bottom + 6 } })
                }
              }}
              onClick={() => switchTo(tab.id)}
            >
              <TabLeading session status={tabStatus(tab)} announce />
              <span className="ellipsis">{tab.title}</span>
              {tab.pinned && <Pin className="tab-pin" size={12} aria-hidden="true" />}
            </button>
            <button
              type="button"
              className="window-close"
              aria-label={uiText('Close tab for %@').replace('%@', () => tab.title)}
              title={uiText('Close tab for %@').replace('%@', () => tab.title)}
              onClick={(e) => {
                e.stopPropagation()
                void close(tab.id)
              }}
            >
              <X size={13} aria-hidden="true" />
            </button>
          </div>
        ))}
      </div>
      <button
        className="chat-tabs-all"
        onClick={() => openInspectorTab('sessions')}
        title={uiText('Show all chats in the inspector')}
      >
        {uiText('All')} {all.size}
        {directory?.more ? '+' : ''}
        {selection.overflow && (
          <Dot
            tab={{
              ...mainTab,
              working: false,
              needs: selection.overflow === 'needs',
              unread: selection.overflow === 'unread',
            }}
          />
        )}
        <ArrowRight size={13} />
      </button>
      {!readonly && (
        <button
          className="chat-tabs-new"
          onClick={() => newChatFor(profile)}
          aria-label={uiText('Start a new chat')}
          title={uiText('New chat')}
        >
          <Plus size={16} />
        </button>
      )}
      {menu && all.has(menu.id) && (
        <Menu at={menu.at} items={actions(menu.id)} close={() => open(undefined)} />
      )}
    </div>
  )
})
