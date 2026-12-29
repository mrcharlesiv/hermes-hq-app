import {quoteCandidates} from './shared/selectionQuotes'
import {splitLinks} from './shared/draftLinks'
import type {QuoteRange} from './shared/quoteProvenance'
import {captureSource, quoteKey, type QuoteRow, type QuoteSource} from './shared/quoteTarget'

// Kept on this Mac, keyed by a digest of the random input ID of the quoting message.
// The hq-q1 ID itself stays unchanged, so other app versions still read it.
const storageKey = 'hq.quote-sources'
const limit = 500
type Entry = [string, (QuoteSource | null)[]]

function entries(): Entry[] {
  try {
    const saved = JSON.parse(localStorage.getItem(storageKey) ?? '[]')
    return Array.isArray(saved) ? saved : []
  } catch {
    return []
  }
}

export function rememberQuoteSources(id: string, text: string, ranges: readonly QuoteRange[], rows: readonly QuoteRow[]) {
  const key = quoteKey(id)
  const sources = quoteCandidates(text).map(quote => {
    const source = ranges.find(r => r.source && quote.start >= r.start && quote.end <= r.end)?.source
    return source ? captureSource(rows, source.id) ?? source : null
  })
  // Links are lifted out of the displayed text; quote order is unchanged.
  if (!key || !sources.some(Boolean) || quoteCandidates(splitLinks(text).text).length !== sources.length) return
  try {
    localStorage.setItem(storageKey, JSON.stringify([...entries().filter(entry => entry[0] !== key), [key, sources]].slice(-limit)))
  } catch {
    // A full disk only loses the exact source. Finding it by its words still works.
  }
}

export function quoteSource(key: string | undefined, index: number): QuoteSource | undefined {
  return key ? entries().find(entry => entry[0] === key)?.[1][index] ?? undefined : undefined
}
