import { thisComputer } from '../shared/computer'
import { Fragment, useEffect, useRef, useState, type MouseEvent } from 'react'
import { errorText, keyFor } from '../shared/identity'
import { uiText } from '../shared/localization'
import { ArchiveRestore, CheckCheck, ChevronDown, ChevronRight, MoreHorizontal } from 'lucide-react'
import { allGatewayListPrefs, allGatewaysRetry, changeAllGatewayList, openAllGatewayBot, reattachAllGatewayChat, retryAllGateways } from '../allGateways'
import { allGatewayGroups, pinRanks, sharedPins } from '../shared/allGatewayList'
import { allGatewayBotPreview } from '../shared/chatPreview'
import type { BotCommand, BrowseResult, BrowseSection } from '../shared/gateways'
import { placement, underBot } from '../shared/chatPlacement'
import { windowHidden, onVisibilityChange, offVisibilityChange } from '../windowVisibility'
import { BotChatRows, BotChats } from './BotChats'
import { localMainBot } from '../shared/mainBot'
import type { Bot } from '../shared/types'
import { botActions, moveSection, sectionHeadingActions } from './Sidebar'
import { peerBotMenus } from './peerBotMenus'
import { isOpenClaw } from '../shared/availability'
import { chatWorking } from '../shared/kanbanCards'
import { anchor, Button, keyboardContext, Menu, type Action, type MenuPoint } from './ui'
import { matchesBotView, orderBotRows } from '../shared/botView'
import { get, pref, set, toast, useHQ } from '../store'
import { LinkedFace } from './LinkedBots'
import { Face } from './Face'
import { MainChat } from './LinkedChat'
import './allGateways.css'

type Source = BrowseSection
type Row = BrowseSection['bots'][number]

type Batch = NonNullable<BrowseResult['children']>
// No timer: one read per gateway, again only when its directory reports a
// change or this window is used again, which is when a new pin appears. Nothing is kept once a gateway disconnects or leaves the screen.
function useChildren(view: string | undefined, sources: BrowseSection[]) {
  const [visible, wake] = useState(0)
  const [results, update] = useState(() => new Map<string, Batch>())
  const asked = useRef(new Map<string, string>())
  const failed = useRef(new Set<string>())
  const keys = sources.map(source => [source.id, JSON.stringify([view, source.bots.map(b =>
    [b.profile, b.unread, b.working, b.attention, b.lastActive, b.under, b.unreadChats])])] as const)
  useEffect(() => {
    const changed = () => { if (!windowHidden()) wake(n => n + 1) }
    // Window focus, Refresh Bots and Retry ask again for failed reads only.
    const retry = () => {
      if (!failed.current.size) return
      for (const id of failed.current) asked.current.delete(id)
      failed.current.clear()
      changed()
    }
    const used = () => { asked.current.clear(); changed() }
    onVisibilityChange(changed)
    window.addEventListener('focus', used)
    window.addEventListener(allGatewaysRetry, retry)
    return () => { offVisibilityChange(changed); window.removeEventListener('focus', used); window.removeEventListener(allGatewaysRetry, retry) }
  }, [])
  useEffect(() => {
    const wanted = new Set(keys.map(([id]) => id))
    for (const id of asked.current.keys()) if (!wanted.has(id)) asked.current.delete(id)
    update(previous => [...previous.keys()].every(id => wanted.has(id)) ? previous
      : new Map([...previous].filter(([id]) => wanted.has(id))))
    if (!view || windowHidden()) return
    for (const [id, key] of keys) {
      if (asked.current.get(id) === key) continue
      asked.current.set(id, key)
      const apply = (batch?: Batch) => {
        if (asked.current.get(id) !== key) return
        if (batch) failed.current.delete(id)
        else failed.current.add(id)
        update(previous => {
          const next = new Map(previous)
          if (batch) next.set(id, batch)
          else next.delete(id)
          return next
        })
      }
      void window.hq.call('gatewayBrowse', {action:'children', view, id}).then(result => apply(result.children), () => apply())
    }
  }, [JSON.stringify(keys), visible])
  return new Map([...results].filter(([id]) => keys.some(([wanted]) => wanted === id)))
}

export function AllGatewayBots({now}: {now: number}) {
  const listPrefs=useHQ(s=>s.allGatewayList) ?? allGatewayListPrefs()
  const sections = useHQ(s => s.allGatewaySections)
  const view = useHQ(s => s.allGatewayView)
  const target = useHQ(s => s.allGatewayTarget)
  const home = useHQ(s => s.gatewayTabs?.id ?? '')
  const active = useHQ(s => s.active)
  const drafts = useHQ(s => s.allGatewayDrafts)
  const localBots = useHQ(s => s.bots)
  // Pins, the pinned look and this Mac's own menu all follow local settings.
  const prefs = useHQ(s => s.prefs)
  const host = useHQ(s => s.host)
  const locked = !!host?.readOnly
  const [waking, setWaking] = useState<string[]>([])
  async function wake(source: Source) {
    setWaking(ids => [...ids, source.id])
    try {
      if (await window.hq.call('gatewayWake', { id: source.id }) === false)
        toast(uiText('Couldn’t reach %@. Try again in a moment.').replace('%@', () => source.name))
    } catch (error) {
      toast(uiText(errorText(error)))
    } finally {
      setWaking(ids => ids.filter(id => id !== source.id))
      retryAllGateways()
    }
  }
  // Another gateway is asked for a fresh connection, which also says when it wants a new sign-in.
  async function reconnect(source: Source) {
    // Hermes on this Mac is started by its own window, so there is nothing to reconnect to.
    if (source.id === home || !source.id) return retryAllGateways()
    try {
      await window.hq.call('gatewayReconnect', { id: source.id })
    } catch (error) {
      toast(uiText(errorText(error)))
    } finally {
      retryAllGateways()
    }
  }
  useHQ(s => s.sideUnread)
  const localOrder=orderBotRows(localBots,'manual',prefs.rowOrder)
  const localPins=pinRanks(localBots,prefs.pinned)
  const localThreads = useHQ(s => s.threads)
  const [collapsed, collapse] = useState<string[]>(() => {
    try { return JSON.parse(localStorage.getItem('hq.allGatewayCollapsed') || '[]') } catch { return [] }
  })
  const [menu, show] = useState<{ key: string; at: MenuPoint }>()
  const [headingMenu, showHeading] = useState<{ at: MenuPoint; items: Action[] }>()
  const localCards = useHQ(s => s.chatCards)
  const buttons = useRef(new Map<string, HTMLButtonElement>())
  const main = localMainBot({ bots: localBots, host, prefs })
  const sources: BrowseSection[] = (sections ?? []).map(source => source.id !== home ? source : {
    ...source, bots: source.bots.map(bot => {
      const local = localBots.find(b => b.id === bot.profile)
      return local ? {...bot,working:!!localThreads[keyFor(local.id)]?.running || chatWorking(localCards,localThreads[keyFor(local.id)],local.session),section:local.section,lastActive:local.lastActive || local.createdAt || 0,pinned:local.pinned,
        order:localOrder.indexOf(local),pinOrder:localPins.get(local.id),main:main===local.id} : bot
    }),
  })
  const filtered = listPrefs.kind !== 'all' || listPrefs.activity !== 'all'
  // The single list's own test, on what a gateway publishes about each Bot.
  const matches = (source: BrowseSection, bot: Row) => {
    const local = source.id === home ? localBots.find(b => b.id === bot.profile) : undefined
    return matchesBotView(local ?? {members:bot.group ? [] : undefined,lastActive:bot.lastActive} as unknown as Bot,
      listPrefs.kind, listPrefs.activity, bot.working, now)
  }
  const visibility = listPrefs.visibility
  const visible = sources.map(source => ({...source, bots: source.bots.filter(bot => matches(source, bot as Row))}))
  const pins = visibility === 'none' ? [] : sharedPins(visible)
  const hiddenOf = (source: BrowseSection): Row[] => source.state !== 'online' || source.sleeping ? [] : source.id !== home ? source.hidden ?? []
    : localBots.filter(b => b.hidden).map(b => ({profile:b.id,name:b.name,row:'',unread:0,working:false,section:b.section,
      lastActive:b.lastActive || b.createdAt || 0,...(b.members ? {group:b.localRoom ? 'local' as const : 'room' as const} : {})}))
  const keyOf = (source: BrowseSection, bot: Row) => JSON.stringify([source.id, bot.profile])
  const tiles = prefs.pinnedLook !== 'rows'
  const modeOf = (bot: Row) => placement(bot.chats || prefs.chatsUnder)
  // Pinned chats show under every choice, so each gateway with a row on screen is read.
  const children = useChildren(view, sources.filter(source => source.id !== home && source.state === 'online' && !source.sleeping &&
    (visible.find(s => s.id === source.id)?.bots ?? []).some(bot => bot.pinned ? !tiles && visibility !== 'none' : visibility === 'all' && !collapsed.includes(source.id))))
  const found = menu && sources.filter(s => s.state === 'online').flatMap(source => [...source.bots, ...hiddenOf(source) as Source['bots']].map(bot => ({source, bot})))
    .find(({source, bot}) => keyOf(source, bot) === menu.key)
  // A menu never outlives its Bot or its gateway's connection.
  useEffect(() => { if (menu && !found) show(undefined) }, [menu, !!found])

  function actions(source: BrowseSection, bot: Row): Action[] {
    const local = source.id === home ? localBots.find(b => b.id === bot.profile) : undefined
    if (local) {
      // What opens here must not open behind another gateway's chat.
      const opens = new Set(['Bot Info', 'Group info', 'Edit group members', 'New chat', 'Chat history',
        'Agent settings and files', 'Scheduled jobs'].map(label => uiText(label)))
      return botActions(local).map(item => opens.has(item.label)
        ? { ...item, action: () => { set({allGatewayTarget:undefined}); item.action?.() } }
        : item)
    }
    // Another gateway's hidden Bot offers the one thing its row is good for.
    if (source.hidden?.some(b => b.row === bot.row)) return [{ label: uiText('Unhide'), icon: ArchiveRestore,
      action: () => run(source, bot, { kind: 'hide', hidden: false }) }]
    return peerBotMenus(source, bot, command => run(source, bot, command), <LinkedFace bot={bot} source={source.id} size={21}/>).actions
  }
  // Another gateway's choice goes to that gateway only, named by its offered row.
  function run(source: BrowseSection, bot: Row, command: BotCommand) {
    if (command.kind === 'newChat') return openAllGatewayBot(source,bot,undefined,undefined,undefined,true,'newChat')
    if (command.kind === 'history') return openAllGatewayBot(source,bot,undefined,undefined,undefined,false,'history')
    // The owner's window enforces its limit too, but its notice would be unseen.
    if (command.kind === 'pin' && command.pinned && source.bots.filter(b => b.pinned).length >= 6)
      return toast(uiText('Unpin a bot before adding another.'))
    if (!view) return
    void window.hq.call('gatewayBrowse',{action:'command',view,row:bot.row,command}).then(result => {
      // Chats show under rows only, so the window that asked switches too.
      if (command.kind === 'chats' && bot.pinned && command.mode) pref({pinnedLook:'rows'})
      const chat = get().allGatewayTarget?.target
      // Opening the owner's window ends its chat's offer here; ask again.
      if (result.opened && chat?.id === source.id) reattachAllGatewayChat(chat)
    }).catch(toast)
  }

  function entry(source: BrowseSection, bot: Row, pin?: 'tile' | 'row') {
    const id = keyOf(source, bot), title = bot.name + ' · ' + source.name
    const local = source.id === home ? localBots.find(b => b.id === bot.profile) : undefined
    const preview=drafts?.[JSON.stringify([source.id,bot.profile])]
    const draft = local ? localThreads[keyFor(bot.profile)]?.draft || '' : preview?.row===bot.row ? preview.text : ''
    const detail = draft ? uiText('Draft: %@').replace('%@',()=>draft) : bot.attention ? uiText('Needs you') : bot.working ? uiText('Working…') : (local ? allGatewayBotPreview(local, localThreads[keyFor(bot.profile)]?.rows) : bot.preview) || (source.harness === 'hq' ? uiText(host?.platform === 'darwin' ? 'On this Mac' : 'On this computer') : '@'+bot.profile)
    const selected = target ? target.target.id === source.id && target.target.profile === bot.profile : source.id === home && active === bot.profile
    const tile = pin === 'tile', unread = !!bot.unread
    const more = (e: MouseEvent<HTMLElement>) => {
      e.preventDefault()
      e.stopPropagation()
      // The row is not handed to the menu's placement: it opens at the pointer.
      show({ key: id, at: e.type === 'contextmenu' ? { x: e.clientX, y: e.clientY } : anchor(e, false, true) })
    }
    const face = local ? <Face bot={local} size={tile ? 60 : 40} thread={localThreads[keyFor(bot.profile)]}/> : <LinkedFace bot={bot} source={source.id} size={tile ? 60 : 40}/>
    const chats = tile ? null : local
      ? <BotChats bot={local} inactive={!!target} leave={() => set({allGatewayTarget:undefined})}/>
      : under(source, bot, title)
    return <Fragment key={id}><div className={'bot-entry'+(tile?' tile':'')+(selected?' selected':'')+(unread?' unread':'')} onContextMenu={more}>
      <button className="bot-button" aria-label={title} aria-current={selected ? 'true' : undefined} title={tile ? title : undefined}
        ref={el => { if (el) buttons.current.set(id, el); else buttons.current.delete(id) }} onKeyDown={keyboardContext}
        onClick={() => openAllGatewayBot(source,bot)}>
        {tile ? <>
          <span className="bot-portrait">{face}
            {bot.working && unread && <span className="unread-dot"/>}
            {(unread || bot.working || bot.main) && <span aria-hidden="true" className={`badge ${bot.working ? 'busy' : !unread ? 'main-star' : ''}`}>{!bot.working && !unread ? '★' : ''}</span>}
          </span>
          <span className="bot-text"><span className="bot-name">{bot.name}</span>
            <small className={'ellipsis'+(bot.attention?' attention':'')}>{source.name}</small>
            <span className="sr-only">{detail}{unread ? ' ' + uiText('Unread activity') : ''}</span></span>
        </> : <>
          {pin && bot.main && !unread && !bot.working
            ? <span className="bot-portrait">{face}<span aria-hidden="true" className="badge main-star">★</span></span> : face}
          <span className="all-gateway-copy"><strong className="ellipsis">{bot.name}</strong>
            <small className="ellipsis">{pin ? source.name + ' · ' + detail : detail}</small></span>
          {unread && <span className="all-gateway-unread" aria-label={uiText('%@ unread chats').replace('%@',String(bot.unread))}/>}
        </>}
      </button>
      {!tile && <Button icon={MoreHorizontal} plain size={17} className="row-more" label={uiText('Actions for %@').replace('%@',()=>title)}
        aria-haspopup="menu" aria-expanded={menu?.key === id} onClick={more}/>}
    </div>{chats}</Fragment>
  }
  // Another gateway's chats: the same list, from that gateway's own batch.
  function under(source: BrowseSection, bot: Row, title: string) {
    const batch = children.get(source.id)
    const listed = batch?.rows[bot.profile]
    if (!listed) return null
    const rows = listed.map(row => ({...row, unread: row.unread || !!bot.unreadChats?.includes(row.sid),
      attention: row.attention || row.sid === bot.attention}))
    const {shown, more} = underBot(rows, modeOf(bot), bot.under ?? [])
    const open = (sid: string) => openAllGatewayBot(source, bot, undefined, sid)
    return <BotChatRows label={title} shown={shown} more={more} partial={batch.partial}
      selected={sid => target?.target.id === source.id && target.target.profile === bot.profile && target.session === sid}
      open={open} history={() => openAllGatewayBot(source, bot, undefined, undefined, undefined, false, 'history')}/>
  }
  // A hidden Bot of this window opens as in the single list; another gateway's only offers Unhide.
  function hiddenEntry(source: BrowseSection, bot: Row) {
    const id = keyOf(source, bot), title = bot.name + ' · ' + source.name
    const local = source.id === home ? localBots.find(b => b.id === bot.profile) : undefined
    const more = (e: MouseEvent<HTMLElement>) => {
      e.preventDefault()
      e.stopPropagation()
      show({ key: id, at: e.type === 'contextmenu' ? { x: e.clientX, y: e.clientY } : anchor(e, false, true) })
    }
    return <div className="bot-entry" key={id} onContextMenu={more}>
      <button className="bot-button" data-hidden aria-label={title} onKeyDown={keyboardContext}
        ref={el => { if (el) buttons.current.set(id, el); else buttons.current.delete(id) }}
        onClick={local ? () => openAllGatewayBot(source,bot as Source['bots'][number]) : more}>
        {local ? <Face bot={local} size={40}/> : <LinkedFace bot={bot} size={40}/>}
        <span className="all-gateway-copy"><strong className="ellipsis">{bot.name}</strong><small className="ellipsis">{'@'+bot.profile}</small></span>
      </button>
      <Button icon={MoreHorizontal} plain size={17} className="row-more" label={uiText('Actions for %@').replace('%@',()=>title)}
        aria-haspopup="menu" aria-expanded={menu?.key === id} onClick={more}/>
    </div>
  }
  const fold = (key: string) => {
    const next = collapsed.includes(key) ? collapsed.filter(id => id !== key) : [...collapsed,key]
    collapse(next)
    try { localStorage.setItem('hq.allGatewayCollapsed',JSON.stringify(next)) } catch { /* Window-local fallback. */ }
  }
  // Section headings. This window's gateway has the ordinary menu; another
  // gateway's sections are edited in its own window, so only reading is offered.
  function heading(source: BrowseSection, name: string, bots: Row[], shown: string[]) {
    const own = source.id === home
    const label = name==='Unassigned'||name==='Bots' ? uiText(name) : name
    const key = 'section:'+JSON.stringify([source.id,name])
    const unread = bots.filter(b => b.unread || b.marked)
    const movable = name === 'Unassigned' ? [name] : shown.filter(section => section !== 'Unassigned')
    const actions = () => own ? sectionHeadingActions({ section: name, index: movable.indexOf(name), count: movable.length,
      members: localBots.filter(b => bots.some(row => row.profile === b.id)), claw: isOpenClaw(host),
      move: by => moveSection(movable, name, by) })
      : [{ label: uiText('Mark all as read'), icon: CheckCheck, disabled: !unread.length,
        action: () => run(source, unread[0] as Source['bots'][number], { kind: 'readAll', rows: unread.map(b => b.row) }) }]
    // Creating and renaming open dialogs over this window's own chat.
    const items = () => actions().map(item => ({ ...item, action: () => { if (own) set({allGatewayTarget:undefined}); item.action?.() } }))
    return <div className="group-title all-gateway-subheading" onContextMenu={e => {
      e.preventDefault()
      showHeading({ at: { x: e.clientX, y: e.clientY }, items: items() })
    }}>
      <button aria-expanded={!collapsed.includes(key)} onKeyDown={keyboardContext} onClick={() => fold(key)}>{label}
        {collapsed.includes(key) ? <ChevronRight size={13}/> : <ChevronDown size={13} className="on-hover"/>}
        {collapsed.includes(key) && unread.length > 0 && <span className="unread-dot" aria-label={uiText('Unread chats')}/>}
      </button>
      <Button plain icon={MoreHorizontal} label={uiText('%@ section actions').replace('%@',()=>label)} aria-haspopup="menu" className="on-hover"
        onClick={e => showHeading({ at: anchor(e), items: items() })}/>
    </div>
  }
  const nothing = !pins.length && visible.every(source => !source.bots.length && !hiddenOf(source).some(bot => matches(source, bot)))
  return <>{!sections && <div role="status" className="all-gateway-status">{uiText('Connecting…')}</div>}
    {sections && filtered && nothing && <p className="bot-filter-empty">{uiText('No Bots match these filters.')}</p>}
    {visibility !== 'all' && !pins.length && <button className="secondary" onClick={()=>changeAllGatewayList({visibility:'all'})}>{uiText('Show all Bots')}</button>}
    {pins.length > 0 && <section className="all-gateway-pins" aria-label={uiText('Pinned Bots')}>
      <div className={tiles ? 'pin-grid' : 'pin-rows'}>{pins.map(({source,bot}) => entry(source, bot as Row, tiles ? 'tile' : 'row'))}</div>
    </section>}
    {sources.map((source, index) => {
      // Pins only, or none: a gateway that needs attention still says so.
      if (visibility !== 'all' && source.state === 'online' && !source.sleeping) return null
      const folded = collapsed.includes(source.id)
      const listed = visible[index].bots.filter(b => !b.pinned)
      const own = source.id === home
      // Filters never narrow what Move up and Move down work on beyond what is drawn.
      const groups = allGatewayGroups({...source,bots:listed},listPrefs,own ? prefs.sections : source.sections,own && !filtered && !listPrefs.flat)
      const names = groups.map(group => group.name).filter(name => name && name !== 'Pinned Bots')
      const hidden = listPrefs.hidden ? hiddenOf(source).filter(bot => matches(source, bot)) : []
      const hiddenKey = 'hidden:'+source.id
      return <section className="bot-group" key={source.id} aria-label={source.name}>
        <div className="group-title"><button aria-expanded={!folded} onClick={() => fold(source.id)}>{source.name}{source.state === 'online' ? ' · '+listed.length : ''}
          {folded ? <ChevronRight size={13}/> : <ChevronDown size={13} className="on-hover"/>}
          {folded && listed.some(b => b.unread) && <span className="unread-dot" aria-label={uiText('Unread chats')}/>}
        </button></div>
        {source.state !== 'online' ? <div className="all-gateway-status" role="status">
          <span>{uiText(source.sleeping ? 'Sleeping' : source.state === 'connecting' ? 'Connecting…' : source.signedOut ? 'Signed out' : 'Offline')}</span>
          {source.sleeping ? <>
            <button className="secondary" disabled={locked || waking.includes(source.id)} onClick={() => void wake(source)}>{uiText(waking.includes(source.id) ? 'Waking…' : 'Wake Gateway')}</button>
            <button className="secondary" onClick={() => set({gatewayOpen:'cloud'})}>{uiText('Manage in Hermes Cloud')}</button>
          </> : source.signedOut && source.id ? <button className="secondary" onClick={() => set({gatewayOpen:{id:source.id,error:''}})}>{uiText('Sign In Again…')}</button>
            : source.state !== 'connecting' && <button className="secondary" onClick={() => void reconnect(source)}>{uiText('Retry')}</button>}
        </div> : !folded && <>{groups.map(group=><div key={group.key} className="all-gateway-subgroup">
          {group.name && heading(source, group.name, group.bots as Row[], names)}
          {!(group.name && collapsed.includes('section:'+JSON.stringify([source.id,group.name]))) && group.bots.map(bot => entry(source, bot as Row))}
        </div>)}
          {hidden.length > 0 && <div className="all-gateway-subgroup">
            <div className="group-title all-gateway-subheading"><button aria-expanded={!collapsed.includes(hiddenKey)} onClick={() => fold(hiddenKey)}>
              {uiText('Hidden Bots')+' '+hidden.length}{collapsed.includes(hiddenKey) ? <ChevronRight size={13}/> : <ChevronDown size={13} className="on-hover"/>}
            </button></div>
            {!collapsed.includes(hiddenKey) && hidden.map(bot => hiddenEntry(source, bot))}
          </div>}
          {!source.bots.length && !hidden.length && <div className="all-gateway-status">{uiText('No Bots')}</div>}
        </>}
      </section>
    })}
    {headingMenu && <Menu at={headingMenu.at} items={headingMenu.items} close={() => showHeading(undefined)}/>}
    {menu && found && <Menu at={menu.at} items={actions(found.source, found.bot)} close={() => {
      const trigger = menu.at.trigger
      show(undefined)
      // Pinning moves the row, so return focus to wherever it is drawn now.
      requestAnimationFrame(() => {
        if (document.activeElement !== document.body) return
        const next = trigger?.isConnected ? trigger : buttons.current.get(menu.key)
        next?.focus({ preventScroll: true })
      })
    }}/>}
  </>
}

export function AllGatewayChat() {
  const selected = useHQ(s => s.allGatewayTarget)
  const sections = useHQ(s => s.allGatewaySections)
  const home=useHQ(s=>s.gatewayTabs?.id ?? '')
  const source = sections?.find(s => s.id === (selected?.target.id ?? home))
  const name=selected?.gateway ?? source?.name ?? uiText(home===''?thisComputer(get().host?.platform):'Gateway')
  // A chat already on screen stays mounted while its source comes back, so its
  // draft, files and place are kept. An offline source still redacts it.
  const shown=useRef<typeof selected>(undefined)
  const listed=!!selected && source?.state==='online' && source.bots.some(b => b.profile === selected.target.profile)
  if(listed)shown.current=selected
  const kept=!!selected && !!source && shown.current?.target===selected.target
  const unavailable=<section className="all-gateway-chat" aria-label={name}><div className="empty-state" role="status">
      <h2>{name}</h2><p>{selected&&sections&&!source?'This link changed. Reopen the Bot from the list.':uiText(!source||source.state==='connecting'?'Connecting…':source.sleeping?'Sleeping':'Offline')}</p>
      {source?.sleeping ? <button className="secondary" onClick={()=>import('../store').then(({set})=>set({gatewayOpen:'cloud'}))}>{uiText('Manage in Hermes Cloud')}</button>
        : <button className="secondary" onClick={retryAllGateways}>{uiText('Retry')}</button>}
    </div></section>
  if (!selected || !source || !listed && !kept) return unavailable
  return <MainChat key={JSON.stringify([selected.target.id,selected.target.profile,selected.fresh])} embedded fresh={!!selected.fresh} resumeSession={selected.session}
    draftKey={'hq.allGatewayDraft:'+JSON.stringify([selected.target.id,selected.target.profile])}
    redacted={source.state==='offline'||source.sleeping?unavailable:undefined}
    target={selected.target} bot={{...selected.bot, face:source.bots.find(b => b.profile === selected.target.profile)?.face ?? selected.bot.face}} gateway={selected.gateway}/>
}
