import type { Blockquote, Root, RootContent } from 'mdast'

// GitHub's boxes: a quote whose first line is only [!NOTE], [!TIP], [!IMPORTANT], [!WARNING] or [!CAUTION].
export type AlertKind = 'note' | 'tip' | 'important' | 'warning' | 'caution'
const mark = /^\[!(note|tip|important|warning|caution)\][ \t]*(?:\n|$)/i

function markQuote(quote: Blockquote) {
  const first = quote.children[0]
  const lead = first?.type === 'paragraph' ? first.children[0] : undefined
  const found = lead?.type === 'text' ? mark.exec(lead.value) : undefined
  if (first?.type !== 'paragraph' || lead?.type !== 'text' || !found) return
  // "[!TIP] **Words**" on one line is an ordinary quote.
  const rest = lead.value.slice(found[0].length)
  const next = first.children[1]
  if (!rest && next && next.type !== 'break' && !found[0].endsWith('\n')) return
  if (rest) lead.value = rest
  else first.children.splice(0, next?.type === 'break' ? 2 : 1)
  if (!first.children.length) quote.children.shift()
  quote.data = { ...quote.data, hProperties: { dataAlert: found[1].toLowerCase() } } as Blockquote['data']
}

export function remarkAlerts() {
  const visit = (node: Root | RootContent, depth: number) => {
    if (node.type === 'blockquote') {
      depth++
      if (depth <= 4) markQuote(node)
      else node.data = { ...node.data, hProperties: { dataNestedQuote: true } } as Blockquote['data']
    }
    // Keep the fifth rail and its contents in reading order. Flatten only the
    // display tree, so Copy still has the original prefixes and alert markers.
    if (depth >= 5 && (node.type === 'blockquote' || node.type === 'listItem')) {
      const pending = node.children.slice().reverse()
      node.children = []
      while (pending.length) {
        const child = pending.pop()!
        if (child.type === 'blockquote') {
          for (let i = child.children.length - 1; i >= 0; i--) pending.push(child.children[i])
        } else node.children.push(child)
      }
    }
    if ('children' in node) for (const child of node.children) visit(child as RootContent, depth)
  }
  return (tree: Root) => visit(tree, 0)
}
