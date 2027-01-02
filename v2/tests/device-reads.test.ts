import assert from 'node:assert/strict'
import { test } from 'node:test'
import { DeviceReads, type DeviceRead } from '../electron/deviceReads'
import type { GatewayMarker, GatewayPresence } from '../src/shared/gateways'
const read: DeviceRead = { account: 'garden-account', profile: 'jasper', sid: 'same-chat', through: 5000, at: 8000 }
function fixture() {
  let saved: unknown
  const file = { read: () => saved, save: (rows: DeviceRead[]) => { saved = structuredClone(rows) } }
  return { file, reads: new DeviceReads(file) }
}
const presence = (side: string[] = [], muted = false): GatewayPresence => ({ state: 'online', bots: [
  { profile: 'jasper', name: 'Jasper', unread: 1, working: false, marked: true, unreadChats: side, ...(muted ? { muted: 'forever' as const } : {}) },
  { profile: 'scout', name: 'Scout', unread: 1, working: false },
] })
const marks = (patch: Partial<GatewayMarker> = {}) => new Map([['jasper', { profile: 'jasper', through: 1000,
  mutedUntil: 0, unread: true, session: 'same-chat', activity: 5000, ...patch }]])
test('device reads survive a restart and isolate account, Bot, session and next reply', () => {
  const f = fixture()
  f.reads.note(read)
  const restarted = new DeviceReads(f.file)
  assert.equal(restarted.covers(read.account, read.profile, read.sid, 5000), true)
  for (const [account, profile, sid, at] of [
    ['other-account', 'jasper', 'same-chat', 5000],
    [read.account, 'scout', 'same-chat', 5000],
    [read.account, 'jasper', 'new-chat', 5000],
    [read.account, 'jasper', 'same-chat', 5001],
  ] as const) assert.equal(restarted.covers(account, profile, sid, at), false)
  assert.equal(restarted.project(read.account, presence(), marks()).bots[0].unread, 0)
  assert.equal(restarted.project(read.account, presence(), marks()).bots[1].unread, 1)
})
test('a newer reply or manual unread survives; a real unread side chat keeps the Bot dot', () => {
  const { reads } = fixture()
  reads.note(read)
  for (const patch of [{ activity: 5001 }, { manualAt: 8001 }, { session: 'new-chat' }])
    assert.equal(reads.project(read.account, presence(), marks(patch)).bots[0].unread, 1)
  assert.equal(reads.project(read.account, presence(['notes']), marks()).bots[0].unread, 1)
  assert.equal(reads.project(read.account, presence(['notes'], true), marks()).bots[0].unread, 0)
  assert.equal(reads.project('other-account', presence(), marks()).bots[0].unread, 1)
  reads.note({ ...read, at: 9000 })
  assert.equal(reads.project(read.account, presence(), marks({ manualAt: 8001 })).bots[0].unread, 0)
})
test('an old receipt never lights a later reply that the own window has read', () => {
  const { reads } = fixture()
  reads.note({ ...read, reply: 'row:1' })
  const quiet = presence()
  Object.assign(quiet.bots[0], { unread: 0, marked: false })
  const dot = (patch: Partial<GatewayMarker>) => reads.project(read.account, quiet, marks({ activity: 9000, reply: 'row:2', ...patch })).bots[0].unread
  assert.equal(dot({ through: 9500, unread: false }), 0)
  assert.equal(dot({ through: 5000, unread: false }), 1)
  assert.equal(dot({ through: 9500, unread: true }), 1)
  // A reply only the linked chat has shown: the own window's clock says nothing about it.
  const early = fixture().reads
  early.note({ ...read, reply: 'row:1' })
  early.observe(read.account, read.profile, read.sid, 9200, true, 'row:3')
  assert.equal(early.project(read.account, quiet, marks({ activity: 9000, reply: 'row:2', through: 9500, unread: false })).bots[0].unread, 1)
  // The same, already past the own window's time.
  reads.observe(read.account, read.profile, read.sid, 12000, true, 'row:3')
  assert.equal(dot({ through: 9500, unread: false }), 1)
})
test('side reads project independently of main and survive only until a later side event', () => {
  const { reads } = fixture()
  reads.note({ ...read, sid: 'notes', main: false })
  const markers = marks({ unread: false, sides: [{ sid: 'notes', at: 7000, activity: 5000 }] })
  assert.equal(reads.project(read.account, presence(['notes']), markers).bots[0].unread, 0)
  assert.equal(reads.project(read.account, presence(['notes']), marks({ unread: true, sides: markers.get('jasper')!.sides })).bots[0].unread, 1)
  assert.equal(reads.project(read.account, presence(['notes']), marks({ unread: false, sides: [{ sid: 'notes', at: 9000 }] })).bots[0].unread, 1)
})
test('matching reply identity reconciles receive-time skew but never a later reply or a manual mark', () => {
  const { reads } = fixture()
  reads.note({ ...read, reply: 'message.complete-turn-1-2' })
  reads.observe(read.account, read.profile, read.sid, 5010, true, 'message.complete-turn-1-2')
  assert.equal(reads.project(read.account, presence(), marks({ activity: 5020, reply: 'message.complete-turn-1-2' })).bots[0].unread, 0)
  assert.equal(reads.project(read.account, presence(), marks({ activity: 5020, reply: 'message.complete-turn-1-2', manualAt: 9000 })).bots[0].unread, 1)
  reads.observe(read.account, read.profile, read.sid, 5021, true, 'message.complete-turn-2-4')
  assert.equal(reads.project(read.account, presence(), marks({ activity: 5020, reply: 'message.complete-turn-1-2' })).bots[0].unread, 1)
})
test('side read identity never bypasses a later manual unread', () => {
  const { reads } = fixture()
  reads.note({ ...read, sid: 'notes', main: false, reply: 'row:8' })
  reads.observe(read.account, read.profile, 'notes', 5010, false, 'row:8')
  const sides = [{ sid: 'notes', at: 8001, activity: 5010, reply: 'row:8' }]
  assert.equal(reads.project(read.account, presence(['notes']), marks({ unread: false, sides })).bots[0].unread, 0)
  assert.equal(reads.project(read.account, presence(['notes']), marks({ unread: false, sides: [{ ...sides[0], manualAt: 8001 }] })).bots[0].unread, 1)
})
test('device read projection updates the closed-gateway Dock input without another roster read', async t => {
  const { BackgroundGateways } = await import('../electron/backgroundGateways')
  const { reads } = fixture()
  let requests = 0, changes = 0
  const background = new BackgroundGateways(() => () => { throw Error('Unexpected connection') }, () => { changes++ },
    () => ({ read: async () => { requests++; return presence() }, close() {} }))
  t.after(() => background.quit())
  background.option('garden', true)
  background.closed('garden', [...marks().values()])
  await background.refresh('garden')
  assert.equal(background.unread, 2)
  reads.note({ ...read, main: true, reply: 'row:8' })
  const report = () => background.report('garden', reads.project(read.account, presence(), marks()))
  report()
  assert.equal(background.unread, 1)
  reads.observe(read.account, read.profile, read.sid, 6000, true, 'row:9')
  report()
  assert.equal(background.unread, 2)
  reads.note({ ...read, main: true, through: 6000, at: 9000, reply: 'row:9' })
  report()
  assert.equal(background.unread, 1)
  assert.equal(requests, 1)
  assert.equal(changes, 4)
})

test('older read completions cannot shrink a later watermark', () => {
  const { reads } = fixture()
  reads.note({ ...read, through: 6000 })
  reads.note({ ...read, through: 4000, at: 7000 })
  assert.equal(reads.get(read.account, read.profile, read.sid)?.through, 6000)
})
