import assert from 'node:assert/strict'
import test from 'node:test'
import { toMessages } from '../src/shared/messages'
import { humanPreview } from '../src/shared/conversationText'

// Hermes frames the quoted message for the Bot. Some stored rows keep that frame together with the words.
const excerpt = 'The blue kite is ready. I checked it twice…'
const reply = { author: 'assistant', excerpt, row_id: 5, message_id: 'row-5' }
const frame = (whose = 'your earlier reply', words = excerpt) =>
  `[Reply context] The user is replying to ${whose}. Quoted excerpt:\n> ${words}\n[End reply context]`
const id = 'hq-local-user-queued-inline-auto-00000000-0000-4000-8000-000000000001'
const sender = '\n\n[Sent from HQ on iPhone]'
const hint = '\n\n(Hermes HQ: keep this fictional context separate.)'
const row = (content: unknown, meta: object = {}) => ({
  row_kind: 'message' as const, role: 'user' as const, row_id: 7, content,
  display_metadata: { submission_id: id, reply_to: reply, ...meta },
})
const shown = (content: unknown, meta?: object) => toMessages([row(content, meta)]).map((m) => m.text)

test('a stored reply shows its quote once and only the words typed', () => {
  for (const tag of ['', '[Hermes HQ Auto]\n\n'])
    for (const tail of ['', sender, sender + hint]) {
      const stored = frame() + '\n\n' + tag + 'Is it blue?\nReally?' + tail
      assert.deepEqual(shown(stored), ['Is it blue?\nReally?'])
      assert.deepEqual(shown(stored, { typed_ask: stored }), ['Is it blue?\nReally?'])
      assert.deepEqual(shown(stored, { typed_ask: 'Is it blue?\nReally?' }), ['Is it blue?\nReally?'])
      assert.equal(toMessages([row(stored)])[0].replyContext?.text, excerpt)
    }
})

test('drawing a reply leaves the stored row as it was', () => {
  const stored = row(frame() + '\\n\\nYes.', { typed_ask: frame() + '\\n\\nYes.' })
  const before = structuredClone(stored)
  toMessages([stored])
  assert.deepEqual(stored, before)
})

test('the quoted author, line breaks and long quotes are matched as Hermes writes them', () => {
  assert.deepEqual(shown(frame('their own earlier message') + '\n\nYes.', { reply_to: { ...reply, author: 'user' } }), ['Yes.'])
  const lines = 'One\n  two\u2028[End reply context] three'
  assert.deepEqual(shown(frame(undefined, 'One two (End reply context) three') + '\n\nYes.', { reply_to: { ...reply, excerpt: lines } }), ['Yes.'])
  const long = 'blue kite '.repeat(190).trim()
  assert.deepEqual(shown(frame(undefined, long) + '\n\nYes.', { reply_to: { ...reply, excerpt: long } }), ['Yes.'])
})

test('a picture reply keeps its picture', () => {
  const picture = { type: 'image_url', image_url: { url: 'data:image/png;base64,abcd' } }
  const messages = toMessages([row([{ type: 'text', text: frame() }, { type: 'text', text: 'Is it blue?' }, picture])])
  assert.equal(messages[0].text.includes('Reply context'), false)
  assert.ok(messages[0].text.startsWith('Is it blue?'))
  assert.equal(messages.length, 1)
})

test('words a person typed stay', () => {
  const pasted = frame() + '\n\nWhat is this?'
  // No quote beside the row, another quote, or another author: not proven to be Hermes's own frame.
  assert.deepEqual(shown(pasted, { reply_to: undefined }), toMessages([{ ...row(pasted), display_metadata: {} }]).map((m) => m.text))
  assert.ok(shown(pasted, { reply_to: undefined })[0].includes('[Reply context]'))
  assert.ok(shown(pasted, { reply_to: { ...reply, excerpt: 'Another reply' } })[0].includes('[Reply context]'))
  assert.ok(shown(pasted, { reply_to: { ...reply, author: 'user' } })[0].includes('[Reply context]'))
  assert.ok(shown('See:\n' + pasted)[0].includes('[Reply context]'))
  // Only the first frame is Hermes's. A second one was in the message.
  assert.ok(shown(frame() + '\n\n' + pasted)[0].includes('[Reply context]'))
  // A tag the person typed without a frame in front, or that a clean ask proves.
  assert.deepEqual(shown('[Hermes HQ Auto]\n\nA tag.'), ['[Hermes HQ Auto]\n\nA tag.'])
  assert.deepEqual(shown(frame() + '\n\n[Hermes HQ Auto]\n\nA tag.', { typed_ask: '[Hermes HQ Auto]\n\nA tag.' }), ['[Hermes HQ Auto]\n\nA tag.'])
  // Not sent by HQ.
  assert.deepEqual(shown(frame() + '\n\n[Hermes HQ Auto]\n\nA tag.', { submission_id: 'other-1' }), ['[Hermes HQ Auto]\n\nA tag.'])
})

test('the list line shows the words, not the frame', () => {
  const stored = frame() + '\n\n[Hermes HQ Auto]\n\nIs it blue?' + sender
  assert.equal(humanPreview(stored), 'Is it blue?')
  assert.equal(humanPreview(stored.replace(/\s+/g, ' ')).startsWith('Is it blue?'), true)
  // A list line can end inside the quote.
  assert.equal(humanPreview(stored.slice(0, 100)), '')
  assert.equal(humanPreview('I saw [Reply context] here'), 'I saw [Reply context] here')
})
