import assert from 'node:assert/strict'
import test from 'node:test'
import { afterFailedEnable, channelDraftChanged, channelEnableFields, emptyChannelDraft, type ChannelDraft } from '../src/shared/hqChannels'
import { stageMember, teamReview, type HQTeam } from '../src/shared/hqTeam'

const bot = (id: string, name: string) => ({ id, name, model: 'sample', available: true })
const team: HQTeam = {
  revision: 'v1', lead: 'otto', editable: true, members: ['ivy'], bots: [bot('otto', 'Otto'), bot('ivy', 'Ivy'), bot('wren', 'Wren')],
  tasks: [
    { id: 't1', bot: 'ivy', name: 'Ivy', goal: 'Compare beans', status: 'working' },
    { id: 't2', bot: 'ivy', name: 'Ivy', goal: 'Check frost', status: 'review' },
    { id: 't3', bot: 'ivy', name: 'Ivy', goal: 'Old', status: 'done' },
  ],
}
test('team switches stage one change, which undoes itself, and the review names what stops', () => {
  const added = stageMember(team, undefined, 'wren', true)
  assert.deepEqual(added, { base: ['ivy'], members: ['ivy', 'wren'] })
  const swapped = stageMember(team, added, 'ivy', false)!
  assert.deepEqual(swapped.members, ['wren'])
  assert.equal(stageMember(team, stageMember(team, swapped, 'ivy', true), 'wren', false), undefined)
  const review = teamReview(team, swapped)
  assert.deepEqual([review.added, review.removed, review.lead, review.revision], [['Wren'], ['Ivy'], 'Otto', 'v1'])
  assert.deepEqual(review.active.map(t => t.id), ['t1', 't2'])
})

const draft: ChannelDraft = { oauth: true, started: true, fields: {
  senders: ' U111 ', room: '', clientId: '12.34', redirect: 'https://install.example.com/done', token: 'xoxb-fictional',
  appToken: 'xapp-fictional', callback: 'https://install.example.com/done?code=fictional', clientSecret: 'fictional-client',
} }
test('Slack setup sends only the chosen method and keeps the other one’s fields', () => {
  assert.deepEqual(channelEnableFields(draft, 'slack'), { senders: 'U111', room: '', appToken: 'xapp-fictional',
    callback: draft.fields.callback, clientSecret: 'fictional-client' })
  assert.deepEqual(channelEnableFields({ ...draft, oauth: false }, 'slack'),
    { senders: 'U111', room: '', appToken: 'xapp-fictional', token: 'xoxb-fictional' })
})
test('a used Slack sign-in drops its one-use URL and secret, and nothing else', () => {
  assert.equal(afterFailedEnable(draft, true), draft)
  const { callback, clientSecret, ...kept } = draft.fields
  assert.ok(callback && clientSecret)
  assert.deepEqual(afterFailedEnable(draft, false), { oauth: true, started: false, fields: kept })
  const direct = { ...draft, oauth: false }
  assert.equal(afterFailedEnable(direct, false), direct)
  assert.equal(channelDraftChanged(emptyChannelDraft), false)
  assert.equal(channelDraftChanged({ ...emptyChannelDraft, oauth: true, fields: { senders: '' } }), false)
  assert.equal(channelDraftChanged(draft), true)
})
