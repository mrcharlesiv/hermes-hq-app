import assert from 'node:assert/strict'
import test from 'node:test'
import { toMessages } from '../src/shared/messages'
import { humanPreview } from '../src/shared/conversationText'
import { frame } from './support/mixed-queue'

// The phone and the watch end a sent message with this line for the model. It is not the person's text.
const picture = { type: 'image_url', image_url: { url: 'data:image/png;base64,abcd' } }
const hint = '\n\n[Image attached at: /srv/demo/one.png]'
const note = '\n\n(Hermes HQ: keep this fictional context separate.)'
const row = (content: unknown, display_metadata: object = { submission_id: 'demo-1' }) =>
  ({ row_kind: 'message' as const, role: 'user' as const, row_id: 7, content, display_metadata })

for (const device of ['iPhone', 'iPad', 'Mac', 'Apple Watch', 'iPhone “Demo phone”', 'Mac "Demo Mac"']) {
  const line = '\n\n[Sent from HQ on ' + device + ']'
  test('the sending device line is not shown: ' + device, () => {
    const plain = toMessages([row('First.\nSecond.' + line)])
    assert.deepEqual(plain.map(m => [m.role, m.text]), [['user', 'First.\nSecond.']])
    // It hides nothing that needs protecting, so Edit and Retry stay.
    assert.equal(plain[0].protectedTurn, toMessages([row('First.\nSecond.')])[0].protectedTurn)
    assert.equal(toMessages([row('First.' + line, { submission_id: 'demo-1', typed_ask: 'First.' + line })])[0].text, 'First.')
    assert.equal(toMessages([row('First.' + line + note)])[0].text, 'First.')
    assert.equal(humanPreview('First.' + line), 'First.')
  })

  test('pictures keep their place without the device line: ' + device, () => {
    for (const caption of ['First.', '']) {
      const text = (caption + line).trimStart() + hint
      for (const content of [text, text + note, [{ type: 'text', text }, picture]]) {
        const shown = toMessages([row(content)])
        assert.equal(shown.length, 1)
        assert.equal(shown[0].text, caption)
        assert.deepEqual(shown[0].files?.map(file => file.path), ['/srv/demo/one.png'])
      }
      const joined = frame([caption + line]) + hint
      const shown = toMessages([row(joined, { submission_id: 'demo-1', submission_ids: ['demo-1'], typed_ask: joined })])
      assert.deepEqual(shown.map(m => m.role), ['user', 'note'])
      assert.equal(shown[0].text, caption)
    }
    // A picture that only travels as a part of the message.
    const bare = toMessages([row([{ type: 'text', text: line.trimStart() }, picture])])
    assert.deepEqual(bare.map(m => m.text), toMessages([row([picture])]).map(m => m.text))
  })
}

test('only the exact last line counts', () => {
  for (const text of ['I wrote [Sent from HQ on iPhone] here\nand more.', '[Sent from HQ on iPhone] first\n\nthen text.',
    'Ends inline [Sent from HQ on iPhone]', 'First.\n\n[Sent from HQ on Android]', 'First.\n\n[Sent from HQ on iPhone] trailing words',
    'First.\n\n[Sent from HQ on iPhone]\n\nMore words.'])
    assert.equal(toMessages([row(text)])[0].text, text)
  const reply = 'Quote:\n\n[Sent from HQ on iPhone]'
  assert.equal(toMessages([{ row_kind: 'message', role: 'assistant', row_id: 8, content: reply }])[0].text, reply)
  // One line is the app's. A second one was in the message.
  const twice = 'Copy this:\n\n[Sent from HQ on iPhone]'
  assert.equal(toMessages([row(twice + '\n\n[Sent from HQ on iPhone]')])[0].text, twice)
})
