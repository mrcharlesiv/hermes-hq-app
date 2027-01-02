import { record } from './identity'
import { cardsFor } from './chatCards'
import { chatOrigin, ordinaryChat } from './sessionVisibility'
import type { DesktopEvent, Message, Thread } from './types'

type ChatEvent = Extract<DesktopEvent, { kind: 'chat' }>
export type TurnAlertMode = 'normal' | 'problems'

function sameExecution(a: Thread, b: Thread) {
  return a.profile === b.profile && a.requested === b.requested && a.sid === b.sid &&
    a.storedId === b.storedId && a.generation === b.generation && a.epoch === b.epoch
}

export function turnAlerts(t: Thread): TurnAlertMode | undefined {
  const scope = t.turn?.alertScope
  if (!t.turn || !scope || !t.running || !t.sid || !t.requested || t.archived || t.cachedAt || t.error ||
      t.profile.startsWith('room:') || !ordinaryChat(chatOrigin(t)) ||
      scope.profile !== t.profile || scope.sid !== t.sid || scope.run !== t.turn.id ||
      scope.generation !== t.generation || scope.epoch !== t.epoch) return
  return t.turn.problemsOnly ? 'problems' : 'normal'
}

export function changeTurnAlerts(t: Thread, expected: Thread, mode: TurnAlertMode): Thread {
  // The scope object survives streaming and edits. Each new start gets a fresh one.
  const current = turnAlerts(t)
  if (!current || current === mode || !t.turn || t.turn.alertScope !== expected.turn?.alertScope ||
      !sameExecution(t, expected) || !turnAlerts(expected)) return t
  return { ...t, turn: { ...t.turn, problemsOnly: mode === 'problems' } }
}

export function forgetTurnAlerts(t: Thread): Thread {
  return t.turn?.alertScope ? { ...t, turn: { ...t.turn, alertScope: undefined, problemsOnly: undefined } } : t
}

export function trackTurnAlerts(old: Thread, next: Thread, ev: ChatEvent): Thread {
  if (next === old || !next.turn || !next.requested) return next
  if (next.turn !== old.turn) {
    // eventIn also creates synthetic IDs for display when the gateway omits the run.
    if (!ev.run || ev.run !== next.turn.id || ev.sid !== next.sid || ev.profile !== next.profile) return next
    // A tool can introduce another message in the same admitted turn.
    if (old.running && old.turn?.alertScope && sameExecution(old, next) &&
        old.turn.id === ev.run && old.turn.alertScope.frameGeneration === ev.generation)
      return { ...next, turn: { ...next.turn, alertScope: old.turn.alertScope, problemsOnly: old.turn.problemsOnly } }
    const alertScope = {
      profile: ev.profile, sid: ev.sid, run: ev.run, generation: next.generation, frameGeneration: ev.generation, epoch: next.epoch,
    }
    return { ...next, turn: { ...next.turn, alertScope } }
  }
  if (next.turn.alertScope && (!sameExecution(old, next) || ev.type === 'turn.interrupted' ||
      (ev.run && ev.run !== next.turn.id)))
    return forgetTurnAlerts(next)
  return next
}

function problem(row: Message) {
  return row.role === 'error' || row.stopped || row.recovery || row.toolFailed || row.outcomeUnavailable ||
    row.outputWarning || row.delivery === 'failed' || row.delivery === 'unknown' ||
    row.update?.failed || row.update?.attention || row.update?.question ||
    cardsFor(row).some(card => ['ask','draft','clarify','order','proactive'].includes(card.kind))
}

function successful(p: ChatEvent['payload']) {
  // Hermes reports complete, older gateways also use completed. OpenClaw sends
  // a separate error event and omits status on a successful final frame.
  if (p.status !== 'complete' && p.status !== 'completed' && !(p.openclaw === true && p.status == null))
    return false
  return !(p.error || p.error_surface || p.failure_reason || p.failed || p.errored || p.is_error ||
    p.warning || p.billing || p.partial || p.paused || p.interrupted || p.unsaved || p.cancelled || p.canceled ||
    (p.outcome && !['completed', 'complete', 'success', 'ok'].includes(String(p.outcome))) ||
    p.saved === false || p.persisted === false || p.success === false || p.display_kind === 'failed_turn' ||
    p.question || p.approval || p.requires_action ||
    (p.persisted_turn != null && record(p.persisted_turn).complete !== true))
}

// Check the pre-reducer choice against the actual new row. Never infer an
// outcome from the answer's text, a timestamp, or the generation alone.
export function quietTurnReply(before: Thread, after: Thread, reply: Message | undefined, ev?: ChatEvent): boolean {
  if (turnAlerts(before) !== 'problems' || !sameExecution(before, after) || after.running ||
      before.prompts.length || after.prompts.length || after.error || after.promptDisconnected || after.held ||
      !reply || reply.role !== 'assistant' || !reply.run || reply.run !== before.turn?.id ||
      reply.pending || reply.commentary || reply.delivery || reply.update || reply.decision ||
      reply.plugin || reply.author || problem(reply) || before.rows.includes(reply) ||
      before.rows.some(row => row.run === reply.run && problem(row)) ||
      after.rows.some(row => row.run === reply.run && problem(row))) return false

  if (ev) return ev.type === 'message.complete' && ev.profile === before.profile && ev.sid === before.sid &&
    ev.run === reply.run && ev.generation === before.turn?.alertScope?.frameGeneration && ev.epoch === before.epoch &&
    successful(ev.payload)

  // A replay gap can span several turns. Only trust a newly committed final
  // row for this exact admission, in the same advancing replay stream.
  if (!before.epoch || before.seq == null || after.seq == null || after.seq <= before.seq ||
      !/^row:\d+$/.test(reply.id) || after.rows.at(-1) !== reply) return false
  const known = new Set(before.rows.map(row => row.id))
  return !known.has(reply.id) && after.rows.every(row => known.has(row.id) || row === reply ||
    (row.run === reply.run && (row.role === 'user' || row.role === 'tool' || row.commentary)))
}
