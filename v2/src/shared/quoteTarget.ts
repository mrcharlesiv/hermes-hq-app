import {sha256} from '@noble/hashes/sha2.js'
import {bytesToHex} from '@noble/hashes/utils.js'
import {quoteCandidates} from './selectionQuotes'
import type {LinkedRow} from './linkedBots'

/** Which message a quote came from. IDs and a checksum only: never the words,
 * never sent to a gateway or a model, and only ever used to scroll. */
export type QuoteSource = {
  id?: string
  print: string
  // Identical messages between the source and the message that quotes it.
  later: number
  // The source was still arriving, so its checksum will not match the saved one.
  partial?: boolean
}
export type QuoteRow = {id: string; role: string; text: string; sourceId?: string; pending?: boolean}

// Ordered list numbers are absent from text selected on screen.
const dropped = [/!?\[(?=[^\]\n]*\]\()|\]\([^)\n]*\)/g, /(?:```|~~~)[\w+-]*/g, /(?<=^|\s)\d{1,3}[.)](?=\s)/g]
const kept = /[\p{L}\p{N}\p{Extended_Pictographic}]/u

/** The words of Markdown or rendered text, with the position of each kept character. */
export function readable(text: string) {
  const skip = new Uint8Array(text.length)
  for (const pattern of dropped)
    for (const match of text.matchAll(pattern)) skip.fill(1, match.index, match.index + match[0].length)
  let words = ''
  const at: number[] = []
  for (let i = 0; i < text.length;) {
    const char = String.fromCodePoint(text.codePointAt(i)!)
    if (!skip[i] && kept.test(char)) {
      const lower = char.toLowerCase()
      words += lower
      for (let j = 0; j < lower.length; j++) at.push(i)
    }
    i += char.length
  }
  return {words, at}
}

/** A whole-message reply is flattened and cut at 1000 characters. */
export function quotedWords(quote: string) {
  let text = quote.trim()
  if (text.endsWith('…') && text.length >= 999)
    text = text.slice(0, -1).replace(/!?\[[^\]\n]*(?:\](?:\([^)\n]*)?)?$/, '')
  return readable(text).words
}

const print = (text: string) => bytesToHex(sha256(new TextEncoder().encode(readable(text).words))).slice(0, 16)
const spoken = (row: QuoteRow) => (row.role === 'user' || row.role === 'assistant') && !!row.text

/** Linked chats draw display keys, including members of folded exchanges. */
export function linkedQuoteRows(rows: readonly LinkedRow[], parent?: string): QuoteRow[] {
  return rows.flatMap((row, index) => {
    const id = parent === undefined ? row.key ?? String(index) : JSON.stringify([parent, row.key ?? index])
    if (row.activity) return linkedQuoteRows(row.activity.rows, id)
    return row.notice || row.cards ? [] : [{id, role: row.role, text: row.text, pending: row.streaming}]
  })
}

/** The key a quoting message's sources are saved under. A digest, so a linked
 * view can carry it without carrying the gateway's input ID. */
export function quoteKey(id: string | undefined) {
  const uuid = id?.match(/[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}/)?.[0]
  return uuid && bytesToHex(sha256(new TextEncoder().encode(uuid))).slice(0, 32)
}

export function captureSource(rows: readonly QuoteRow[], id: string | undefined): QuoteSource | undefined {
  const index = rows.findIndex(row => row.id === id)
  if (index < 0 || !spoken(rows[index])) return
  const own = print(rows[index].text)
  return {id, print: own, later: rows.slice(index + 1).filter(row => spoken(row) && print(row.text) === own).length,
    ...(rows[index].pending && {partial: true})}
}

function ownWords(text: string) {
  let own = text
  for (const quote of quoteCandidates(text).reverse()) own = own.slice(0, quote.start) + own.slice(quote.end)
  return readable(own).words
}

/** Find a quote's message among the rows before the quoting one. `complete`
 * means no older page exists; 'older' asks for one. */
export function findQuoteSource(earlier: readonly QuoteRow[], quote: string, source: QuoteSource | undefined,
  complete: boolean): {id: string} | 'older' | 'none' {
  const rows = earlier.filter(spoken)
  if (source) {
    const exact = source.id ? rows.findLast(row => row.id === source.id || row.sourceId === source.id ||
      (!!row.sourceId && source.id === 'row:' + row.sourceId)) : undefined
    if (exact && (source.partial || !source.print || print(exact.text) === source.print)) return {id: exact.id}
    let skip = source.later
    for (let i = rows.length - 1; source.print && i >= 0; i--)
      if (print(rows[i].text) === source.print && !skip--) return {id: rows[i].id}
    if (!complete && !source.partial) return 'older'
  }
  const words = quotedWords(quote)
  if (words) {
    const found = rows.findLast(row => ownWords(row.text).includes(words)) ??
      rows.findLast(row => readable(row.text).words.includes(words))
    if (found) return {id: found.id}
  }
  return complete ? 'none' : 'older'
}
