import assert from 'node:assert/strict'
import test from 'node:test'
import { chunks } from '../src/shared/chat-steps'
import { toMessages } from '../src/shared/messages'
import type { Message } from '../src/shared/types'

const words = 'Plan a garden.\nLeave room for sunflowers.'
const command = '/goal ' + words
const output =
  '⊙ Goal set (250-turn budget): ' +
  words +
  '\n' +
  "I'll keep working until the goal is done, you pause/clear it, or the budget is exhausted.\n" +
  'Controls: /goal status · /goal pause · /goal resume · /goal clear\n' +
  'After each turn, a judge model checks if the goal is done. Hermes keeps working until it is, you pause/clear it, or the budget is exhausted. Use /goal status, /goal show, /goal pause, /goal resume, /goal clear.'
const show = (messages: Message[], reveal = false) =>
  chunks(messages, true, undefined, { hermesGoals: true, reveal }).groups
const sent: Message = { role: 'user', text: command, id: 'request', time: 12 }
const notice: Message = { role: 'note', text: output, id: 'notice', time: 11 }

test('a saved goal shows its budget and public objective once and remains searchable', () => {
  const messages = toMessages([
    {
      role: 'system',
      row_id: 1,
      display_kind: 'command_result',
      display_metadata: { command: '/goal', output },
    },
    { role: 'user', row_id: 2, content: 'Prepared prompt', display_content: command },
  ])
  const groups = show(messages)
  assert.equal(groups.length, 1)
  assert.deepEqual(groups[0].goal, { title: 'Goal · Up to 250 turns', text: words })
  assert.equal(groups[0].message?.text, command)
  assert.equal(show(messages, true).length, 2)
  assert.equal(show(messages, true)[0].message?.text, output)
  assert.equal(JSON.stringify(groups).includes('Prepared prompt'), false)
  assert.deepEqual(show([sent])[0].goal, { title: 'Goal', text: words })
  assert.deepEqual(show([notice, { ...sent, text: words }])[0].goal, groups[0].goal)
  assert.equal(show([{ ...notice, text: '⊙ Goal set: ' + words }, sent])[0].goal?.title, 'Goal')
})

test('extra details, errors, controls, other engines and literal examples stay available', () => {
  const contract = { ...notice, text: output + '\nCompletion contract:\nCheck the forecast.' }
  assert.equal(show([contract, sent])[0].message?.text, contract.text)
  const warning = { ...notice, text: output + ' Check the connection before continuing.' }
  assert.equal(show([warning, sent])[0].message?.text, warning.text)
  assert.equal(show([notice, { ...sent, text: 'Unrelated' }]).length, 2)
  assert.equal(show([notice])[0].message?.update?.title, 'Goal · Up to 250 turns')
  assert.equal(chunks([notice, sent], true).groups[1].goal, undefined)
  for (const text of [
    '/goal',
    '/goal status',
    '/goal show',
    '/goal pause',
    '/goal help',
    '/goal clear',
    '/goal gate list',
    '/goal subgoals',
    '/goal add a step',
    '/goal remove 1',
    '/goal continue now',
    '/goal resume',
    'Try /goal today',
    '/goalpost today',
  ]) {
    assert.equal(show([{ ...sent, text }])[0].goal, undefined)
  }
  assert.equal(show([{ ...sent, text: '/goal -- pause for a break' }])[0].goal?.text, 'pause for a break')
  assert.equal(
    show([{ ...sent, text: '/goal Help me plan a garden' }])[0].goal?.text,
    'Help me plan a garden',
  )
  for (const text of ['Invalid goal', 'error: Goal set failed', 'Goal paused', 'Goal resumed']) {
    const row = { ...notice, text }
    assert.deepEqual(show([row])[0].message, row)
  }
})
