import { cancelLinkedDictation } from '../linkedDictationLifetime'
import { openAllGatewayRoute } from '../allGateways'
import { sessionName, namedTitle } from '../shared/sessionPresentation'
import { sessionTitleHint } from '../shared/sessionTitles'
import { sessionDirectoryOwnerScope } from '../store'
import { returnToSearch, useSearchBack } from '../searchReturn'
import { useLayoutEffect, useRef, type RefObject } from 'react'
import { gatewayTabLabel } from '../shared/gatewayTabs'
import { keyFor } from '../shared/identity'
import { canOpenWork } from '../shared/availability'
import { lockedSession } from '../sessionChanges'
import {
  localTabKey,
  rememberWindowTab,
  sessionTab,
  trimWindowTabs,
  visit,
  windowTabKey,
  windowTabLimit,
  type WindowRoute,
  type WindowTab,
} from '../shared/windowTabs'
import {
  focusConversation,
  get,
  guardBotInfo,
  guardWorkspace,
  hasUnread,
  navigate,
  requestCloseBotInfo,
  selectBot,
  set,
  startDraft,
  toast,
  useHQ,
} from '../store'
import {
  deferTabClose,
  editWindowBook,
  remoteTab,
  reportTabStatus,
  tabIsBusy,
  watchedTabs,
} from '../windowTabSync'

function available(route: WindowRoute) {
  const s = get()
  if (s.gatewayTabs?.presentation && route.gateway !== s.gatewayTabs.id && !route.page)
    return !!s.allGatewaySections?.some(
      (g) =>
        g.id === route.gateway && g.state === 'online' && g.bots.some((b) => b.profile === route.profile),
    )
  if (s.gatewayTabs?.enabled && route.gateway !== s.gatewayTabs.id)
    return s.gatewayTabs.gateways.some((g) => g.id === route.gateway)
  const bot = s.bots.find((b) => b.id === route.profile)
  if (!bot || bot.hidden) return false
  if (route.page) return canOpenWork(s.host, route.page)
  const thread = s.threads[localTabKey(route)]
  if (route.draftKey) return !!thread
  return !thread?.archived && !(route.sid && lockedSession(route.profile, route.sid))
}

// Run the requested change only after the user has accepted every pending edit.
// In particular, cancellation cannot move the history cursor or close tabs.
export function leaveDetail(action: () => void) {
  if (get().recording && !cancelLinkedDictation()) return toast('Finish recording before switching chats.')
  guardWorkspace(() => void guardBotInfo(action))
}

export function activate(
  tab: WindowTab & { page?: WindowRoute['page'] },
  after?: () => void,
  historyIndex?: number,
) {
  leaveDetail(() => {
    const s = get()
    const shared = s.gatewayTabs?.enabled ? s.gatewayTabs : undefined
    const route = { ...tab, gateway: tab.gateway ?? shared?.id ?? '' }
    if (!available(route)) return toast('This conversation is unavailable.')
    if (shared?.presentation && !tab.page && !tab.draftKey) {
      openAllGatewayRoute(route.gateway, tab.profile, tab.sid, historyIndex, after)
      return
    }
    if (remoteTab(tab, shared)) {
      void window.hq
        .call('gatewayUse', {
          id: route.gateway,
          profile: tab.profile,
          sid: tab.sid,
          page: tab.page,
          historyIndex,
          activationId: deferTabClose(after),
        })
        .catch(toast)
      return
    }
    deferTabClose()
    const key = localTabKey(tab)
    if (historyIndex !== undefined) set({ windowJump: { ...route, historyIndex } })
    if (tab.page) navigate(tab.page, tab.profile)
    else if (s.key === key && !s.noChat) {
      if (s.workspace || s.sidebarOpen) navigate('chat')
      else if (s.manage) requestCloseBotInfo()
      else focusConversation()
    } else if (tab.draftKey) startDraft(tab.profile, '', s.threads[key].draftProject, false, undefined, key)
    else void selectBot(tab.profile, tab.sid)
    if (get().key === key && !get().noChat && !get().workspace) after?.()
  })
}

// Observe committed destinations, including those opened by search, native menu
// commands and notifications. Repaints and title changes are not new visits.
export function useWindowNavigation(bar: RefObject<HTMLDivElement | null>) {
  const searchBack = useSearchBack()
  const key = useHQ((s) => s.key)
  const requested = useHQ((s) => s.threads[s.key]?.requested)
  const threadProfile = useHQ((s) => s.threads[s.key]?.profile)
  // An OpenClaw page has no entry of its own in the shared history. Back returns to the chat under it.
  const claw = useHQ((s) => s.workspace?.page === 'openclaw')
  const page = useHQ((s) => (s.workspace?.page === 'openclaw' ? undefined : s.workspace?.page))
  const embedded = useHQ((s) =>
    s.gatewayTabs?.presentation && !s.workspace ? s.allGatewayTarget : undefined,
  )
  const hostProfile = useHQ((s) => s.workspace?.profile ?? s.active)
  const profile = embedded?.target.profile ?? hostProfile
  const empty = useHQ((s) => s.noChat)
  const local = useHQ((s) => s.windowHistory)
  const snapshot = useHQ((s) => s.gatewayTabs)
  const jump = useHQ((s) => s.windowJump)
  const shared = snapshot?.enabled ? snapshot : undefined
  const { history, index } = shared ?? local
  const source = embedded?.target.id ?? shared?.id
  const selectedSession = embedded ? embedded.session : requested
  const draftKey = !embedded && !requested && threadProfile && key !== keyFor(threadProfile) ? key : undefined
  const last = useRef<string>('')

  useLayoutEffect(() => {
    const signature = JSON.stringify([
      source,
      page,
      profile,
      page ? null : empty ? null : embedded ? (selectedSession ?? 'main') : key,
      embedded?.title,
    ])
    if (last.current === signature && !jump) return
    const first = !last.current
    last.current = signature
    if (jump) set({ windowJump: undefined })
    if (!page && empty) return
    const route: WindowRoute = {
      gateway: source ?? '',
      profile,
      ...(page ? { page } : { sid: selectedSession, draftKey }),
    }
    const thread = get().threads[key]
    const bot = get().bots.find((b) => b.id === profile)
    const tab: WindowTab = {
      profile,
      sid: selectedSession,
      draftKey,
      gateway: draftKey ? undefined : source,
      title: embedded
        ? namedTitle(embedded.title) || embedded.bot.name
        : requested || draftKey
          ? namedTitle(thread?.title) || undefined
          : bot?.name,
      used: Date.now(),
    }
    const id = windowTabKey(tab)
    // Use the available viewport, not the intrinsic width of a short list.
    const availableWidth =
      window.innerWidth - (bar.current?.querySelector('.window-tabs')?.getBoundingClientRect().left ?? 0) - 80
    const cap = windowTabLimit(availableWidth)
    // A draft stays in this window, so it has no entry in a book main keeps.
    const recordHistory = !shared || !draftKey || !!page
    void editWindowBook((book) => {
      const history = recordHistory ? visit(book, route, jump?.historyIndex) : book
      if (page) return { ...history, tabs: book.tabs }
      const opened = !book.tabs.some((t) => windowTabKey(t) === id)
      const tabs = rememberWindowTab(book.tabs, tab)
      return { ...history, tabs: first || opened ? trimWindowTabs(tabs, cap, id, tabIsBusy) : tabs }
    }, jump?.activationId)
  }, [
    key,
    requested,
    page,
    profile,
    empty,
    source,
    selectedSession,
    embedded?.title,
    shared?.presentation,
    jump,
  ])

  function target(step: number) {
    // An unsent draft has no entry in the history main keeps.
    let i = index + (step === -1 && !page && (empty || (shared && draftKey)) ? 0 : step)
    while (history[i] && !available(history[i])) i += step
    const route = history[i]
    if (!route) return
    return () => activate(shared ? route : { ...route, gateway: undefined }, undefined, i)
  }
  return {
    back: searchBack ? () => {
      if (!get().modal && (!page || window.dispatchEvent(new Event('hq-back', { cancelable: true })))) returnToSearch()
    } : claw ? () => {
      if (window.dispatchEvent(new Event('hq-back', { cancelable: true }))) navigate('chat')
    } : target(-1),
    forward: target(1),
    selectedId:
      page || empty || claw
        ? undefined
        : windowTabKey({ profile, sid: selectedSession, draftKey, gateway: draftKey ? undefined : source }),
  }
}

function tabUnread(tab: WindowTab) {
  const s = get()
  const bot = s.bots.find((b) => b.id === tab.profile)
  return !!(sessionTab(tab)
    ? s.threads[localTabKey(tab)]?.unread || (tab.sid && s.sideUnread.get(tab.profile)?.has(tab.sid))
    : bot && hasUnread(bot, s.prefs))
}

function tabTitle(tab: WindowTab) {
  const s = get()
  if (!sessionTab(tab)) return s.bots.find((b) => b.id === tab.profile)?.name
  const hint = tab.sid ? sessionTitleHint(sessionDirectoryOwnerScope(tab.profile), tab.sid) : undefined
  return namedTitle(sessionName({ title: tab.title }, hint)) || namedTitle(s.threads[localTabKey(tab)]?.title)
}

export function updateTabLabels(tabs: WindowTab[]) {
  const s = get()
  const changes = new Map<string, string>()
  for (const tab of tabs) {
    if (remoteTab(tab, s.gatewayTabs) || tab.draftKey) continue
    const raw = tabTitle(tab)
    const title = s.gatewayTabs?.enabled ? gatewayTabLabel(raw) : raw
    if (title && title !== tab.title) changes.set(windowTabKey(tab), title)
  }
  if (changes.size)
    void editWindowBook((book) => ({
      ...book,
      tabs: book.tabs.map((tab) => {
        const title = changes.get(windowTabKey(tab))
        return title ? { ...tab, title } : tab
      }),
    }))
  // Another window's All Gateways tabs cannot see this gateway's work itself.
  reportTabStatus(
    watchedTabs(s.gatewayTabs).flatMap((tab) => {
      if (!s.bots.some((b) => b.id === tab.profile)) return []
      const thread = s.threads[localTabKey(tab)]
      return [
        {
          profile: tab.profile,
          sid: tab.sid,
          title: gatewayTabLabel(tabTitle(tab)),
          busy: tabIsBusy(tab),
          unread: tabUnread(tab),
          needs: !!(thread?.prompts.length || thread?.groupActions?.length),
        },
      ]
    }),
  )
}
