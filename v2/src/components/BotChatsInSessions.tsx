import { useState, type ReactNode } from 'react'
import { ChevronDown, ChevronRight, ListFilter } from 'lucide-react'
import { botChatsMode, type BotChatsMode } from '../shared/botChats'
import { uiText } from '../shared/localization'
import { pref, toast, useHQ } from '../store'
import { anchor, Button, Menu, Section, type Action, type MenuPoint } from './ui'

const choices: [BotChatsMode, string][] = [
  ['off', 'Off'],
  ['mixed', 'Mixed in'],
  ['section', 'Own section'],
]

export const useBotChatsMode = () => useHQ((s) => botChatsMode(s.prefs.sessionBotChats))

/** The one setting, as the Sessions menus offer it. */
export const botChatsSetting = (mode: BotChatsMode): Action => ({
  label: uiText('Bot chats in Sessions'),
  sub: choices.map(([id, label]) => ({
    label: uiText(label),
    choice: 'radio' as const,
    checked: mode === id,
    action: () => pref({ sessionBotChats: id === 'off' ? undefined : id }),
  })),
})

/** The combined list of several gateways has no sorting menu, so the setting has its own there. */
export function BotChatsButton() {
  const mode = useBotChatsMode()
  const [menu, show] = useState<{ at: MenuPoint; trigger: HTMLElement }>()
  return (
    <>
      <Button
        plain
        size={16}
        icon={ListFilter}
        label={uiText('List options')}
        aria-haspopup="menu"
        aria-expanded={!!menu}
        onClick={(e) => show(menu ? undefined : { at: anchor(e, false, true), trigger: e.currentTarget })}
      />
      {menu && <Menu {...menu} items={[botChatsSetting(mode)]} close={() => show(undefined)} />}
    </>
  )
}

// Kept on this computer, like the other folded sections.
const foldKey = 'hq.botChatsFolded'
function readFold() {
  try {
    return localStorage.getItem(foldKey) === '1'
  } catch {
    return false
  }
}

/** `held` keeps the section open while a search shows its matches. */
export function BotChatsSection({ count, unread, held, children }: {
  count: number
  unread: boolean
  held: boolean
  children: ReactNode
}) {
  const [folded, fold] = useState(readFold)
  const open = held || !folded
  const change = () => {
    fold(!folded)
    try {
      localStorage.setItem(foldKey, folded ? '0' : '1')
    } catch {
      toast('Could not save which sections are open.')
    }
  }
  const Chevron = open ? ChevronDown : ChevronRight
  return (
    <Section
      className="claw-section"
      title={
        <button type="button" className="claw-fold" aria-expanded={open} disabled={held} onClick={change}>
          <Chevron size={13} aria-hidden="true" />
          <span className="ellipsis">{uiText('Bot chats')}</span>
          <small>{count}</small>
          {!open && unread && <span className="unread-dot" role="img" aria-label={uiText('Unread')} />}
        </button>
      }
    >
      {open && children}
    </Section>
  )
}
