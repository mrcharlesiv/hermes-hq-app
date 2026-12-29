// Quotes are ordinary draft text, not a second hidden reply slot. Preserve selected whitespace.
export function appendSelectionQuote(draft: string, fragment: string, reply = '') {
  if (!fragment.trim()) return draft
  const separator = !draft || draft.endsWith('\n\n') ? '' : draft.endsWith('\n') ? '\n' : '\n\n'
  return draft + separator + fragment.replace(/\r\n?/g, '\n').split('\n').map(line => '> ' + line).join('\n') + '\n\n' + reply
}

// Display-only synopsis. The full literal quote remains available on expansion and Copy.
// A fenced code excerpt is not prose; never clean its operators or whitespace.
export function quotePreview(text: string) {
  if (/^\s*(`{3,}|~{3,})/.test(text)) return text
  // Inline code without an explicit prose heading/list can itself be the excerpt.
  // Without saved selection provenance, prefer its literal spelling to guessing a language.
  if (text.includes('`') && !/^\s*(?:>\s*)?(?:\*\*|__|#{1,6}\s|[-+*•]\s|\d+[.)]\s)/.test(text)) return text
  const clean = text
    .replace(/^\s*>\s?/gm, '')
    .replace(/!?(?:\[([^\]]*)\])\([^\n)]*\)/g, '$1')
    .replace(/(^|\s)[#]{1,6}\s+/g, '$1')
    .replace(/(^|\s)(?:[-+*•]|\d+[.)])\s+/g, '$1')
    .replace(/(\*\*|__|~~|`+)(.*?)\1/g, '$2')
  return clean === text ? text : clean.replace(/\s+/g, ' ').trim()
}

export type QuoteRect = { left: number; top: number; right: number; bottom: number }
export function quotePlacement(lines: QuoteRect[], bounds: QuoteRect, width: number, height: number) {
  const glyphs = lines.filter(r => r.right > r.left && r.bottom > r.top)
  if (!glyphs.length || width > bounds.right - bounds.left || height > bounds.bottom - bounds.top) return
  const top = Math.min(...glyphs.map(r => r.top)), bottom = Math.max(...glyphs.map(r => r.bottom))
  if (bottom <= bounds.top || top >= bounds.bottom) return
  const above = top - height - 8 >= bounds.top
  const y = above ? top - height - 8 : bottom + 8
  if (y + height > bounds.bottom) return
  const edge = above ? glyphs.reduce((a,b) => a.top < b.top ? a : b) : glyphs.reduce((a,b) => a.bottom > b.bottom ? a : b)
  const middle = (edge.top + edge.bottom) / 2
  const near = glyphs.filter(r => r.top < middle && r.bottom > middle)
  const center = (Math.min(...near.map(r => r.left)) + Math.max(...near.map(r => r.right))) / 2
  return { left: Math.max(bounds.left, Math.min(center - width / 2, bounds.right - width)), top: y }
}

// Syntax candidates are not provenance. Consumers must select authorized blocks.
export function quoteCandidates(text: string) {
  const quotes: { start: number; end: number; text: string; raw: string }[] = []
  let fence: { char: string; length: number } | undefined,
    offset = 0,
    previous = false
  for (const line of text.split('\n')) {
    const match = /^ {0,3}(`{3,}|~{3,})(.*)$/.exec(line),
      marker = match?.[1]
    const quoted = !fence && /^ {0,3}>(?: |$)/.test(line)
    if (marker) {
      if (!fence) fence={char:marker[0],length:marker.length}
      else if(marker[0]===fence.char && marker.length>=fence.length && !match![2].trim()) fence=undefined
    }
    if (quoted) {
      const value = line.replace(/^ {0,3}> ?/, '')
      const last = quotes.at(-1)
      if (previous && last) {
        last.end = offset + line.length
        last.text += '\n' + value
        last.raw += '\n' + line
      } else quotes.push({ start: offset, end: offset + line.length, text: value, raw: line })
    }
    previous = quoted
    offset += line.length + 1
  }
  return quotes
}

// Keep disabled candidates byte-for-byte literal, including their Markdown marker.
export function userQuoteBlocks(text: string, compact?: readonly number[]) {
  const blocks: { text: string; quote: boolean }[] = []
  const candidates = quoteCandidates(text)
  let offset = 0,
    candidate = 0
  for (const line of text.split('\n')) {
    while (candidate < candidates.length && offset > candidates[candidate].end) candidate++
    const quote = candidates[candidate]
    const quoted = !!quote && offset >= quote.start && (!compact || compact.includes(candidate))
    offset += line.length + 1
    const value = quoted ? line.replace(/^ {0,3}> ?/, '') : line
    const previous = blocks.at(-1)
    if (previous?.quote === quoted) previous.text += '\n' + value
    else {
      if(previous && !previous.quote) previous.text+='\n'
      blocks.push({text:(!quoted && previous ? '\n' : '')+value,quote:quoted})
    }
  }
  return blocks
}
