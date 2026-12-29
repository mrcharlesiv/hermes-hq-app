import { keyFor } from './identity'

// A lookup target and a particular unfinished conversation are different
// things. Only the single-composer projection is understood by old builds.
export type Target = { project: string } | { parent: string; anchor: string; additional: string }
const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i
export function unsentKey(profile: string, target: Target, id = '') {
  const parts = 'project' in target ? [id,target.project] : [id,target.parent,target.anchor,target.additional]
  return keyFor(profile, ('project' in target ? 'draft-' : 'reply-') + 'v2:' + encodeURIComponent(JSON.stringify(parts)))
}
type Unsent = { profile: string; target: Target; id: string }
// The chat list asks for the same allocation on every render while someone types.
let last: { key: string; entry?: Readonly<Unsent> } | undefined
export function unsent(key: string): Readonly<Unsent> | undefined {
  const cut = key.indexOf('::')
  if (cut < 1) return
  const profile = key.slice(0,cut), suffix = key.slice(cut+2)
  if (!/^(draft|reply)-v2:/.test(suffix)) return
  // Only an allocation is parsed, so other keys leave the last one in place.
  if (last?.key !== key) last = { key, entry: parse(key, profile, suffix) }
  return last.entry
}
function parse(key: string, profile: string, suffix: string): Unsent | undefined {
  try {
    const parts = JSON.parse(decodeURIComponent(suffix.slice(9)))
    if (!Array.isArray(parts) || !parts.every(p => typeof p === 'string' && !/[\x00-\x1f]/.test(p))) return
    const [id, first, anchor, additional] = parts as string[]
    if (id !== '' && !uuid.test(id)) return
    const target: Target = parts.length === 2 ? { project: first } : { parent: first, anchor, additional }
    if ('parent' in target && (!first || !anchor || typeof additional !== 'string')) return
    if (unsentKey(profile,target,id) === key) return { profile, target, id }
  } catch { /* Not an allocation. */ }
}
export const newRoute = (profile: string, project = '') =>
  keyFor(profile, project ? 'draft-project-' + encodeURIComponent(project) : 'draft-new')

// Only row:N and row:N-UUID were ever emitted by openReply. Require a
// unique canonical round trip; arbitrary old delimiter strings stay opaque.
export function releasedTarget(key: string): Target | undefined {
  const cut = key.indexOf('::')
  if (cut < 1) return
  const suffix = key.slice(cut+2)
  if (suffix === 'draft-new') return { project: '' }
  if (suffix.startsWith('draft-project-')) {
    try {
      const project = decodeURIComponent(suffix.slice(14))
      if (newRoute(key.slice(0,cut),project) === key) return { project }
    } catch { /* Leave malformed aliases alone. */ }
  }
  if (!suffix.startsWith('reply-') || suffix.split('-row:').length !== 2) return
  const match = /^reply-(.+)-(row:[1-9]\d*)(?:-(.+))?$/.exec(suffix)
  if (match && (!match[3] || uuid.test(match[3])))
    return { parent: match[1], anchor: match[2], additional: match[3] ?? '' }
}
export function releaseRoute(key: string) {
  const draft = unsent(key)
  if (!draft) return
  const { profile,target } = draft
  if ('project' in target) return newRoute(profile,target.project)
  const { parent, anchor, additional } = target
  const route = keyFor(profile, 'reply-' + parent + '-' + anchor + (additional ? '-' + additional : ''))
  if (JSON.stringify(releasedTarget(route)) === JSON.stringify(target)) return route
}
export function sameDraft(key: string, profile: string, project = '') {
  const entry = unsent(key)
  return entry ? !!entry.id && entry.profile === profile && 'project' in entry.target && entry.target.project === project
    : key === newRoute(profile,project)
}
