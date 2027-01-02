import test from 'node:test'
import assert from 'node:assert/strict'
import { allGatewayBotPreview } from '../src/shared/chatPreview'

test('All Gateways roster fallback ends at a verified transcript, including empty', () => {
  const bot = { preview: '', rosterPreview: 'The **proofs** are ready.' }
  assert.equal(allGatewayBotPreview(bot), 'The proofs are ready.')
  assert.equal(allGatewayBotPreview({ ...bot, previewRead: true }), '')
  assert.equal(allGatewayBotPreview({ ...bot, preview: 'A newer reply.' }), 'A newer reply.')
  assert.equal(allGatewayBotPreview({ ...bot, previewRead: true, preview: 'A newer reply.' }), 'A newer reply.')
})

test('All Gateways fallback applies the same quiet roster filters as closed sources', () => {
  for (const rosterPreview of ['[SILENT]', "Message from agent 'orbit': just between Bots", 'Nothing to report — this run was silent']) {
    assert.equal(allGatewayBotPreview({ preview: '', rosterPreview }), '')
  }
})
