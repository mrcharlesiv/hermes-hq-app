import { maskSecrets } from '../../src/shared/maskSecrets'
import type { ChatSearch, HostMessage } from './types'

export type SearchRow = Pick<HostMessage, 'id' | 'seq' | 'role' | 'at' | 'text'> & { sid: string }
type Candidate = { row: SearchRow; mask: number; score: number }
type Ranked = { row: SearchRow; paired?: SearchRow; partial?: number; score: number }

/** Keep symbols and non-Latin vowels. Latin accents and different Unicode forms of the same letter can vary between keyboards. */
function fold(text: string) {
  const lower = text.toLowerCase()
  return /[^\x00-\x7f]/.test(lower)
    ? lower.normalize('NFD').replace(/(\p{Script=Latin})\p{M}+/gu, '$1').normalize('NFC')
    : lower
}

/** A search hit should quote what was typed, including its original spelling. */
export function excerpt(text: string, words: string[]) {
  if (text.length <= 400) return text.trim()
  if (!words.length) return text.slice(0, 400) + '…'
  const lower = fold(text).replace(/\s+/g, ' ')
  const phrase = lower.indexOf(words.map(fold).join(' '))
  const places = words.map((word) => lower.indexOf(fold(word))).filter((at) => at >= 0)
  const at = phrase >= 0 ? phrase : places.length ? Math.min(...places) : 0
  // Combining marks can shorten the search text. Translate offsets only for the few excerpts we return.
  let source = at
  if (at && lower.length !== text.length) {
    let index = 0
    for (const part of text.matchAll(/\s+|\P{M}\p{M}*|\p{M}+/gu)) {
      if (index >= at) { source = part.index; break }
      index += /\s/.test(part[0]) ? 1 : fold(part[0]).length
    }
  }
  const from = Math.max(0, source - 100)
  const hint = source >= 12_000 ? '(read_chat offset ' + from + ') ' : ''
  return hint + (from ? '…' : '') + text.slice(from, from + 400) + (from + 400 < text.length ? '…' : '')
}

function better(a: Ranked, b: Ranked) {
  return b.score - a.score || b.row.at - a.row.at || b.row.seq - a.row.seq || a.row.id.localeCompare(b.row.id)
}

/** Rows are already restricted to one Bot and ordered by chat, then sequence. No second copy of history or embedding service. */
export function rankChats(rows: Iterable<SearchRow>, words: string[], limit: number, mode: ChatSearch['match']) {
  const tokens = [...new Set(words.map(fold))]
  const phrase = words.map(fold).join(' ')
  const all = (1 << tokens.length) - 1
  const found: Ranked[] = []
  let previous: Candidate | undefined
  let best = 0
  // A partial hit is a last resort. Never pad the list with weaker kinds of evidence.
  function offer(row: SearchRow, tier: number, score: number, paired?: SearchRow, partial?: number) {
    if (tier < best) return
    if (tier > best) { found.length = 0; best = tier }
    const hit = { row, paired, score, partial }
    if (found.length === limit && better(hit, found[limit - 1]) >= 0) return
    const at = found.findIndex((other) => better(hit, other) < 0)
    if (at === -1) found.push(hit)
    else found.splice(at, 0, hit)
    if (found.length > limit) found.pop()
  }
  let recent: SearchRow | undefined
  for (const source of rows) {
    if (mode === 'recent') {
      if (recent && recent.sid !== source.sid) offer(recent, 3, 0)
      recent = source
      continue
    }
    // A query must not be able to probe for a masked value by matching part of it.
    const raw = fold(source.text)
    if (!tokens.some((token) => raw.includes(token))) { previous = undefined; continue }
    const clean = maskSecrets(source.text)
    const row = clean === source.text ? source : { ...source, text: clean }
    const text = row === source ? raw : fold(clean)
    let mask = 0, count = 0, whole = 0
    for (let i = 0; i < tokens.length; i++) {
      const token = tokens[i], at = text.indexOf(token)
      if (at < 0) continue
      mask |= 1 << i
      count++
      if (!/[\p{L}\p{N}]/u.test((text[at - 1] || '') + (text[at + token.length] || ''))) whole++
    }
    if (mask === all) {
      const exact = tokens.length === 1 && words.length === 1 || text.replace(/\s+/g, ' ').includes(phrase)
      if (exact || mode !== 'phrase') offer(row, 3, whole + (exact ? 10 : 0))
    } else if (mode === 'auto' && mask && best < 3) {
      // Never cross a skipped row (including a refused phone message), another chat or a long pause.
      if (previous && previous.row.sid === row.sid && previous.row.seq + 1 === row.seq &&
          previous.row.role !== row.role && row.at >= previous.row.at && row.at - previous.row.at <= 15 * 60_000 &&
          (mask | previous.mask) === all) {
        offer(row, 2, whole + previous.score, previous.row)
      } else if (count >= 2 && count * 2 > tokens.length) {
        offer(row, 1, count * 10 + whole, undefined, count)
      }
    }
    previous = mode === 'auto' && mask && best < 3 ? { row, mask, score: whole } : undefined
  }
  if (recent) offer(recent, 3, 0)
  return found
}
