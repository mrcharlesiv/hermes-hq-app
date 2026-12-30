import type { SessionRow } from '../sessionActions'

/** Sessions → Bot chats in Sessions. Absent means off: a Bot's main chat stays in the Bots list alone. */
export type BotChatsChoice = 'mixed' | 'section'
export type BotChatsMode = 'off' | BotChatsChoice

export const botChatsMode = (saved: unknown): BotChatsMode =>
  saved === 'mixed' || saved === 'section' ? saved : 'off'

/** The row a Bot's main chat stands on in Sessions. It carries no folder, project, pin or app of its own. */
export const botChatRow = (sid: string, running = false) =>
  ({ id: sid, session_id: sid, title: '', source: null, started_at: null, message_count: 0, running }) as SessionRow

/** Takes the main chats out of a list, newest first, for their own section. */
export function splitBotChats<T extends { botChat?: boolean; time: number }>(entries: T[], mode: BotChatsMode) {
  if (mode !== 'section') return { chats: entries, botChats: [] as T[] }
  return {
    chats: entries.filter((entry) => !entry.botChat),
    botChats: entries.filter((entry) => entry.botChat).sort((a, b) => b.time - a.time),
  }
}
