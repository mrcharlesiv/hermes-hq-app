import type { ReactNode } from 'react'
import type { BrowseSection, BotCommand } from '../shared/gateways'
import type { Bot } from '../shared/types'
import { remoteBotActions, remoteBotStatusActions, type BotMenuContext } from './Sidebar'

/** A peer row and its embedded chat use the same Bot capabilities and menu. */
export function peerBotMenus(source: BrowseSection, row: BrowseSection['bots'][number], run: (command: BotCommand) => void, leading?: ReactNode) {
  const bot = {
    id: row.profile, name: row.name, primary: !!row.primary, pinned: !!row.pinned, hidden: false,
    section: row.section ?? 'Unassigned',
    ...(row.group ? { members: [] as string[], localRoom: row.group === 'local' } : {}),
  } as Bot
  const via: BotMenuContext = {
    claw: source.engine === 'openclaw', readOnly: !!source.readOnly, agentFiles: !!source.agentFiles, jobs: !!source.jobs,
    unread: !!(row.marked || row.unread), muted: !!row.muted, mutedForever: row.muted === 'forever',
    main: row.main, chats: row.chats,
    sections: source.sections ?? [...new Set([...source.bots.map(bot => bot.section || 'Unassigned'), 'Unassigned'])],
    leading, run,
  }
  return { actions: remoteBotActions(bot, via), status: remoteBotStatusActions(bot, via, true) }
}
