import assert from 'node:assert/strict'
import test from 'node:test'
import { emptyThread, eventIn } from '../src/shared/messages'
import { eventNotice, type NotificationPrefs } from '../src/shared/notifications'
import { changeTurnAlerts, forgetTurnAlerts, quietTurnReply, trackTurnAlerts, turnAlerts } from '../src/shared/turnAlerts'
import type { DesktopEvent, Message, Thread } from '../src/shared/types'

type Frame = Extract<DesktopEvent, { kind: 'chat' }>
function frame(type: string, seq: number, payload: Frame['payload'] = {}): Frame {
  return { kind: 'chat', profile: 'atlas', sid: 'side', generation: 2, epoch: 'one', run: 'r', type, seq, payload }
}
const apply = (t: Thread, e: Frame) => trackTurnAlerts(t, eventIn(t, e, 1000), e)
const side = { ...emptyThread('atlas', 'side'), sid: 'side' }
const start = () => apply(side, frame('message.start', 1))
const choose = (t: Thread) => changeTurnAlerts(t, t, 'problems')
const done = frame('message.complete', 3, { text: 'Did the error check pass?', status: 'complete' })
function quiet(t: Thread, e = done) {
  const next = apply(t, e)
  return quietTurnReply(t, next, next.rows.at(-1), e)
}

test('only an identified live side turn can change alerts, including while streaming', () => {
  const t = start()
  assert.equal(turnAlerts(t), 'normal')
  assert.equal(quiet(t), false)
  for (const other of [side, { ...t, requested: undefined }, { ...t, running: false },
    { ...t, source: 'cron' }, { ...t, profile: 'room:a' },
    apply(side, { ...frame('message.start', 1), run: undefined })]) {
    assert.equal(turnAlerts(other), undefined)
    assert.equal(choose(other), other)
  }
  const streaming = apply(t, frame('message.delta', 2, { text: 'Did' }))
  const selected = changeTurnAlerts(streaming, t, 'problems')
  assert.equal(turnAlerts(selected), 'problems')
  assert.equal(quiet(selected), true)
  assert.equal(quiet(changeTurnAlerts(selected, t, 'normal')), false)
  assert.equal(turnAlerts(apply(selected, done)), undefined)
})

test('stale controls, replayed events, a new admission and reconnects cannot transfer a choice', () => {
  const t = choose(start())
  assert.equal(apply(t, { ...done, seq: 1 }), t)
  const resumed = apply(t, frame('message.start', 2))
  assert.equal(turnAlerts(resumed), 'problems')
  const next = apply(t, { ...frame('message.start', 2), run: 'new' })
  assert.equal(turnAlerts(next), 'normal')
  assert.equal(changeTurnAlerts(next, t, 'problems'), next)
  assert.equal(quiet(next), false)
  const detached = forgetTurnAlerts(t)
  assert.equal(choose(detached), detached)
  assert.equal(quiet(detached), false)
  for (const fields of [{ profile: 'other' }, { sid: 'elsewhere' }, { generation: 3 }, { epoch: 'two' }, { run: 'other' }, { run: undefined }])
    assert.equal(quiet(t, { ...done, ...fields }), false)
  for (const fields of [{ profile: 'other' }, { sid: 'elsewhere' }, { generation: 3 }, { epoch: 'two' }]) {
    const other = { ...t, ...fields }
    assert.equal(changeTurnAlerts(other, t, 'normal'), other)
  }
})

test('only structured success is quiet, regardless of the reply wording', () => {
  const t = choose(start())
  assert.equal(quiet(t), true)
  assert.equal(quiet(t, { ...done, payload: { text: 'Done', openclaw: true } }), true)
  assert.equal(quiet(t, { ...done, payload: { text: 'Done', status: 'completed' } }), true)
  for (const status of ['interrupted', 'error', 'errored', 'unsaved', 'failed', 'unknown'])
    assert.equal(quiet(t, { ...done, payload: { ...done.payload, status } }), false, status)
  for (const flags of [{ error: 'failed' }, { failure_reason: 'failed' }, { error_surface: {} },
    { partial: true }, { paused: true }, { unsaved: true }, { saved: false }, { persisted_turn: { complete: false } },
    { display_kind: 'failed_turn' }, { question: true }, { approval: true }])
    assert.equal(quiet(t, { ...done, payload: { ...done.payload, ...flags } }), false)
  const failed = apply(t, frame('tool.complete', 2, { name: 'check', is_error: true }))
  assert.equal(quiet(failed), false)
  assert.equal(quiet(t, { ...done, type: 'error' }), false)
})

test('questions and approvals retain their ordinary notification and mute rules', () => {
  const t = choose(start())
  const prefs: NotificationPrefs = {
    notifications: true, showBody: false, muted: [], muteUntil: {}, disabledAlerts: [], approvalActions: false,
  }
  for (const type of ['approval.request', 'clarify.request']) {
    const request = frame(type, 2, { prompt_id: 'q', question: 'Which one?' })
    const waiting = apply(t, request)
    assert.equal(waiting.prompts.length, 1)
    assert.equal(quietTurnReply(t, waiting, undefined, request), false)
    assert.equal(quiet(waiting), false)
    const category = type === 'approval.request' ? 'approvals' : 'questions'
    const notice = eventNotice(request, waiting, prefs, 'Atlas', '')
    assert.equal(notice?.category, category)
    // Bot mutes cover routine replies. A request that needs an answer still
    // alerts unless the person disabled that category or all notifications.
    assert.deepEqual(eventNotice(request, waiting, { ...prefs, muted: ['atlas'] }, 'Atlas', ''), notice)
    assert.equal(eventNotice(request, waiting, { ...prefs, disabledAlerts: [category] }, 'Atlas', ''), undefined)
    assert.equal(eventNotice(request, waiting, { ...prefs, notifications: false }, 'Atlas', ''), undefined)
  }
})

test('recovery needs one new durable answer for the same run and an advancing replay stream', () => {
  const t = choose(start())
  const row: Message = { id: 'row:8', time: 2000, role: 'assistant', run: 'r', text: 'Done' }
  const after: Thread = { ...t, turn: undefined, running: false, seq: 4, rows: [row] }
  assert.equal(quietTurnReply(t, after, row), true)
  for (const patch of [{ seq: 1 }, { epoch: 'new' }, { generation: 3 }, { running: true },
    { rows: [{ ...row, id: 'row:7', run: 'another' }, row] }])
    assert.equal(quietTurnReply(t, { ...after, ...patch }, row), false)
  for (const patch of [{ run: undefined }, { run: 'other' }, { id: 'live' }, { stopped: true },
    { role: 'error' as const }, { update: { title: 'Review', kind: 'side' as const, question: true } }]) {
    const other = { ...row, ...patch }
    assert.equal(quietTurnReply(t, { ...after, rows: [other] }, other), false)
  }
})
