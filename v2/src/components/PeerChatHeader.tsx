import { useEffect, useRef, useState, type ReactNode, type RefObject } from 'react'
import { ArrowLeft, Pencil } from 'lucide-react'
import type { LinkedBot, LinkedDestination, LinkedView } from '../shared/linkedBots'
import type { BotCommand } from '../shared/gateways'
import { modelBadgeName, providerMark } from '../shared/header-model'
import { alias } from '../shared/providerMenus'
import { uiText } from '../shared/localization'
import { get, pref, toast, useHQ } from '../store'
import { openAllGatewayBot, reattachAllGatewayChat } from '../allGateways'
import { peerBotMenus } from './peerBotMenus'
import { chatActionMenu } from './ChatActionMenu'
import { ChatToolbarActions } from './ChatToolbarActions'
import { faceSize } from './Face'
import { ProviderMark } from './ProviderMark'
import type { LinkedAct } from './linkedReading'
import { anchor, Button, Menu, type MenuPoint } from './ui'

/** Only the embedded header/menu lives here. No transport or retained-history state is moved. */
export function PeerChatHeader({ target, bot, gateway, view, busy, root, face, act, find, rename, share, history, model, side, profilePage }: {
  target: LinkedDestination
  bot: LinkedBot
  gateway: string
  view?: LinkedView
  busy: boolean
  root: RefObject<HTMLDivElement | null>
  face: (size: number) => ReactNode
  act: LinkedAct
  find: () => void
  rename: () => void
  share: () => void
  history: () => void
  model: () => void
  side: () => void
  profilePage: (page: 'edit' | 'info') => void
}) {
  const [at, menu] = useState<MenuPoint>()
  const sources = useHQ(s => s.allGatewaySections)
  const providerPrefs = useHQ(s => s.prefs.providerPrefs)
  const selected = useHQ(s => s.allGatewayTarget)
  const source = sources?.find(source => source.id === target.id)
  const row = source?.bots.find(row => row.profile === target.profile)
  const connected = !!view && !view.blocked && !view.disconnected && source?.state === 'online' && !source.sleeping && selected?.target === target
  // Conversation actions use their live owner lease; Bot commands additionally
  // require the selected offered row, never a new account's same-named Bot.
  const live = connected && !!row && selected?.row === row.row
  const identity = JSON.stringify([view?.scope, view?.owner])
  const latest = useRef({ identity, view, live: connected })
  latest.current = { identity, view, live: connected }
  const paging = useRef(false)
  useEffect(() => () => { latest.current = { ...latest.current, live: false } }, [])

  function run(command: BotCommand) {
    const state = get(), currentSource = state.allGatewaySections?.find(item => item.id === target.id)
    const currentRow = currentSource?.bots.find(item => item.profile === target.profile)
    if (!live || !source || !row || !state.allGatewayView || state.allGatewayTarget?.target !== target ||
      currentSource?.row !== source.row || currentSource?.state !== 'online' || currentSource.sleeping || currentRow?.row !== row.row)
      return toast(uiText('This link changed. Reopen the Bot from the list.'))
    // Keep the existing conversation-grant route for source-owned profile pages.
    if (command.kind === 'edit' || (command.kind === 'info' && !row.group))
      return profilePage(command.kind === 'edit' ? 'edit' : 'info')
    if (command.kind === 'newChat') return openAllGatewayBot(currentSource, currentRow, undefined, undefined, undefined, true, 'newChat')
    if (command.kind === 'history') return history()
    if (command.kind === 'pin' && command.pinned && currentSource.bots.filter(bot => bot.pinned).length >= 6)
      return toast(uiText('Unpin a bot before adding another.'))
    void window.hq.call('gatewayBrowse', { action: 'command', view: state.allGatewayView, row: currentRow.row, command }).then(result => {
      if (command.kind === 'chats' && row.pinned && command.mode) pref({ pinnedLook: 'rows' })
      if (result.opened && get().allGatewayTarget?.target === target) reattachAllGatewayChat(target)
    }).catch(toast)
  }
  const botMenu = live && source && row ? peerBotMenus(source, row, run, face(21)) : undefined
  async function first() {
    if (paging.current || !latest.current.live || !view) return
    const started = identity
    let stopped = false, page = view
    const stop = (event: Event) => {
      if (!(event instanceof KeyboardEvent && ['Home', 'Meta', 'Control'].includes(event.key))) stopped = true
    }
    const current = () => !stopped && latest.current.live && latest.current.identity === started
    paging.current = true
    for (const name of ['wheel', 'pointerdown', 'keydown']) window.addEventListener(name, stop, { capture: true, passive: true })
    try {
      while (current() && page.earlier) {
        const length = page.rows.length
        const next = await act({ action: 'earlier' })
        if (!next || JSON.stringify([next.scope, next.owner]) !== started || next.rows.length <= length) break
        page = next
      }
      for (let frame = 0; frame < 6 && current(); frame++) {
        await new Promise(requestAnimationFrame)
        const transcript = root.current?.querySelector<HTMLElement>('.transcript')
        if (!transcript) break
        transcript.scrollTop = 0
        transcript.dispatchEvent(new Event('scroll'))
      }
    } catch (error) { toast(error) }
    finally {
      paging.current = false
      for (const name of ['wheel', 'pointerdown', 'keydown']) window.removeEventListener(name, stop, true)
    }
  }
  useEffect(() => {
    const available = () => {
      const state = get()
      return !state.modal && !state.workspace && !state.manage && !state.noChat && !state.sidebarOpen &&
        !state.gatewayOpen && state.allGatewayTarget?.target === target && !!root.current?.isConnected
    }
    const search = () => { if (available()) find() }
    const start = () => { if (available()) void first() }
    const create = () => { if (available() && latest.current.live && latest.current.view?.writable) void act({ action: 'select', fresh: true }) }
    window.addEventListener('hq.linked.find', search)
    window.addEventListener('hq-first-message', start)
    window.addEventListener('hq.peer.new', create)
    return () => {
      window.removeEventListener('hq.linked.find', search)
      window.removeEventListener('hq-first-message', start)
      window.removeEventListener('hq.peer.new', create)
    }
  }, [target, view, find, act])

  const working = !!view?.running && !view.blocked
  const title = view?.session ? view.session.id ? view.session.title : uiText('New chat') : bot.name
  const info = connected ? row?.group ? botMenu?.actions[0] : {
    label: uiText('Bot Info'), leading: face(21), action: () => profilePage('info'),
  } : undefined
  const items = chatActionMenu({
    share: connected ? share : undefined,
    find,
    info,
    first: connected && (view?.earlier || (view?.rows.length ?? 0) > 30) ? { action: () => void first() } : undefined,
    extra: connected && view?.canSide ? [{ label: uiText('Side Chat'), hint: '/btw', action: side }] : [],
    create: connected && view?.writable && !busy && !row?.group ? () => void act({ action: 'select', fresh: true }) : undefined,
    rename: connected && view?.canRename && !busy ? { label: uiText('Rename chat'), icon: Pencil, action: rename } : undefined,
    status: botMenu?.status,
    botActions: botMenu?.actions,
  })
  return <>
    <header className="chat-header window-drag">
      {view?.session && <Button icon={ArrowLeft} className="head-left" label={'Back to ' + bot.name} disabled={!connected || busy} onClick={() => void act({ action: 'select' })}/>}
      <button className="chat-title" aria-description={gateway + ' · @' + target.profile} onClick={info?.action} disabled={!info}>
        {face(faceSize.header)}
        <span className="chat-labels">
          <span className="chat-name ellipsis">{title + ' · ' + gateway}</span>
          {(view?.session || working || view?.model?.id) && <small className="chat-subtitle">
            {view?.session && <span className="chat-owner ellipsis">{bot.name}</span>}
            {view?.session && (working || view.model?.id) && <span>·</span>}
            {working ? <span className="ellipsis">{uiText('Working…')}</span> : view?.model?.id && <>
              <ProviderMark brand={providerMark(view.model.provider ?? '', view.model.id)}/>
              <span className="chat-model ellipsis">{alias(providerPrefs, view.model.provider ?? '', view.model.id) || modelBadgeName(view.model.id)}</span>
            </>}
          </small>}
        </span>
      </button>
      {connected && view?.model && <button className="header-model-action" aria-label={uiText('Model and controls for %@').replace('%@', () => bot.name)} title={'Model and controls · ' + (view.model.id ?? '')} aria-haspopup="dialog" onClick={model}/>}
      <div className="head-right" role="group" aria-label={uiText('Chat controls')}>
        <ChatToolbarActions history={connected && !busy && !row?.group ? history : undefined} expanded={!!at} disabled={!view}
          actions={event => menu(at ? undefined : anchor(event, false, true))}/>
      </div>
    </header>
    <button className="session-edge" aria-label={uiText('Other chats with %@').replace('%@', () => bot.name)} title={uiText('Other chats with %@').replace('%@', () => bot.name)} disabled={!connected || busy} onClick={history}/>
    {at && <Menu at={at} {...items} close={() => menu(undefined)}/>}
  </>
}
