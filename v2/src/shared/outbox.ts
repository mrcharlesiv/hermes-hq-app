import type { ChatRef, Outgoing } from './types'

/** A message waiting on this Mac for its chat to reconnect. Attachment access stays in the main process. */
export type OutboxItem = {
  id: string
  profile: string
  /** The local chat key. A new chat has a draft key until its first message is sent. */
  key: string
  localKey?: string
  /** Live diagnostic on a list reply only. Never persisted. */
  socket?: 'online' | 'reconnecting' | 'offline' | 'connecting' | 'absent'
  /** Set for a side chat. The Bot Chat and new chats have none. */
  requested?: string
  project?: Outgoing['project']
  text: string
  files: string[]
  time: number
  /** Stored session, including for the Bot Chat whose local key has no suffix. */
  session?: string
  /** A pause, refusal, changed chat or an older unmarked row needs Resume. */
  paused: boolean
}
export type OutboxEntry = Pick<
  Outgoing,
  'id' | 'text' | 'roomThread' | 'fresh' | 'draftTitle' | 'project' | 'model' | 'seedThread' | 'replyTo' | 'mode'
> & { profile: string; localKey?: string; key: string; requested?: string; session?: string; files: string[] }
type Row = ChatRef & { id: string }
export type OutboxRequest =
  /** `profiles` are the Bots in the loaded roster, so their queue can open before the next one loads. */
  | { action: 'list'; profiles?: string[] }
  | ({ action: 'add' } & OutboxEntry)
  | { action: 'edit'; profile: string; id: string; text: string }
  | { action: 'remove'; profile: string; id: string }
  /** Puts one message ahead of the others in its chat. */
  | { action: 'first'; profile: string; id: string }
  /** With `id` only that message. HQ's own Bots take each one by itself. */
  | { action: 'pause'; id?: string; profile: string; localKey?: string; key: string }
  | { action: 'resume'; id?: string; profile: string; localKey?: string; key: string; session?: string }
  | { action: 'move'; profile: string; localKey?: string; key: string; to: string }
export type OutboxOps = {
  outbox: [OutboxRequest, OutboxItem[]]
  /** Undefined while the original conversation cannot be verified. */
  outboxDraft: [Pick<Row, 'profile' | 'id'>, Outgoing | undefined]
}

export const chatQueue = (items: readonly OutboxItem[], key: string) =>
  items.filter((item) => item.key === key)

/** The heading above the waiting messages, with the same words as the iPhone's queue card. */
export function queueWords(
  count: number,
  paused: boolean,
  running = false,
): { text: string; count?: number } {
  if (paused) return count <= 1 ? { text: 'Queue Paused' } : { text: 'Queue Paused · %@ Messages', count }
  if (running)
    return count <= 1
      ? { text: 'Queued · Sends After This Reply' }
      : { text: '%@ Queued · Send After This Reply', count }
  return count <= 1 ? { text: 'Queued' } : { text: '%@ Queued', count }
}
