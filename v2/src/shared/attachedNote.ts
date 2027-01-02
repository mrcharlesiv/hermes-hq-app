import { record, string } from './identity'
import { displayMetadata } from './reactions'

// session_queue_batch._attachment_notes/_join: only a proven pooled human
// turn numbers pictures. Missing proof (including old caches) stays literal.
export function attachedNote(row: Record<string, unknown>, raw: string): string {
  if (row.role !== 'user' || !raw.includes('[Attached to this message: ')) return raw
  const meta = displayMetadata(row.display_metadata)
  const ids = meta.submission_ids ?? row.submission_ids
  if (!Array.isArray(ids) || ids.some(id => typeof id !== 'string' || !id) || new Set(ids).size < 2) return raw
  if (/^(?:@(?:file|folder):|MEDIA:)/m.test(raw)) return raw
  let imageParts = 0
  for (const value of [row.content, row.text]) {
    if (!Array.isArray(value)) continue
    imageParts = Math.max(imageParts, value.filter(part => {
      const p = record(part)
      return ['image_url','input_image','image'].includes(string(p.type)) || p.image_url != null
    }).length)
  }
  // References are the history fallback and the resume snapshot's images.
  // Core appends these after the pooled text; preserve the refs byte for byte.
  const lines = raw.split('\n')
  let end = lines.length
  while (end && /^\[(?:image|screenshot(?: detail=(?:low|high|auto))?)\]$/.test(lines[end-1])) end--
  const placeholders = lines.length-end
  const refsEnd = end
  while (end && /^(?:@(?:image|file|folder):|MEDIA:|\[Image attached at: )/.test(lines[end-1])) end--
  const refs = lines.slice(end,refsEnd)
  if (placeholders && placeholders !== refs.length) return raw
  if (refs.some(line => !/^(?:@image:|\[Image attached at: )/.test(line))) return raw
  if (imageParts && refs.length && imageParts !== refs.length) return raw
  const images = Math.max(imageParts, refs.length)
  if (!images) return raw
  while (refs.length && end && lines[end-1] === '') end--
  const body = lines.slice(0,end).join('\n')
  const suffix = raw.slice(body.length)
  const mixed = /^(?:\[User message\]|\[Internal notification, not user input\])\n/.test(body)
  const separator = mixed ? /\n\n(?=\[(?:User message|Internal notification, not user input)\]\n)/ : /\n\n/
  const parts = body.split(separator)
  let next = 1, offset = 0
  const cuts: {start:number;end:number}[] = []
  for (const part of parts) {
    const start = offset
    offset += part.length+2
    if (mixed && !part.startsWith('[User message]\n')) continue
    const match = /(?:^|\n)\[Attached to this message: (image [1-9]\d*(?:, image [1-9]\d*)*)\]$/.exec(part)
    if (!match) continue
    const numbers = match[1].split(', ').map(value => Number(value.slice(6)))
    if (numbers.some(number => number !== next++)) return raw
    let at = start+match.index
    // A caption ending in a newline places the generated line immediately
    // after a blank separator. Remove its one appended newline, not the person's.
    if (at && body[at] === '[') at--
    cuts.push({start:at,end:start+part.length})
  }
  if (!cuts.length || cuts.length > new Set(ids).size || next !== images+1) return raw
  let cleaned = '', last = 0
  for (const cut of cuts) {
    cleaned += body.slice(last,cut.start)
    last = cut.end
  }
  return cleaned+body.slice(last)+suffix
}
