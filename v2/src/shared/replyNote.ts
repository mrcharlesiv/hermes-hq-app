import { record } from './identity'

// Hermes puts this in front of a reply for the Bot (agent/reply_quote.py). The words are its exact wire format.
const note = /^\[Reply context\] The user is replying to (your earlier reply|their own earlier message)\. Quoted excerpt:\n> ([^\n]*)\n\[End reply context\](?:\n{1,2}|$)/
const opening = /^\s*\[Reply context\] The user is replying to (?:your earlier reply|their own earlier message)\. Quoted excerpt:\s+> /
const end = '[End reply context]'
const oneLine = (text: string) => text.split(/\s+/).filter(Boolean).join(' ')
  .replaceAll(end, '(End reply context)').replaceAll('[Reply context]', '(Reply context)')

/** Text without Hermes's frame, when the reply saved beside the row proves it. The quote is drawn from that field. */
export function withoutReplyNote(text: string, replyTo: unknown): string | undefined {
  const match = note.exec(text)
  if (!match) return
  const { author, excerpt } = record(replyTo)
  if (typeof excerpt !== 'string' || author !== (match[1] === 'your earlier reply' ? 'assistant' : 'user')) return
  return oneLine(excerpt) === oneLine(match[2]) ? text.slice(match[0].length) : undefined
}

/** A list line has no reply saved beside it, and can end inside the quote. */
export function previewWithoutReplyNote(text: string) {
  if (!opening.test(text)) return text
  const at = text.indexOf(end)
  return at < 0 ? '' : text.slice(at + end.length).trimStart().replace(/^\[Hermes HQ Auto\]\s+/, '')
}
