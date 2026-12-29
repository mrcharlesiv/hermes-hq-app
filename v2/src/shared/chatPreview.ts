import { cleanPreviewText } from '../hq/bot-preview'
import { scheduled, silentRun, wakeup } from './conversationText'
import { processNotice } from './backgroundText'
import { chunks } from './chat-steps'
import type { Bot, Message } from './types'
import { memoAsText } from './voiceMemo'
import { displayMetadata } from './reactions'

/** The line under a Bot in All Gateways: its last message meant for the person,
 * cleaned. A quiet latest one gives way to an earlier one already in memory. */
export function botRowPreview(latest: string | undefined, rows: Message[] = []): string {
  const shown = (raw?: string) => (!raw || quietPreview(raw) ? '' : cleanPreviewText(raw).slice(0, 180))
  return shown(latest) || shown(lastShownMessage(rows, true)?.text)
}

// Match the closed-gateway roster rule until a transcript has answered. An
// authoritative empty answer must not resurrect a roster's Bot-to-Bot reply.
export function allGatewayBotPreview(bot: Pick<Bot, 'preview' | 'rosterPreview' | 'previewRead'>, rows: Message[] = []) {
  const verified = bot.previewRead || !!bot.preview || rows.length > 0
  return botRowPreview(verified ? bot.preview : bot.rosterPreview, rows)
}

// Use the same settled bubbles as the chat. A delivery, a folded exchange or
// an action's boilerplate can be newer than the last reply meant for the person.
export function lastShownMessage(rows: Message[], includeUser = false) {
  const { groups } = chunks(rows, true)
  for (let i = groups.length - 1; i >= 0; i--) {
    const m = groups[i].message
    if (!m || m.forBot || m.pending || m.delivery || m.commentary || m.stopped || (m.author && !m.roomThread)) continue
    if (m.role !== 'assistant' && !(includeUser && m.role === 'user')) continue
    const shown = memoAsText(m)
    if (shown.update || !cleanPreviewText(shown.text)) continue
    return shown
  }
}

// A folded exchange can contain an ordinary-looking assistant reply meant
// for another Bot. Use the chat's grouping. A scheduled report the chat keeps
// collapsed is not unread. One it opens, because it asks something, is.
export function unreadMessages(rows: Message[]) {
  return alertMessages(rows).filter(m => m.update?.kind !== 'job' || !!(m.update.question || m.update.attention))
}

// Messages worth a notification: also any scheduled report with something to
// read, even when it shares a disclosure with other activity.
export function alertMessages(rows: Message[]) {
  const messages: Message[] = []
  for (const group of chunks(rows, true).groups) {
    for (const { message: m } of group.activity ?? [group]) {
      if (!m || m.forBot || m.pending || m.delivery || m.commentary || m.stopped || m.voiceTitle || m.author) continue
      if (m.update?.kind === 'job') {
        if (!m.update.silent && readableReport(m.update.title, m.text)) messages.push(m)
      } else if (!group.activity && (m.role === 'error' || m.role === 'user' ||
          (m.role === 'assistant' && !silentRun(m.text)) || m.update?.kind === 'command')) {
        messages.push(m)
      }
    }
  }
  return messages
}

// A turn another Bot started streams its answer before the gateway stores that
// it went to that Bot alone. Stored rows carry the decision; words never do.
export function withheldTurn(rows: Record<string, unknown>[], run?: string, row?: number) {
  return rows.some(stored => {
    const meta = displayMetadata(stored.display_metadata)
    return meta.bot_reply_withheld === true && stored.role === 'assistant' &&
      (row !== undefined && stored.row_id === row || !!run && meta.silence_admission_id === run)
  })
}

// History can lag the socket, or already contain another answer. Do not
// treat a missing row as an audience decision. The caller retries that read.
export function replyForPerson(rows: Message[], id: string, text: string, run?: string) {
  const saved = id.startsWith('row:')
  const answers = rows.filter(m => m.role === 'assistant' && !m.pending && !m.commentary)
  const reply = saved ? answers.find(m => m.id === id) :
    (run && answers.findLast(m => m.run === run)) ||
    (text && answers.findLast(m => (!run || !m.run) && m.text === text))
  if (!reply) throw Error('The saved reply is not available yet.')
  return alertMessages(rows).some(m => m.id === reply.id)
}

/** What the latest finished turn left for the person, or `none` when it left nothing. */
export function finishedReply(rows: Message[]): { kind: 'reply' | 'failed' | 'none'; text: string } {
  const last = rows.findLast(m => (m.role === 'assistant' || m.role === 'error' || m.update?.kind === 'job') && !m.pending && !m.commentary)
  if (!last || unreadMessages(rows).at(-1)?.id !== last.id) return { kind: 'none', text: '' }
  return { kind: last.role === 'error' ? 'failed' : 'reply', text: last.text }
}

export function readReplyId(rows: Message[]) {
  const row = unreadMessages(rows).findLast(m => m.role === 'assistant' || m.role === 'error' || m.update?.kind === 'job')
  return row && (row.id.startsWith('row:') || row.run) ? row.id : undefined
}

export function unreadTime(rows: Message[], more: boolean) {
  const last = unreadMessages(rows).findLast(m => m.role === 'assistant' || m.role === 'error' || m.update?.kind === 'job')
  // Unknown times or incomplete history cannot disprove a new reply.
  return last ? last.time || undefined : more ? undefined : 0
}

function readableReport(title: string, body: string) {
  const text = body.trim()
  const key = (s: string) => s.toLowerCase().replace(/[^\p{L}\p{N}]/gu, '')
  if (!text || key(text) === key(title)) return false
  const lead = /^([^\n:]+):\s*/.exec(text)
  const words = lead && key(lead[1]) === key(title) ? text.slice(lead[0].length) : text
  return !!words && !silentRun(words) && !wakeup(words) && !botSender.test(words)
}

const botSender = /^\[?Message from (?:agent '|🤖)/i

// A closed window may read only the roster. Be conservative when it omits
// its preview or provides text without an identifiable background marker.
export function quietPreview(raw: string) {
  const text = raw.trim()
  const job = scheduled(text)
  return job ? !job.questions || !readableReport(job.title, job.body) : silentRun(text) || !!wakeup(text) ||
    botSender.test(text) || processNotice(text) || /^\[ASYNC DELEGATION(?: BATCH)?\b/.test(text)
}
