import {findQuoteSource, quotedWords, readable, type QuoteRow, type QuoteSource} from './shared/quoteTarget'

export type QuoteChat = {
  // Undefined once the pane shows another conversation.
  rows: () => readonly QuoteRow[] | undefined
  more: () => boolean
  older: () => Promise<void>
  // Mount a row that the transcript has left out or folded away. A side pane
  // returns the transcript that shows it instead, and the row's ID there.
  reveal?: (id: string) => {pane: HTMLElement; id: string} | void
}
export type QuoteStatus = 'loading' | 'missing' | 'further' | 'failed' | undefined

const pages = 20
const running = new WeakMap<HTMLElement, () => void>()
// The next render. A covered window delivers no animation frames, so also time out.
const frame = () => new Promise<void>(resolve => {
  requestAnimationFrame(() => resolve())
  setTimeout(resolve, 100)
})

export async function jumpToQuote({quote, row, text, source, chat, status}: {
  quote: HTMLElement
  row: string
  text: string
  source?: QuoteSource
  chat: QuoteChat
  status: (status: QuoteStatus) => void
}) {
  const pane = quote.closest<HTMLElement>('.transcript,.thread-log')
  if (!pane) return
  running.get(pane)?.()
  let cancelled = false
  const events = ['wheel', 'pointerdown', 'keydown', 'touchstart'] as const
  const cancel = () => {
    cancelled = true
    events.forEach(type => pane.removeEventListener(type, cancel))
    running.delete(pane)
    status(undefined)
  }
  events.forEach(type => pane.addEventListener(type, cancel, {passive: true}))
  running.set(pane, cancel)
  const done = (result?: QuoteStatus) => {
    events.forEach(type => pane.removeEventListener(type, cancel))
    running.delete(pane)
    status(result)
  }
  status(undefined)
  for (let page = 0; ; page++) {
    const rows = chat.rows()
    const at = rows?.findIndex(item => item.id === row) ?? -1
    if (cancelled || !rows || at < 0) return done()
    const found = findQuoteSource(rows.slice(0, at), text, source, !chat.more())
    if (found === 'none') return done('missing')
    if (found !== 'older') {
      const shown = await show(pane, found.id, text, chat, () => cancelled)
      return done(shown || cancelled ? undefined : 'missing')
    }
    if (page === pages) return done('further')
    status('loading')
    // Older pages are inserted above; hold the line being read.
    if (!page) pane.dispatchEvent(new Event('hq-quote-will-toggle'))
    const before = JSON.stringify([rows.length, rows[0]?.id])
    try {
      await chat.older()
    } catch {
      return done(cancelled ? undefined : 'failed')
    }
    await frame()
    const after = chat.rows()
    if (after && chat.more() && JSON.stringify([after.length, after[0]?.id]) === before) return done('failed')
  }
}

// Result cards carry no message ID; their history row does.
const rowNode = (pane: HTMLElement, id: string) =>
  Array.from(pane.querySelectorAll<HTMLElement>('[data-mid]')).find(node => node.dataset.mid === id) ??
  Array.from(pane.querySelectorAll<HTMLElement>('[data-history]')).find(node => node.dataset.history === id)

async function show(pane: HTMLElement, id: string, text: string, chat: QuoteChat, cancelled: () => boolean) {
  let node = rowNode(pane, id)
  if (!node) {
    const elsewhere = chat.reveal?.(id)
    if (elsewhere) ({pane, id} = elsewhere)
    node = rowNode(pane, id)
  }
  // The reveal is a React render, at most a few frames away.
  for (let i = 0; !node && i < 20; i++) {
    await frame()
    node = rowNode(pane, id)
  }
  if (!node || cancelled()) return false
  for (let fold = node.closest('details'); fold && pane.contains(fold); fold = fold.parentElement!.closest('details'))
    fold.open = true
  await frame()
  if (cancelled() || !node.isConnected) return false
  mark(pane, node, text)
  return true
}

/** The quoted passage in the drawn message, unless it is most of the message. */
export function passage(node: HTMLElement, quote: string) {
  const words = quotedWords(quote)
  const bodies = node.querySelectorAll<HTMLElement>('.markdown,.user-content')
  const texts: {node: Text; start: number}[] = []
  let all = ''
  for (const body of bodies) {
    const walker = document.createTreeWalker(body, NodeFilter.SHOW_TEXT)
    for (let text = walker.nextNode() as Text | null; text; text = walker.nextNode() as Text | null) {
      if (text.parentElement!.closest('button')&&!text.parentElement!.closest('.compact-quote')) continue
      // Keep a break between blocks so list numbers stay recognisable.
      if (all && !text.parentElement!.matches('em,strong,code,a,del,span')) all += ' '
      texts.push({node: text, start: all.length})
      all += text.data
    }
  }
  const drawn = readable(all)
  const from = drawn.words.indexOf(words)
  if (!words || from < 0 || words.length > drawn.words.length * 0.8) return
  const point = (offset: number) => {
    const text = texts.findLast(item => item.start <= offset)!
    return [text.node, Math.min(offset - text.start, text.node.length)] as const
  }
  const range = document.createRange()
  range.setStart(...point(drawn.at[from]))
  let end = drawn.at[from + words.length - 1] + 1
  // Take the closing punctuation along with the last word.
  while (/[.,;:!?…)\]"'”’]/.test(all[end] ?? '')) end++
  range.setEnd(...point(end))
  return range
}

const highlightName = 'hq-quote-target'
let clear: (() => void) | undefined
function mark(pane: HTMLElement, node: HTMLElement, text: string) {
  clear?.()
  const range = passage(node, text)
  const highlights = (CSS as unknown as {highlights?: Map<string, unknown>}).highlights
  const Highlight = (window as unknown as {Highlight?: new (range: Range) => unknown}).Highlight
  if (range && highlights && Highlight) highlights.set(highlightName, new Highlight(range))
  else node.dataset.quoteTarget = 'true'
  let target: Range | HTMLElement = range ?? node
  // A long target starts in the middle of the view instead of losing its beginning.
  if (target.getBoundingClientRect().height > pane.clientHeight * 0.7) {
    const start = document.createRange()
    start.selectNodeContents(range ? range.startContainer : node)
    if (range) start.setStart(range.startContainer, range.startOffset)
    start.collapse(true)
    target = start
  }
  pane.dispatchEvent(new CustomEvent('hq-quote-center', {detail: target}))
  const timer = setTimeout(() => clear?.(), 2400)
  clear = () => {
    clearTimeout(timer)
    highlights?.delete(highlightName)
    delete node.dataset.quoteTarget
    clear = undefined
  }
}
