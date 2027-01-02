import { thisComputer, macOrWindows, keysHere } from '../shared/computer'
import { uiText } from '../shared/localization'
import { PageActionField, usePageQuery } from './PageActionField'
import { useShallow } from 'zustand/react/shallow'
import { faceActivity } from '../shared/faceActivity'
import { chatWorking } from '../shared/kanbanCards'
import { conversationFrame, threadMeta } from '../threadViews'
import { openWork } from '../rail'
import { workRoute } from '../shared/gatewayActions'
import { navigationIcons } from './NavigationIcon'
import type { BotCommand } from '../shared/gateways'
import { AllGatewayBots } from './AllGatewayBots'
import { allGatewayListPrefs, changeAllGatewayList, retryAllGateways } from '../allGateways'
import { botViewMenu, type BotViewChoices } from './botArrangeMenu'
import { PageHeading } from './PageHeading'
import { GatewaySwitcher } from './GatewaySwitcher'
import { showLinkedBots } from './LinkedBots'
import { useLinkedBotRows } from './LinkedBotActions'
import { EmptyRoster, RosterNotice } from './RosterNotice'
import { rosterEmpty } from '../shared/rosterNotice'
import { GuideInvitation } from './HQ2Guide'
import { useBotSwipe } from './useBotSwipe'
import { fileSpring } from '../fileSpring'
import { hasUnreadSideChat, chatOrigin, ordinaryChat } from '../shared/sessionVisibility'
import { memo, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type MouseEvent, type DragEvent, type ReactNode } from 'react'
import { offVisibilityChange, onVisibilityChange, windowHidden } from '../windowVisibility'
import {
  RefreshCw,
  UserRound as UserIcon,
  Archive,
  ArchiveRestore,
  ArrowDown,
  ArrowLeft,
  ArrowRight,
  ArrowUp,
  BellOff,
  CheckCheck,
  ChevronDown,
  ChevronRight,
  ChevronsUpDown,
  CircleUserRound,
  CircleDashed,
  CloudOff,
  Copy,
  CopyPlus,
  FolderInput,
  FolderPlus,
  Keyboard,
  Laptop,
  ListFilter,
  MoreHorizontal,
  PanelLeft,
  PanelLeftOpen,
  Pencil,
  Pin,
  PinOff,
  Plus,
  Search,
  Server,
  Shapes,
  SquarePen,
  Star,
  Trash2,
  Users,
} from 'lucide-react'
import {isMuted} from '../shared/notifications'
import { botMuteActions } from './BotMute'
import { botVoiceActions } from '../botVoice'
import { viewingMenu } from './chatViewing'
import { botFavorite } from './favoriteAction'
import { useFirstMatch } from './useFirstMatch'
import { Face } from './Face'
import { localMainBot } from '../shared/mainBot'
import { setMainBot } from './ChatKeys'
import { Button, Menu, menuGroups, keyboardContext, anchor, copy, type MenuPoint, type Action } from './ui'
import {
  command,
  muteBot,
  editBot,
  get,
  openBotInfo,
  hasUnread,
  loadRoster,
  markSeen,
  markUnread,
  modal,
  navigate,
  newChat,
  newChatFor,
  openAgent,
  pref,
  requestCloseBotInfo,
  selectBot,
  set,
  settings,
  toast,
  toggle,
  useHQ,
} from '../store'
import type { Bot, Thread } from '../shared/types'
import { canOpenAgent, isHQ, isRemote, isOpenClaw } from '../shared/availability'
import { setRosterFilter } from '../windowTabSync'
import { matchesBotView, botActivities, botKinds, botViewSort, orderBotRows, type BotActivity, type BotKind } from '../shared/botView'
import { matchesBotSearch, searchWords } from '../shared/botSearch'
import { botSortTime, keyFor } from '../shared/identity'
import { botStatus } from '../hq/bot-status'
import { liveStep, presenceOf, usePresence } from '../botPresence'
import { BotTime } from './BotTime'
import { askDeleteSection, unassigned, useSectionDelete } from '../sectionDelete'
import { useBrowserFollow } from './useBrowserFollow'
import { maxTiles, nextPinOrder, pinnedTiles } from '../hq/pinned-model'
import { movedBlock, movedRows } from '../shared/botMoves'
import { hideBot } from '../botHide'
import { botPreview, previewLine } from '../hq/bot-preview'

export const GroupFace = memo(function GroupFace({ bot, size = 36, still }: { bot: Bot; size?: number; still?: boolean }) {
  const members = useHQ(
    useShallow((s) => {
      if (!bot.members || bot.image) return []
      const found: Bot[] = []
      for (const id of bot.members) {
        const match = s.bots.find((b) => b.id === id)
        if (match) found.push(match)
        if (found.length === 2) break
      }
      return found
    }),
  )
  if (!bot.members || bot.image) return <Face bot={bot} size={size} still={still} />
  if (members.length < 2) return <Face bot={bot} size={size} still={still} />
  return (
    <span className="group-face" style={{ width: size, height: size }}>
      <Face bot={members[0]} size={size * 0.7} still={still} />
      <Face bot={members[1]} size={size * 0.7} still={still} />
    </span>
  )
})
export function pinAction(bot: Bot) {
  // A hidden Bot keeps its pin for when it comes back. Until then it is not on show.
  const on = bot.pinned && !bot.hidden
  return {
    label: bot.members ? (on ? uiText("Unpin group") : uiText("Pin group")) : on ? uiText("Unpin Bot") : uiText("Pin Bot"),
    icon: on ? PinOff : Pin,
    action: () => void editBot(bot.id, { pinned: !on, hidden: false }).catch(toast),
  }
}

import {BotChats,chatModeMenu} from './BotChats'
import {attached,useLiveWaiting} from '../liveWaiting'
export function botInfoActions(bot: Bot): [Action, ...Action[]] {
  const leading = <GroupFace bot={bot} size={21} />
  if (bot.members)
    return [
      { label: uiText("Group info"), leading, action: () => modal('roomInfo', bot.id) },
      ...(bot.localRoom
        ? [{ label: uiText("Edit group members"), icon: Users, action: () => modal('members', bot.id) }]
        : []),
    ]
  return [{ label: uiText("Bot Info"), leading, action: () => openBotInfo(bot.id) }]
}

const unreadProfiles = new WeakMap<ReturnType<typeof threadMeta>, Set<string>>()
function unreadSideChats(threads: ReturnType<typeof threadMeta>) {
  const previous = unreadProfiles.get(threads)
  if (previous) return previous
  const profiles = new Set(Object.values(threads).filter(t =>
    t.requested && !t.archived && t.unread && ordinaryChat(chatOrigin(t))).map(t => t.profile))
  unreadProfiles.set(threads, profiles)
  return profiles
}

export function botStatusActions(bot: Bot, inChat = false): Action[] {
  const { prefs, threads } = get()
  const unread = hasUnread(bot, prefs) || get().sideUnread.has(bot.id) || hasUnreadSideChat(bot.id, threads)
  const target = bot.members ? 'group' : 'Bot'
  return [
    {
      label: uiText('Mark ' + (inChat ? target + ' ' : '') + (unread ? 'as read' : 'as unread')),
      icon: unread ? CheckCheck : CircleDashed,
      action: () => (unread ? markSeen(bot.id, Date.now(), true) : markUnread(bot.id)),
    },
    ...botMuteActions(bot),
    pinAction(bot),
  ]
}

/** Delete Bot…, for any Bot but the gateway's own first one. */
export function deleteBotAction(bot: Bot): Action[] {
  const { host, status, bots } = get()
  if (bot.members) return []
  const base = { label: uiText("Delete Bot…"), icon: Trash2, danger: true, divider: true }
  // HQ's own Bots are equal, but one always stays.
  if (isHQ(host)) return bots.filter(b => !b.members).length > 1
    ? [{ ...base, disabled: !!host?.readOnly || status !== 'online', action: () => modal('deleteBot', bot.id) }] : []
  if (bot.primary || !isOpenClaw(host) && bot.id === 'default') return []
  if (!isOpenClaw(host)) return [{ ...base, disabled: !!host?.readOnly || status !== 'online', action: () => modal('deleteBot', bot.id) }]
  // OpenClaw removes an agent from its own page, opened as another agent: an agent can't delete itself.
  const other = bots.find(b => b.primary && !b.members)?.id
  return other && canOpenAgent(host, 'system', 'agentManager')
    ? [{ ...base, action: () => openAgent('system', 'agentManager', other) }] : []
}

/** Where a Bot or group can go, for its row's menu and Bot Info. */
export function sectionActions(bot: Bot): Action[] {
  const { prefs, bots } = get()
  const sections = [
    ...new Set([
      ...prefs.sections,
      ...bots.filter((b) => !b.members).map((b) => b.section),
      ...(bot.members ? ['Group chats'] : []),
      'Unassigned',
    ]),
  ]
  return [
    ...sections.map((section) => ({
      label: section,
      choice: 'radio' as const,
      checked: bot.section === section,
      // As on the iPhone, a pinned Bot or group stays pinned and goes to this section when it is unpinned.
      action: () => void editBot(bot.id, { section, hidden: false }).catch(toast),
    })),
    {
      label: uiText("New section"),
      icon: FolderPlus,
      divider: true,
      action: () => {
        set({ sectionName: undefined })
        modal('section', bot.id)
      },
    },
  ]
}

/** What the menu of another gateway's Bot needs to know about that gateway.
 * All Gateways builds it from the owner's presence. */
export type BotMenuContext = {
  claw: boolean
  readOnly: boolean
  agentFiles: boolean
  jobs: boolean
  unread: boolean
  muted: boolean
  mutedForever: boolean
  main?: boolean
  chats?: string
  sections: string[]
  leading?: ReactNode
  run: (command: BotCommand) => void
}

/** Carry out one Bot menu choice made in another window, with this window's own gateway and checks. */
export function runBotCommand(bot: Bot, command: BotCommand) {
  const { host, prefs } = get()
  // The main profile can't be hidden or filed, whatever an older menu offered.
  const main = bot.primary || (!isOpenClaw(host) && bot.id === 'default')
  const change = (patch: Parameters<typeof editBot>[1]) => void editBot(bot.id, patch).catch(toast)
  switch (command.kind) {
    case 'info':
      return bot.members ? modal('roomInfo', bot.id) : openBotInfo(bot.id)
    case 'members':
      return modal('members', bot.id)
    case 'newChat':
      return newChatFor(bot.id)
    case 'face':
      return modal('editFace', bot.id)
    case 'edit':
      return modal('edit', bot.id)
    case 'share':
      return modal('share', bot.id)
    case 'history':
      return modal('sessions', bot.id)
    case 'agentFiles':
      return openAgent('system', 'agentFiles', bot.id)
    case 'jobs':
      return openWork('jobs', bot.id)
    case 'main':
      return void (host?.readOnly || setMainBot(bot.id, host?.gatewayId))
    case 'newSection':
      set({ sectionName: undefined })
      return modal('section', bot.id)
    case 'read':
      return command.unread ? markUnread(bot.id) : markSeen(bot.id, Date.now(), true)
    case 'readAll':
      // A cold owner can have waited for a roster and for this lazy import.
      return command.members?.forEach(({profile, account, session}) => {
        const live = get()
        if (live.status !== 'online' || live.host?.pluginAccountScope !== account) return
        if (session && live.bots.some(b => b.id === profile && !b.hidden && b.session === session))
          markSeen(profile, Date.now(), true)
      })
    case 'mute':
      if (command.hours !== null || isMuted(prefs, bot.id)) muteBot(bot.id, command.hours ?? undefined)
      return
    case 'pin':
      return void (bot.pinned === command.pinned || pinAction(bot).action())
    case 'hide':
      return void (main || change({ hidden: command.hidden, pinned: false }))
    case 'section':
      return void (main || change({ section: command.section, hidden: false }))
    case 'chats': {
      const next = { ...prefs.botChats }
      if (command.mode) next[bot.id] = command.mode
      else delete next[bot.id]
      pref({ botChats: next, ...(bot.pinned && command.mode ? { pinnedLook: 'rows' as const } : {}) })
    }
  }
}

/** The Bot menu of another gateway's Bot: each choice goes to its owner as a command. */
export function remoteBotActions(bot: Bot, via: BotMenuContext): Action[] {
  const run = (command: BotCommand) => via.run(command)
  const details: [Action, ...Action[]] = [
    bot.members
      ? { label: uiText('Group info'), leading: via.leading, action: () => run({ kind: 'info' }) }
      : { label: uiText('Bot Info'), leading: via.leading, action: () => run({ kind: 'info' }) },
    ...(bot.members && bot.localRoom
      ? [{ label: uiText('Edit group members'), icon: Users, action: () => run({ kind: 'members' }) }]
      : []),
  ]
  const organize: Action[] = []
  const visibility: Action[] = []
  if (!bot.members) {
    if (!via.readOnly)
      details.push({ label: uiText('New chat'), icon: SquarePen, action: () => run({ kind: 'newChat' }) })
    details.push(
      { label: uiText('Edit Face'), icon: Shapes, action: () => run({ kind: 'face' }) },
      { label: uiText('Edit Bot'), icon: Pencil, action: () => run({ kind: 'edit' }) },
      { label: uiText('Share'), icon: navigationIcons.share, action: () => run({ kind: 'share' }) },
      { label: uiText('Copy Bot handle'), icon: Copy, action: () => void copy('@' + bot.id) },
      { label: uiText('Chat history'), icon: navigationIcons.history, action: () => run({ kind: 'history' }) },
    )
    if (via.claw && via.agentFiles)
      details.push({
        label: uiText('Agent settings and files'),
        leading: <navigationIcons.advanced className="setting-mark" size={18} />,
        action: () => run({ kind: 'agentFiles' }),
      })
    if (via.claw && via.jobs)
      details.push({ label: uiText('Scheduled jobs'), icon: navigationIcons.jobs, action: () => run({ kind: 'jobs' }) })
    if (!bot.hidden && !via.readOnly && via.main !== undefined)
      organize.push({
        label: via.main ? uiText('Main Bot') : uiText('Set as Main Bot'),
        icon: Star,
        checked: !!via.main,
        disabled: !!via.main,
        action: () => run({ kind: 'main' }),
      })
    if (!bot.hidden)
      organize.push(
        chatModeMenu(bot, get().prefs, { current: via.chats ?? '', pick: (mode) => run({ kind: 'chats', mode }) }),
      )
  }
  if (!bot.primary && (via.claw || bot.id !== 'default')) {
    organize.push({
      label: uiText('Move to section'),
      icon: FolderInput,
      sub: [
        ...[...new Set([...via.sections, ...(bot.members ? ['Group chats'] : [])])].map((section) => ({
          label: section,
          choice: 'radio' as const,
          checked: bot.section === section,
          action: () => run({ kind: 'section', section }),
        })),
        { label: uiText('New section'), icon: FolderPlus, divider: true, action: () => run({ kind: 'newSection' }) },
      ],
    })
    visibility.push({
      label: bot.hidden ? uiText('Unhide') : uiText('Hide from Bots'),
      icon: bot.hidden ? ArchiveRestore : Archive,
      action: () => run({ kind: 'hide', hidden: !bot.hidden }),
    })
  }
  return menuGroups(details, remoteBotStatusActions(bot, via), organize, visibility)
}

/** The same owner-qualified status group in the row and Chat actions menu. */
export function remoteBotStatusActions(bot: Bot, via: BotMenuContext, inChat = false): Action[] {
  const run = (command: BotCommand) => via.run(command)
  const target = bot.members ? 'group' : 'Bot'
  return [
    {
      label: uiText('Mark ' + (inChat ? target + ' ' : '') + (via.unread ? 'as read' : 'as unread')),
      icon: via.unread ? CheckCheck : CircleDashed,
      action: () => run({ kind: 'read', unread: !via.unread }),
    },
    ...botMuteActions(bot, false, {
      muted: via.muted,
      forever: via.mutedForever,
      set: (hours) => run({ kind: 'mute', hours: hours ?? null }),
    }),
    {
      label: bot.members
        ? uiText(bot.pinned ? 'Unpin group' : 'Pin group')
        : uiText(bot.pinned ? 'Unpin Bot' : 'Pin Bot'),
      icon: bot.pinned ? PinOff : Pin,
      action: () => run({ kind: 'pin', pinned: !bot.pinned }),
    },
  ]
}

/** Move one section among those on screen. Only visible slots change places, so
 * a filter can't delete an empty or unshown user section. */
export function moveSection(shown: string[], section: string, by: number) {
  const next = [...shown],
    i = next.indexOf(section)
  next.splice(i, 1)
  next.splice(Math.max(0, i + by), 0, section)
  const visible = new Set(next),
    sections = get().prefs.sections
  let position = 0
  pref({
    sections: [...new Set([...sections, ...next])].map((id) => (visible.has(id) ? next[position++] : id)),
  })
}

/** A section heading's menu, shared by the single list and All Gateways. */
export function sectionHeadingActions({ section, index, count, members, claw, move }: {
  section: string
  index: number
  count: number
  members: Bot[]
  claw: boolean
  move: (by: number) => void
}): Action[] {
  return [
    ...(!claw || isHQ(get().host) ? [{
      label: uiText('New Bot'),
      icon: Plus,
      action: () => {
        set({ sectionName: section })
        modal('new')
      },
    }] : []),
    {
      label: uiText('New section'),
      icon: FolderPlus,
      action: () => {
        set({ sectionName: undefined })
        modal('section')
      },
    },
    {
      label: uiText('Rename section'),
      divider: true,
      icon: Pencil,
      action: () => {
        set({ sectionName: section })
        modal('section')
      },
      disabled: section === 'Group chats',
    },
    { label: uiText('Move up'), icon: ArrowUp, divider: true, disabled: index === 0, action: () => move(-1) },
    { label: uiText('Move down'), icon: ArrowDown, disabled: index === count - 1, action: () => move(1) },
    {
      label: uiText('Mark all as read'),
      icon: CheckCheck,
      divider: true,
      action: () => members.forEach((b) => markSeen(b.id, Date.now(), true)),
    },
    ...(section === unassigned || section === 'Group chats' ? [] : [{
      label: uiText('Delete Section'),
      icon: Trash2,
      danger: true,
      divider: true,
      action: () => askDeleteSection(section),
    }]),
  ]
}

export function botActions(bot: Bot, moves: Action[] = []): Action[] {
  const { prefs, host } = get()
  const change = (patch: Parameters<typeof editBot>[1]) => {
    void editBot(bot.id, patch).catch(toast)
  }
  const details = botInfoActions(bot)
  const organize: Action[] = []
  if (!bot.members) {
    if (!host?.readOnly) details.push({
      label: uiText("New chat"), icon: SquarePen, hint: '⌥ ⌘ N', action: () => newChatFor(bot.id),
    })
    details.push(
      { label: uiText("Edit Face"), icon: Shapes, action: () => modal('editFace', bot.id) },
      { label: uiText("Edit Bot"), icon: Pencil, action: () => modal('edit', bot.id) },
      { label: uiText("Share"), icon: navigationIcons.share, action: () => modal('share', bot.id) },
      { label: uiText("Copy Bot handle"), icon: Copy, action: () => void copy('@' + bot.id) },
      { label: uiText("Chat history"), icon: navigationIcons.history, action: () => modal('sessions', bot.id) },
    )
    if(isOpenClaw(host)){
      if (canOpenAgent(host, 'system', 'agentFiles') && host?.clawCatalogs?.agentFiles)
        details.push({label:uiText("Agent settings and files"),leading:<navigationIcons.advanced className="setting-mark" size={18}/>,action:()=>openAgent('system','agentFiles',bot.id)})
      if (workRoute(host, 'jobs'))
        details.push({ label: uiText("Scheduled jobs"), icon: navigationIcons.jobs, action: () => openWork('jobs', bot.id) })
    }
    if (!bot.hidden && !host?.readOnly) {
      const main = localMainBot(get()) === bot.id
      organize.push({
        label: main ? uiText("Main Bot") : uiText("Set as Main Bot"),
        icon: Star,
        checked: main,
        disabled: main,
        action: () => setMainBot(bot.id, host?.gatewayId),
      })
    }
    if (!bot.hidden) organize.push(chatModeMenu(bot, prefs))
  }
  const visibility: Action[] = []
  const editing = !host?.readOnly && get().status === 'online'
  organize.push(...moves, {
    label: uiText("Move to section"),
    icon: FolderInput,
    sub: sectionActions(bot),
  })
  visibility.push({
    label: bot.hidden ? uiText("Unhide") : uiText("Hide from Bots"),
    icon: bot.hidden ? ArchiveRestore : Archive,
    action: () => bot.hidden ? change({ hidden: false }) : void hideBot(bot),
  })
  visibility.push(...deleteBotAction(bot))
  if (!bot.members && !isOpenClaw(host)) organize.push({
    label: uiText("Add to Group Chat…"), icon: Users, disabled: !editing, action: () => modal('addToGroup', bot.id),
  })
  organize.push(...botFavorite(bot))
  if (!bot.members && !isOpenClaw(host)) organize.push({
    label: uiText("Duplicate Bot"), icon: CopyPlus, disabled: !editing, action: () => modal('duplicateBot', bot.id),
  })
  return menuGroups(details, [...botVoiceActions(bot), ...viewingMenu(bot)], botStatusActions(bot), organize, visibility)
}
function orderedPins(visible: Bot[], order: string[], claw: boolean) {
  const main = visible.find(b=>b.primary)?.id ?? (claw ? 'main' : 'default')
  // The main Bot leads until it is placed somewhere else.
  return pinnedTiles(visible, true, (b) => b.id, order.includes(main) ? order : [main, ...order])
}

const BotPortrait = memo(function BotPortrait({ bot, tile, unread, main }: { bot: Bot; tile?: boolean; unread: boolean; main: boolean }) {
  const [tick, refresh] = useState(0)
  const { running, pose, until, cardActive } = useHQ(
    useShallow((s) => {
      const thread = conversationFrame(s.threads[keyFor(bot.id)])
      return {
        running: !!thread?.running,
        pose: faceActivity(thread),
        until: thread?.faceResult?.until,
        cardActive: chatWorking(s.chatCards, thread, bot.session),
      }
    }),
  )
  useEffect(() => {
    if (!until || until <= Date.now()) return
    const timer = setTimeout(() => refresh((n) => n + 1), until - Date.now() + 1)
    return () => clearTimeout(timer)
  }, [until, tick])
  const working = running || cardActive
  const size = tile ? 60 : 40
  // Make room for the main star or live pin badge without changing the saved face.
  const badge = unread || working ? tile : main
  const portrait = badge && bot.head?.theme === 'hq'
    ? { ...bot, usesDefaultFace: false, head: { ...bot.head, accentDot: false } }
    : bot
  return (
    <span className="bot-portrait">
      {bot.members ? <GroupFace bot={bot} size={size} /> : <Face bot={portrait} working={working} pose={pose} size={size} />}
      {tile && working && unread && <span className="unread-dot" />}
      {(unread || working || main) && (
        <span aria-hidden="true" className={`badge ${working ? 'busy' : !unread ? 'main-star' : ''}`}>
          {!working && !unread ? '★' : ''}
        </span>
      )}
    </span>
  )
})

const BotRow = memo(function BotRow({
  bot,
  main,
  tile,
  menuOpen,
  open,
  onDropRow,
  dropKind,
  dropSection,
  dropSlot,
  moves,
}: {
  bot: Bot
  main: boolean
  tile?: boolean
  menuOpen?: boolean
  open: (at: MenuPoint, items: Action[], creation?: boolean, botId?: string) => void
  onDropRow: (
    e: DragEvent,
    bot: Bot,
    kind: 'pin' | 'section' | 'search',
    section?: string,
    slot?: number,
  ) => void
  dropKind: 'pin' | 'section' | 'search'
  dropSection?: string
  dropSlot?: number
  /** Moves this row can make in its block. */
  moves?: (bot: Bot) => Action[]
}) {
  const muted = useHQ((s) => isMuted(s.prefs, bot.id))
  const ownUnread = useHQ((s) => hasUnread(bot, s.prefs))
  const active = useHQ((s) => !s.noChat && s.active === bot.id)
  const draft = useHQ((s) => s.threads[keyFor(bot.id)]?.draft || '')
  const rowState = useHQ(
    useShallow((s) => {
      const t = threadMeta(s)[keyFor(bot.id)]
      return {
        activity: t?.activity || '',
        step: liveStep(t),
        sid: t?.sid,
        running: !!t?.running,
        approval: t?.prompts[0]?.type === 'approval' || !!t?.groupActions?.some((a) => a.kind === 'approval'),
        awaitingReply: !!(t?.prompts.length || t?.groupActions?.length),
        hasPrompts: !!t?.prompts.length,
        attached: attached(t),
        cardActive: chatWorking(s.chatCards, t, bot.session),
      }
    }),
  )
  const elsewhere = useLiveWaiting((s) => s.chats.some((c) => c.main && c.profile === bot.id)) && !rowState.attached
  const awaitingReply = rowState.awaitingReply || elsewhere
  const presence = usePresence(useShallow((s) => presenceOf(s, bot, rowState)))
  const sideUnread = useHQ((s) => s.sideUnread.has(bot.id) || unreadSideChats(threadMeta(s)).has(bot.id))
  const unread = ownUnread || sideUnread
  const swipe = useBotSwipe(() => modal('sessions', bot.id))
  const working = rowState.running || rowState.cardActive
  // HQ names its own Bots' providers with an id that means nothing to a person.
  const hq = useHQ((s) => isHQ(s.host))
  const fallback = bot.description || (hq ? '' : bot.provider) || 'No messages yet'
  const preview = previewLine(
    botPreview({ text: draft || bot.preview, draft: !!draft, role: fallback }),
  )
  const status = botStatus(
    {
      preview,
      approval: rowState.approval ? {} : undefined,
      awaitingReply,
      working: working ? 'thinking' : null,
      ...presence,
      // A draft keeps its line while the bot browses.
      browserLine: draft ? undefined : presence.browserLine,
    },
    'row',
  )
  const summary = status.key === 'working' ? rowState.step || rowState.activity || uiText(status.text)
    : status.key === 'idle' ? rowState.activity || status.text : uiText(status.text)
  const files = fileSpring({ profile: bot.id }, () => selectBot(bot.id))
  const more = (e: MouseEvent<HTMLElement>) => {
    e.preventDefault()
    e.stopPropagation()
    open(
      e.type === 'contextmenu' ? { x: e.clientX, y: e.clientY } : anchor(e, false, true),
      botActions(bot, moves?.(bot)),
      false,
      e.type === 'click' ? bot.id : undefined,
    )
  }
  return (
    <><div
      className={`bot-entry ${tile ? 'tile' : ''} ${active ? 'selected' : ''} ${unread ? 'unread' : ''}`}
      draggable
      onContextMenu={more}
      onDragStart={(e) => {
        e.dataTransfer.setData('application/x-hq-bot', bot.id)
        e.dataTransfer.effectAllowed = 'move'
      }}
      onDragOver={(e) => {
        if (e.dataTransfer.types.includes('application/x-hq-bot')) e.preventDefault()
        else files.onDragOver(e)
      }}
      onDragLeave={files.onDragLeave}
      onDrop={(e) => {
        files.onDrop(e)
        if (!e.defaultPrevented) onDropRow(e, bot, dropKind, dropSection, dropSlot)
      }}
    >
      <button
        className="bot-button"
        {...(!bot.hidden && !bot.members && swipe)}
        onKeyDown={keyboardContext}
        data-hidden={bot.hidden||undefined}
        data-profile={bot.id}
        aria-current={active ? 'page' : undefined}
        title={bot.name}
        onClick={() => {
          if (active && get().manage) requestCloseBotInfo()
          else if (active && get().sidebarOpen) navigate('chat')
          else void selectBot(bot.id)
        }}
      >
        <BotPortrait bot={bot} tile={tile} unread={unread} main={main} />
        <span className="bot-text">
          <span className="bot-name">
            {bot.name}
            {muted && <BellOff size={12} />}
          </span>{' '}
          {!tile && <small className={status.key === 'attention' ? 'problem' : rowState.hasPrompts || elsewhere ? 'attention' : ''}>{summary}</small>}
          {!tile && <BotTime at={bot.lastActive} />}
          {main && <span className="sr-only"> {uiText("Main Bot")}</span>}
          {unread && <span className="sr-only"> {uiText("Unread activity")}</span>}
        </span>
        {unread && !tile && <span className="unread-dot" />}
      </button>
      {!tile && (
        <Button
          icon={MoreHorizontal}
          plain
          label={uiText('Actions for %@').replace('%@', () => bot.name)}
          className="row-more"
          size={17}
          aria-haspopup="menu"
          aria-expanded={!!menuOpen}
          onClick={more}
        />
      )}
    </div>
    {!tile&&!bot.hidden&&!bot.members&&<BotChats bot={bot}/>}</>
  )
})
export function SidebarToggle({ narrow, expanded }: { narrow: boolean; expanded: boolean }) {
  const sessions = useHQ((s) => !!s.sessionPanel)
  const label = narrow
    ? expanded
      ? 'Close sidebar'
      : 'Show sidebar'
    : expanded
      ? 'Toggle compact sidebar'
      : 'Expand sidebar'
  return (
    <Button
      plain
      className="compact-toggle"
      icon={expanded ? PanelLeft : PanelLeftOpen}
      label={uiText(label)}
      title={uiText(!narrow && expanded ? 'Collapse sidebar' : label) + ' (' + keysHere('⌘B', get().host?.platform) + ')'}
      aria-controls={sessions ? 'session-list' : 'bot-list'}
      aria-keyshortcuts="Meta+B"
      aria-expanded={expanded}
      onClick={() => command('compact')}
    />
  )
}
export const Sidebar = memo(function Sidebar({ narrow }: { narrow: boolean }) {
  const presentation = useHQ((s) => !!s.gatewayTabs?.presentation)
  const roster = useHQ((s) => s.bots)
  // A deleted section leaves the list at once, before its last member's write lands.
  const deleting = useSectionDelete((s) => s.pending)
  const bots = useMemo(() => deleting.length
    ? roster.map((b) => deleting.includes(b.section) ? { ...b, section: unassigned } : b) : roster, [roster, deleting])
  // Show/Activity are temporary list filters, as on iPhone and iPad.
  const kind = useHQ((s) => s.botKind)
  const activity = useHQ((s) => s.botActivity)
  const setKind = (botKind: BotKind) => setRosterFilter({ botKind })
  const setActivity = (botActivity: BotActivity) => setRosterFilter({ botActivity })
  useBrowserFollow()
  const working = useHQ(useShallow(s => {
    const meta = threadMeta(s)
    return s.bots.filter(b => {
      const t = meta[keyFor(b.id)]
      return t?.running || chatWorking(s.chatCards, t, b.session)
    }).map(b => b.id)
  }))
  // All Gateways keeps its own filters; the line above the list shows the current mode's.
  const sections = useHQ((s) => s.allGatewaySections)
  const home = useHQ((s) => s.gatewayTabs?.id ?? '')
  const allList = useHQ((s) => s.allGatewayList)
  const shownKind = presentation ? (allList?.kind ?? 'all') : kind
  const shownActivity = presentation ? (allList?.activity ?? 'all') : activity
  const [now, clock] = useState(Date.now)
  useEffect(() => {
    if (shownActivity !== 'recent' && shownActivity !== 'older') return
    let timer: ReturnType<typeof setInterval> | undefined
    const sync = () => {
      if (timer !== undefined) {
        clearInterval(timer)
        timer = undefined
      }
      if (windowHidden()) return
      clock(Date.now())
      timer = setInterval(() => clock(Date.now()), 60_000)
    }
    onVisibilityChange(sync)
    sync()
    return () => {
      offVisibilityChange(sync)
      if (timer !== undefined) clearInterval(timer)
    }
  }, [shownActivity])
  const filtered = kind !== 'all' || activity !== 'all'
  const lineShown = shownKind !== 'all' || shownActivity !== 'all'
  const clearFilters = () => {
    if (presentation) changeAllGatewayList({ kind: 'all', activity: 'all' })
    else setRosterFilter({ botKind: 'all', botActivity: 'all' })
  }
  const status = useHQ((s) => s.status)
  const host = useHQ((s) => s.host)
  const claw = isOpenClaw(host)
  // OpenClaw makes a Bot on its own page. HQ and Hermes use New Bot here.
  const makesBots = !claw || isHQ(host)
  const readOnly = !!host?.readOnly
  const prefs = useHQ(
    useShallow((s) => ({
      compact: s.prefs.compact,
      botVisibility: s.prefs.botVisibility,
      showHiddenBots: s.prefs.showHiddenBots,
      flatBots: s.prefs.flatBots,
      pinnedLook: s.prefs.pinnedLook,
      botSort: s.prefs.botSort,
      chatsUnder: s.prefs.chatsUnder,
      main: localMainBot(s),
      sections: s.prefs.sections,
      collapsed: s.prefs.collapsed,
      pinned: s.prefs.pinned,
      rowOrder: s.prefs.rowOrder,
    })),
  )
  const unreadKey = useHQ((s) => {
    const side = unreadSideChats(threadMeta(s))
    return s.bots
      .filter((b) => !b.hidden && (hasUnread(b, s.prefs) || s.sideUnread.has(b.id) || side.has(b.id)))
      .map((b) => b.id)
      .join('\0')
  })
  const scroller = useRef<HTMLDivElement>(null)
  const [botQuery, findBot] = usePageQuery('bots')
  const term = searchWords(botQuery).join(' ')
  const openFirst = useFirstMatch(scroller, term, '.bot-button')
  const [unreadAbove, above] = useState<HTMLElement>(),
    [unreadBelow, below] = useState<HTMLElement>()
  useLayoutEffect(() => {
    const el = scroller.current!
    let frame = 0
    const measure = () => {
      frame = 0
      const unread = [...el.querySelectorAll<HTMLElement>('.bot-entry.unread')]
      if (!unread.length) {
        above((old) => (old ? undefined : old))
        below((old) => (old ? undefined : old))
        return
      }
      const bounds = el.getBoundingClientRect()
      const nextAbove = unread.findLast((x) => x.getBoundingClientRect().bottom < bounds.top + 14)
      const nextBelow = unread.find((x) => x.getBoundingClientRect().top > bounds.bottom - 16)
      above((old) => (old === nextAbove ? old : nextAbove))
      below((old) => (old === nextBelow ? old : nextBelow))
    }
    const schedule = () => {
      if (!frame) frame = requestAnimationFrame(measure)
    }
    const ro = new ResizeObserver(schedule)
    ro.observe(el)
    el.addEventListener('scroll', schedule, { passive: true })
    measure()
    return () => {
      cancelAnimationFrame(frame)
      ro.disconnect()
      el.removeEventListener('scroll', schedule)
    }
  }, [bots, unreadKey, term, prefs.botVisibility, prefs.showHiddenBots, prefs.flatBots, prefs.collapsed, prefs.pinned, prefs.rowOrder, prefs.botSort, prefs.pinnedLook, kind, activity, working])
  const jump = (item: HTMLElement) =>
    item.scrollIntoView({
      block: 'center',
      behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'instant' : 'smooth',
    })
  const [menu, showMenu] = useState<{ at: MenuPoint; items: Action[]; creation?: boolean; botId?: string }>()
  const open = useCallback(
    (at: MenuPoint, items: Action[], creation = false, botId?: string) =>
      showMenu((old) => (at.trigger && old?.at.trigger === at.trigger ? undefined : { at, items, creation, botId })),
    [],
  )
  const { main, pins, rows, hidden, groups } = useMemo(() => {
    const matches = (b: Bot) => matchesBotView(b, kind, activity, working.includes(b.id), now)
    const visible = bots.filter((b) => !b.hidden && matches(b))
    const main = prefs.main
    const pins = prefs.botVisibility === 'none' ? [] : orderedPins(visible, prefs.pinned, claw)
    const pinnedSet = new Set(pins)
    // Sorting or dragging the flat list should move Bots without reordering their sections.
    const members = visible.filter((b) => !pinnedSet.has(b))
    const rows = orderBotRows(members, botViewSort(prefs.botSort, prefs.rowOrder), prefs.rowOrder)
    const hidden = orderBotRows(bots.filter((b) => b.hidden && matches(b)), botViewSort(prefs.botSort, prefs.rowOrder), prefs.rowOrder)
    const groups =
      prefs.botVisibility && prefs.botVisibility !== 'all'
        ? []
        : prefs.flatBots
          ? ['All Bots']
          : [...new Set([...prefs.sections, ...members.map((b) => b.section)])]
              .filter(section => !filtered || rows.some(b => b.section === section))
    if (hidden.length && prefs.showHiddenBots !== false && (!prefs.botVisibility || prefs.botVisibility === 'all'))
      groups.push('Hidden Bots')
    return { main, pins, rows, hidden, groups }
  }, [bots, claw, prefs.main, prefs.botVisibility, prefs.pinned, prefs.botSort, prefs.rowOrder, prefs.flatBots, prefs.sections, prefs.showHiddenBots, kind, activity, working, now])
  // Without sections of their own, “Unassigned” tells an OpenClaw owner nothing.
  const onlyLoose = claw && groups.every((name) => name === unassigned || name === 'Hidden Bots')
  const linkedSections = new Map(prefs.flatBots || kind === 'groups' ? [] : groups.filter(name => name !== 'Hidden Bots')
    .map(name => [name, rows.filter(b => b.section === name).length] as const))
  const linked = useLinkedBotRows(pins.length, linkedSections)
  const linkedBots = useHQ(s => s.linkedBots)
  const tiles = prefs.pinnedLook !== 'rows'
  const [pinsFolded, foldPins] = useState(false)
  const [moved, announce] = useState('')
  // A search looks through hidden Bots too. They keep working, so their name still finds them.
  const found = term ? bots.filter(b => matchesBotView(b, kind, activity, working.includes(b.id), now) &&
    matchesBotSearch(b, term, '', ...(b.members ?? []).map(id => bots.find(m => m.id === id)?.name)))
    .sort((a, b) => Number(b.pinned) - Number(a.pinned) || botSortTime(b) - botSortTime(a)) : []
  const empty = prefs.botVisibility && prefs.botVisibility !== 'all' ? undefined : rosterEmpty({
    bots, kind, activity,
    others: kind === 'groups' ? 0 : (linkedBots ?? []).flatMap(source => source.bots).length,
    hiddenOpen: prefs.showHiddenBots !== false && !prefs.collapsed.includes('Hidden Bots'),
  })
  const rearrange = (section: string, by: number) => {
    const next = groups.filter((g) => g !== 'Hidden Bots'),
      i = next.indexOf(section)
    next.splice(i, 1)
    next.splice(Math.max(0, i + by), 0, section)
    // Reorder only visible slots; a filter must not delete an empty or unshown user section.
    const visible = new Set(next)
    const saved = [...new Set([...prefs.sections, ...next])]
    let position = 0
    pref({ sections: saved.map(id => visible.has(id) ? next[position++] : id) })
  }
  function drop(e: DragEvent, target?: Bot, section?: string, pin = false) {
    const id = e.dataTransfer.getData('application/x-hq-bot')
    const b = bots.find((x) => x.id === id)
    const onPin = !!target?.pinned && !target.hidden
    if (!b || target?.id === id || (!b.members&&(section||target?.section)==='Group chats'&&!onPin)) return
    e.stopPropagation()
    e.preventDefault()
    const toPins = onPin || pin
    if (b.pinned && !b.hidden && !toPins) {
      // It stays among the pins, as on the iPhone. The section is where unpinning puts it.
      const home = section || target?.section
      if (home && home !== b.section && !prefs.flatBots && !target?.hidden) void editBot(id, { section: home }).catch(toast)
      return
    }
    const order = (toPins
      ? orderedPins(bots.filter(b => !b.hidden), prefs.pinned, claw)
      : orderBotRows(bots.filter(b => !b.hidden && !b.pinned), botViewSort(prefs.botSort, prefs.rowOrder), prefs.rowOrder)
    ).map((x) => x.id).filter((x) => x !== id)
    const to = target ? order.indexOf(target.id) : order.length
    order.splice(Math.max(0, to), 0, id)
    const patch = {
      pinned: !!toPins,
      hidden: false,
      section: toPins || prefs.flatBots ? b.section : section || target?.section || b.section,
    }
    const commit = () => pref(toPins ? { pinned: order }
      : { rowOrder: nextPinOrder(prefs.rowOrder, order, order, Infinity), botSort:'manual' })
    if (b.section === patch.section && b.pinned === patch.pinned && !b.hidden) commit()
    else void editBot(id, patch).then(commit).catch(toast)
  }
  /** Earlier/Later among the faces, Up/Down among rows, for the keyboard and VoiceOver. */
  function moves(bot: Bot): Action[] {
    const isPin = pins.includes(bot)
    const shown = (isPin ? pins : bot.hidden ? hidden : prefs.flatBots ? rows : rows.filter(b => b.section === bot.section)).map(b => b.id)
    const faces = isPin && tiles && linked.pins.findIndex(entry => typeof entry === 'number' && pins[entry] === bot) < maxTiles
    const move = (by: -1 | 1) => {
      const next = movedBlock(shown, bot.id, by)
      if (!next) return
      if (isPin) pref({ pinned: nextPinOrder(prefs.pinned, shown, next) })
      else {
        const all = orderBotRows(bots.filter(b => b.hidden || !b.pinned), botViewSort(prefs.botSort, prefs.rowOrder), prefs.rowOrder)
        pref({ rowOrder: movedRows(prefs.rowOrder, all.map(b => b.id), shown, next), botSort: 'manual' })
      }
      announce(uiText('%@, %n of %c').replace('%n', String(next.indexOf(bot.id) + 1)).replace('%c', String(next.length)).replace('%@', () => bot.name))
      // The row can change place or turn from a face into a row. Keep the keyboard on it.
      requestAnimationFrame(() => document.querySelector<HTMLElement>(`#bot-list .bot-button[data-profile="${CSS.escape(bot.id)}"]`)?.focus())
    }
    return [
      ...(movedBlock(shown, bot.id, -1) ? [{ label: faces ? uiText("Move earlier") : uiText("Move up"), icon: faces ? ArrowLeft : ArrowUp, action: () => move(-1) }] : []),
      ...(movedBlock(shown, bot.id, 1) ? [{ label: faces ? uiText("Move later") : uiText("Move down"), icon: faces ? ArrowRight : ArrowDown, action: () => move(1) }] : []),
    ]
  }
  const rowHandlers = useRef({ drop, linked, moves })
  rowHandlers.current = { drop, linked, moves }
  const onDropRow = useCallback(
    (
      e: DragEvent,
      target: Bot,
      kind: 'pin' | 'section' | 'search',
      section?: string,
      slot?: number,
    ) => {
      const { linked: curLinked, drop: curDrop } = rowHandlers.current
      if (kind === 'pin') curLinked.drop(e, true, slot)
      else if (kind === 'section' && section !== undefined) curLinked.dropInSection(e, section, slot)
      if (!e.defaultPrevented) curDrop(e, target)
    },
    [],
  )
  const getMoves = useCallback((bot: Bot) => rowHandlers.current.moves(bot), [])
  const pinned = (from: number, to: number, tile: boolean) => linked.pins.slice(from, to).map((entry, i) => {
    if (typeof entry === 'function') return entry(tile)
    const b = pins[entry]
    return <BotRow key={b.id} bot={b} main={main === b.id} tile={tile} menuOpen={menu?.botId === b.id} open={open} moves={getMoves}
      onDropRow={onDropRow} dropKind="pin" dropSlot={from + i} />
  })
  const dropPin = (e: DragEvent) => {
    linked.drop(e, true)
    if (!e.defaultPrevented) drop(e, undefined, undefined, true)
  }
  const newMenu: Action[] = [
    ...(makesBots ? [{ label: uiText("New Bot"), icon: Shapes, hint: '⌥ ⇧ ⌘ N', disabled: readOnly, action: () => modal('new') }] :
      canOpenAgent(host, 'system', 'agentManager') ? [{label:uiText("Manage agents"),icon:Shapes,action:()=>openAgent('system','agentManager')}] : []),
    ...(isHQ(host) ? [{ label: uiText('Import from Hermes'), icon: FolderInput, disabled: readOnly, action: () => modal('importHermes') }] : []),
    { label: uiText("Add Bots from gateways"), icon: Server, action: showLinkedBots },
    {
      label: main ? 'Chat with ' + bots.find(b => b.id === main)?.name : uiText("Chat with…"),
      icon: Star,
      action: () => {
        const current = localMainBot(get())
        if (get().recording) return toast(uiText("Finish recording before switching chats."))
        if (main && main === current) void selectBot(main)
        else modal('newBotChatWith')
      },
    },
    { label: uiText("New chat"), icon: SquarePen, hint: '⌥ ⌘ N', disabled: readOnly, action: newChat },
    ...(!claw ? [{ label: uiText("New group chat"), icon: Users, action: () => modal('group') }] : []),
    {
      label: uiText("New section"),
      icon: FolderPlus,
      action: () => {
        set({ sectionName: undefined })
        modal('section')
      },
    },
  ]
  const listPrefs = useHQ((s) => s.allGatewayList) ?? allGatewayListPrefs()
  // Chats show under rows only, so choosing them switches pins to rows.
  const changeShared = (patch: Partial<BotViewChoices>) => {
    if (patch.pinnedLook) pref({ pinnedLook: patch.pinnedLook })
    if (patch.chatsUnder) pref({ chatsUnder: patch.chatsUnder, pinnedLook: 'rows' })
  }
  const viewItems = botViewMenu(
    {
      pinnedLook: prefs.pinnedLook,
      chatsUnder: prefs.chatsUnder,
      kind,
      activity,
      sort: botViewSort(prefs.botSort, prefs.rowOrder),
      flat: !!prefs.flatBots,
      visibility: prefs.botVisibility ?? 'all',
      showHidden: prefs.showHiddenBots !== false,
    },
    (patch) => {
      changeShared(patch)
      if (patch.kind) setKind(patch.kind)
      if (patch.activity) setActivity(patch.activity)
      if (patch.sort)
        pref({
          botSort: patch.sort,
          ...(patch.sort === 'manual' && !prefs.rowOrder.length
            ? {
                rowOrder: orderBotRows(bots, botViewSort(prefs.botSort, prefs.rowOrder), prefs.rowOrder).map(
                  (b) => b.id,
                ),
              }
            : {}),
        })
      if (patch.flat !== undefined) pref({ flatBots: patch.flat })
      if (patch.visibility) pref({ botVisibility: patch.visibility })
      if (patch.showHidden !== undefined) pref({ showHiddenBots: patch.showHidden })
    },
  )
  const allViewItems: Action[] = [
    ...botViewMenu(
      {
        pinnedLook: prefs.pinnedLook,
        chatsUnder: prefs.chatsUnder,
        kind: listPrefs.kind,
        activity: listPrefs.activity,
        sort: listPrefs.sort,
        flat: listPrefs.flat,
        visibility: listPrefs.visibility,
        showHidden: listPrefs.hidden,
      },
      (patch) => {
        changeShared(patch)
        const { pinnedLook: _look, chatsUnder: _chats, showHidden, ...own } = patch
        changeAllGatewayList({ ...own, ...(showHidden !== undefined ? { hidden: showHidden } : {}) })
      },
    ),
    { label: uiText('Refresh Bots'), icon: RefreshCw, divider: true, action: retryAllGateways },
  ]
  // In All Gateways, creating acts on this window's own gateway, and says so.
  const own = sections?.find((source) => source.id === home)?.name ?? host?.gatewayName ?? uiText(thisComputer(host?.platform))
  const allNewMenu: Action[] = newMenu
    .filter((item) => item.action !== showLinkedBots)
    .map((item) =>
      item.action === newChat
        ? item
        : {
            ...item,
            label: item.label + ' · ' + own,
            action: () => {
              // The new item must not open behind another gateway's chat.
              set({ allGatewayTarget: undefined })
              item.action?.()
            },
          },
    )
  const arrange = presentation ? menuGroups(allNewMenu, allViewItems) : menuGroups(newMenu, viewItems)
  const enter = (e: DragEvent) => {
    if (e.dataTransfer.types.includes('application/x-hq-bot')) e.preventDefault()
  }
  return (
    <aside className="sidebar" id="bot-list" aria-label={uiText("Bots")}>
      <div className="side-top window-drag">
        <PageHeading title={uiText("Bots")} />
        {!narrow && !prefs.compact && <Button plain icon={Search} label={uiText("Search")} onClick={() => modal('search')} />}
        {presentation ? <>
          <Button plain icon={ListFilter} size={16} label={uiText('Filter and sort Bots')}
            aria-haspopup="menu" aria-expanded={!!menu}
            onClick={e => open(anchor(e, false, true), allViewItems)} />
          <Button plain icon={SquarePen} label={uiText('New chat')} onClick={newChat} />
        </> : <>
        <Button plain icon={ListFilter} size={16} label={uiText("Filter and sort Bots")}
          aria-haspopup="menu" aria-expanded={!!menu && menu.at.trigger?.getAttribute("aria-label") === "Filter and sort Bots"}
          onClick={e => open(anchor(e, false, true), viewItems)} />
        <Button
          plain
          icon={Plus}
          label={makesBots ? uiText("New Bot") : uiText("New chat")}
          size={21}
          disabled={readOnly}
          onClick={makesBots ? () => modal('new') : newChat}
          onKeyDown={e=>{
            if(e.key==='ContextMenu'||e.shiftKey&&e.key==='F10'){
              e.preventDefault()
              const r=e.currentTarget.getBoundingClientRect()
              open({x:r.left,y:r.bottom},arrange)
            }
          }}
          onContextMenu={(e) => {
            e.preventDefault()
            open(anchor(e), arrange)
          }}
        />
        <Button plain icon={ChevronDown} size={15} label={claw ? uiText("Create chat or section") : uiText("Create chat or group")} aria-haspopup="menu"
          aria-expanded={!!menu?.creation}
          onClick={e => open(anchor(e, false, true), newMenu, true)} />
        </>}
      </div>
      <PageActionField page="bots" query={botQuery} search={findBot} first={openFirst} />
      {lineShown && <div className="bot-filters">
        <span>{[shownKind !== 'all' && botKinds.find(([id]) => id === shownKind)?.[1],
          shownActivity !== 'all' && botActivities.find(([id]) => id === shownActivity)?.[1]].filter(Boolean).join(' · ')}</span>
        <button onClick={clearFilters} aria-label={uiText("Clear Bot filters")}>{uiText("Clear")}</button>
      </div>}
      {unreadAbove && (
        <button
          className="unread-jump above"
          aria-label={uiText("More unreads above")}
          onClick={() => jump(unreadAbove)}
        >
          <ArrowUp size={14} />
          <span>{uiText("More unreads")}</span>
        </button>
      )}
      <div
        className="side-scroll"
        ref={scroller}
        onDragOver={linked.dragOver}
        onDrop={e => linked.drop(e, false)}
        onContextMenu={(e) => {
          if (!e.defaultPrevented && !(e.target as HTMLElement).closest('button,.bot-entry,.group-title')) {
            e.preventDefault()
            open({ x: e.clientX, y: e.clientY }, arrange)
          }
        }}
      >
        <RosterNotice />
        {presentation ? <AllGatewayBots now={now} /> : term ? <>
          {found.map(b => <BotRow key={b.id} bot={b} main={main === b.id} menuOpen={menu?.botId === b.id} open={open} onDropRow={onDropRow} dropKind="search" />)}
          {!found.length && <p className="bot-filter-empty" role="status">
            {uiText("No bot matches “%@”.").replace('%@', () => botQuery.trim())}
          </p>}
        </> : <>
        <GuideInvitation />
        {empty && <EmptyRoster kind={empty} />}
        {filtered && !empty && !pins.length && !rows.length && !hidden.length && <p className="bot-filter-empty">{uiText("No Bots match these filters.")}</p>}
        {filtered && <small className="bot-filter-scope">{uiText("Filters apply to this gateway. Linked Bots keep their own order.")}</small>}
        {prefs.botVisibility&&prefs.botVisibility!=='all'&&!linked.pins.length&&
          <button className="secondary" onClick={()=>pref({botVisibility:'all'})}>{uiText("Show all Bots")}</button>}
        <div className={prefs.pinnedLook==='rows'?'pin-rows':'pin-grid'} onDragOver={enter}
          onDrop={dropPin}>
          {pinned(0, tiles ? maxTiles : Infinity, tiles)}
        </div>
        {linked.pins.length > maxTiles && tiles &&
          <section className="bot-group pin-rows" aria-label={uiText('Pinned')} onDragOver={enter} onDrop={dropPin}>
            <div className="group-title">
              <button aria-expanded={!pinsFolded} onClick={() => foldPins(!pinsFolded)}>
                {uiText('Pinned')}
                {pinsFolded ? <ChevronRight size={13} /> : <ChevronDown size={13} className="on-hover" />}
              </button>
            </div>
            {!pinsFolded && pinned(maxTiles, Infinity, false)}
          </section>}
        {groups.map((section, index) => {
          const isHidden = section === 'Hidden Bots',
            collapsed = (isHidden||!prefs.flatBots) && prefs.collapsed.includes(section)
          const members = isHidden ? hidden : prefs.flatBots ? rows : rows.filter((b) => b.section === section)
          if (isHidden && !members.length) return null
          const actions = sectionHeadingActions({
            section,
            index,
            count: groups.filter((g) => g !== 'Hidden Bots').length,
            members,
            claw,
            move: (by) => rearrange(section, by),
          })
          return (
            <section
              key={section}
              className="bot-group"
              onDragOver={enter}
              onDrop={(e) => {
                if (isHidden) return
                linked.dropInSection(e, section)
                if (!e.defaultPrevented) drop(e, undefined, section)
              }}
            >
              {(!prefs.flatBots||isHidden)&&<div
                className="group-title"
                onContextMenu={(e) => {
                  e.preventDefault()
                  if (!isHidden) open({ x: e.clientX, y: e.clientY }, actions)
                }}
              >
                <button
                  aria-expanded={!collapsed}
                  onKeyDown={isHidden?undefined:keyboardContext}
                  onClick={() => pref({ collapsed: toggle(prefs.collapsed, section) })}
                >
                  {onlyLoose && section === unassigned ? uiText(pins.length ? 'Other Bots' : 'All Bots') : section}
                  {isHidden ? ' ' + members.length : ''}
                  {collapsed ? <ChevronRight size={13} /> : <ChevronDown size={13} className="on-hover" />}
                </button>
                {!isHidden && (
                  <Button
                    plain
                    icon={MoreHorizontal}
                    label={uiText('%@ section actions').replace('%@', () => section)}
                    aria-haspopup="menu"
                    className="on-hover"
                    onClick={(e) => open(anchor(e), actions)}
                  />
                )}
              </div>}
              {!collapsed && (linkedSections.has(section) ? linked.section(section) : members.map((_, i) => i)).map((entry, slot) => {
                if (typeof entry === 'function') return entry()
                const b = members[entry]
                return <BotRow key={b.id} bot={b} main={main === b.id} moves={getMoves} menuOpen={menu?.botId === b.id} open={open} onDropRow={onDropRow} dropKind="section" dropSection={section} dropSlot={slot} />
              })}
            </section>
          )
        })}
        {linked.group}
        {status === 'online' && !rows.length && !empty && (makesBots || canOpenAgent(host, 'system', 'agentManager')) && (
          <button className="side-create" onClick={() => makesBots ? modal('new') : openAgent('system', 'agentManager')}>
            <Plus size={16} />
            {uiText("New Bot")}
          </button>
        )}
        </>}
      </div>
      <div className="side-footer">
        {unreadBelow && (
          <button
            className="unread-jump below"
            aria-label={uiText("More unreads below")}
            onClick={() => jump(unreadBelow)}
          >
            <ArrowDown size={14} />
            <span>{uiText("More unreads")}</span>
          </button>
        )}
        <BotFooter />
      </div>
      <p className="sr-only" aria-live="polite">{moved}</p>
      {menu && <Menu {...menu} close={() => showMenu(undefined)} />}
      {linked.confirmation}
    </aside>
  )
})

function chatActivity(bots: Bot[], threads: Record<string, Thread>, cards: import('../shared/kanbanCards').CardIndex, now: number) {
  const visible = new Map(bots.filter((bot) => !bot.hidden).map((bot) => [bot.id, bot]))
  const working = new Set<string>()
  const requests = []
  let deadline = Infinity
  for (const [key, t] of Object.entries(threads)) {
    const bot = visible.get(t.profile)
    if (!bot || t.error || t.promptDisconnected || t.readonly) continue
    // Match the first request that the composer can actually show.
    const q = t.prompts[0]
    const group = t.groupActions?.some((a) => a.kind === 'approval')
    if (!group && !q) {
      if (t.running || t.submitting || chatWorking(cards, t)) working.add(t.profile)
      continue
    }
    if (!t.sid || (q?.expiresAt && q.expiresAt <= now)) continue
    if (q?.expiresAt) deadline = Math.min(deadline, q.expiresAt)
    const approval = group || q.type === 'approval'
    const title = key === keyFor(t.profile) ? 'Main chat' : t.title || 'Side chat'
    requests.push({ bot, sid: t.sid, title, approval })
  }
  return { requests, working: working.size, deadline }
}

function BotFooter() {
  const host = useHQ((s) => s.host)
  const status = useHQ((s) => s.status)
  const bots = useHQ((s) => s.bots)
  const threads = useHQ(threadMeta)
  const [tick, refresh] = useState(0)
  const cards = useHQ((s) => s.chatCards)
  const { requests, working, deadline } = useMemo(
    () => chatActivity(bots, threads, cards, Date.now()),
    [bots, threads, cards, tick],
  )
  useEffect(() => {
    if (!Number.isFinite(deadline)) return
    const timer = setTimeout(() => refresh((n) => n + 1), Math.min(2_000_000_000, deadline - Date.now() + 1))
    return () => clearTimeout(timer)
  }, [deadline, tick])
  const presentation = useHQ((s) => !!s.gatewayTabs?.presentation)
  const sections = useHQ((s) => s.allGatewaySections)
  const gateway = presentation
    ? uiText('All Gateways')
    : host?.gatewayName || uiText(thisComputer(host?.platform))
  const switches = macOrWindows(host?.platform)
  const Icon = status === 'offline' ? CloudOff : isRemote(host) ? Server : Laptop
  const summary =
    presentation
      ? uiText('%@ of %@ online')
          .replace('%@', String(sections?.filter((s) => s.state === 'online').length ?? 0))
          .replace('%@', String(sections?.length ?? 0))
      : status === 'offline'
      ? 'Offline'
      : status === 'connecting'
        ? 'Connecting…'
        : working
          ? working + ' working'
          : uiText('Connected')
  const [menu, show] = useState<{ at: MenuPoint; trigger: HTMLElement; requests?: string }>()
  const close = () => {
    show(undefined)
    menu?.trigger.focus({ preventScroll: true })
  }
  // A settled request must never leave a menu targeting the previous chat.
  const signature = JSON.stringify(requests.map(({ bot, sid }) => [bot.id, sid]))
  useLayoutEffect(() => {
    if (menu?.requests && (menu.requests !== signature || status !== 'online')) close()
  }, [signature, status, menu])
  const account: Action[] = [
    { label: uiText("Profile"), icon: UserIcon, action: () => modal('profile') },
    { label: uiText("Gateways"), icon: navigationIcons.gateway, action: () => set({ gatewayOpen: true }) },
    ...(!isOpenClaw(host) || isHQ(host) ? [{ label: uiText("Connect apps"), icon: navigationIcons.apps, action: () => modal('apps') }] : []),
    { label: uiText("Settings"), leading: <navigationIcons.settings className="setting-mark" size={18} />, hint: keysHere('⌘ ,', host?.platform), action: () => settings(), divider: true },
    ...(canOpenAgent(host, 'settings')
      ? [{ label: uiText("Advanced Bot settings"), leading: <navigationIcons.advanced className="setting-mark" size={18} />, action: () => openAgent() }]
      : []),
    {
      label: uiText("Keyboard shortcuts"),
      icon: Keyboard,
      hint: keysHere('⌘ /', host?.platform),
      divider: true,
      action: () => modal('shortcuts'),
    },
    { label: uiText("About HQ Bot"), leading: <navigationIcons.about className="setting-mark" size={18} />, action: () => settings('About HQ Bot') },
  ]
  const accountMenu = {
    'aria-haspopup': 'menu' as const,
    'aria-expanded': !!menu && !menu.requests,
    onClick: (e: MouseEvent<HTMLButtonElement>) =>
      show(menu && !menu.requests ? undefined : { at: anchor(e, true, switches), trigger: e.currentTarget }),
  }
  const connection = <small className={status === 'offline' ? 'sr-only' : undefined}>{summary}</small>
  const first = requests[0]
  const multiple = requests.length > 1
  const faces = [...new Set(requests.map((r) => r.bot))].slice(0, 3)
  return (
    <>
      {status === 'online' && first && (
        <button
          className="waiting-chats"
          aria-haspopup={multiple ? 'menu' : undefined}
          aria-expanded={multiple ? !!menu?.requests : undefined}
          onClick={(e) => {
            if (!multiple) void selectBot(first.bot.id, first.sid)
            else show(menu?.requests ? undefined : { at: anchor(e, true), trigger: e.currentTarget, requests: signature })
          }}
        >
          <span className="waiting-faces" aria-hidden="true">
            {faces.map((bot) => (
              <GroupFace key={bot.id} bot={bot} size={24} />
            ))}
          </span>
          {multiple ? (
            uiText('%@ chats need you').replace('%@', String(requests.length))
          ) : (
            <span className="waiting-label">
              <span className="ellipsis">{first.bot.name}</span>
              {uiText(first.approval ? '%@ needs approval' : '%@ needs a reply').replace('%@', '')}
            </span>
          )}
          <ChevronRight size={16} />
        </button>
      )}
      <div className="gateway-row">
        {switches ? (
          <GatewaySwitcher className="gateway-menu" title={gateway + ' · ' + summary} above>
            <span className="sr-only">{uiText("Switch gateway,")} </span>
            <span className="gateway-dot" data-status={status} aria-hidden="true" />
            <span className="ellipsis">{gateway}</span>
            <ChevronsUpDown size={14} />
            {connection}
          </GatewaySwitcher>
        ) : (
          <button className="gateway-menu" title={gateway + ' · ' + summary} {...accountMenu}>
            <Icon size={17} />
            <span className="ellipsis">{gateway}</span>
            <ChevronDown size={14} />
            {connection}
            <span className="sr-only">{uiText("Account menu")}</span>
          </button>
        )}
        {status === 'offline' && (
          <button className="gateway-retry" onClick={() => void loadRoster('retry')}>
            {uiText("Reconnect")}
          </button>
        )}
        {switches && <Button plain icon={CircleUserRound} label={uiText("Account menu")} {...accountMenu} />}
      </div>
      {menu && (
        <Menu
          at={menu.at}
          trigger={menu.trigger}
          close={close}
          items={
            menu.requests
              ? requests.map(({ bot, sid, title, approval }) => ({
                  label: bot.name + ' · ' + title,
                  leading: <GroupFace bot={bot} size={26} />,
                  detail: approval ? 'Waiting for approval' : 'Waiting for a reply',
                  action: () => void selectBot(bot.id, sid),
                }))
              : account
          }
        />
      )}
    </>
  )
}
