import { goalStep } from './commandPlan'
import { uiText } from './localization'
import type { Chunk } from './chat-steps'
import type { Message } from './types'

function objective(text: string) {
  const input = /^\/goal\s+([\s\S]+)$/.exec(text)?.[1].trim()
  if (!input) return
  if (/^--\s/.test(input)) return input.slice(2).trim() || undefined
  if (goalStep(input) !== 'set' || /^(?:draft(?:\s|$)|help$|-)/i.test(input)) return
  return input
}

function receipt(m: Message) {
  if (m.role !== 'note' || m.result || m.update?.attention || m.update?.failed) return
  if (
    m.update &&
    (m.update.kind !== 'command' || !/^(?:\/?goal(?:\s|$)|Command result$)/i.test(m.update.title))
  )
    return
  const match = /^(?:slash:\/goal\n)?(?:⊙ )?Goal set(?: \(([1-9]\d*)-turn budget\))?:\s*/.exec(m.text)
  if (!match || match[0].length === m.text.length) return
  const turns = match[1]
  const title = !turns
    ? uiText('Goal')
    : turns === '1'
      ? uiText('Goal · Up to 1 turn')
      : uiText('Goal · Up to %@ turns').replace('%@', turns)
  return { title, body: m.text.slice(match[0].length) }
}

function echoes(body: string, words: string) {
  if (body === words) return true
  if (!words || !body.startsWith(words + '\n')) return false
  return body
    .slice(words.length + 1)
    .split('\n')
    .every(
      (line) =>
        !line ||
        line ===
          "I'll keep working until the goal is done, you pause/clear it, or the budget is exhausted." ||
        line === 'Controls: /goal status · /goal pause · /goal resume · /goal clear' ||
        line ===
          'After each turn, a judge model checks if the goal is done. Hermes keeps working until it is, you pause/clear it, or the budget is exhausted. Use /goal status, /goal show, /goal pause, /goal resume, /goal clear.',
    )
}

// Change only the displayed groups. Keep every original row and the exact
// command available for search, copy, reply and history reconciliation.
export function presentGoals(groups: Chunk[]) {
  const visible: Chunk[] = []
  let pending: ReturnType<typeof receipt>
  for (const group of groups) {
    const m = group.message
    const previous = pending
    pending = m && !group.saved?.length ? receipt(m) : undefined
    if (m?.role === 'user' && !m.author && !m.files?.length && !m.isVoiceMemo && !m.voiceTitle) {
      const words = objective(m.text)
      const paired = previous && echoes(previous.body, words ?? m.text)
      if (paired || words) {
        if (paired) visible.pop()
        visible.push({ ...group, goal: { title: paired ? previous.title : uiText('Goal'), text: words ?? m.text } })
        continue
      }
    }
    if (m && pending) {
      const update = { ...m.update, kind: 'command' as const, title: pending.title }
      visible.push({ ...group, message: { ...m, update } })
    } else visible.push(group)
  }
  return visible
}
