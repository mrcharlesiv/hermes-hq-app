import assert from 'node:assert/strict'
import test from 'node:test'
import { GatewaySourceBroker, type GatewaySource } from '../electron/gatewaySourceBroker'
import { allGatewayGroups, sharedPins } from '../src/shared/allGatewayList'
import { botCommand, safePresence, type GatewayPresence } from '../src/shared/gateways'

const bot = { profile: 'jasper', name: 'Jasper', unread: 0, working: false }
// Everything a hidden Bot could try to carry into a count, pin or alert.
const loud = { profile: 'moth', name: 'Moth', unread: 7, working: true, attention: 'sid', pinned: true, marked: true, section: 'Work' }
const presence: GatewayPresence = { state: 'online', bots: [bot], hidden: [loud] }

test('hidden Bots travel only with drawings, and carry no unread, work, attention or pin', () => {
  assert.equal(safePresence(presence).hidden, undefined)
  assert.equal(JSON.stringify(safePresence(presence)).includes('moth'), false)
  assert.deepEqual(safePresence(presence, true).hidden, [{ profile: 'moth', name: 'Moth', unread: 0, working: false, section: 'Work' }])
  assert.equal(safePresence({ ...presence, state: 'offline' }, true).hidden, undefined)
})

test('the broker hands hidden Bots only to a live All Gateways view, on rows good for unhiding alone', async () => {
  for (const owner of ['open', 'closed'] as const) {
    const source: GatewaySource = { id: 'studio', name: 'Studio', generation: '1', permissions: '', close() {},
      ...(owner === 'open' ? { presence: () => presence } : {}), read: async () => presence }
    const broker = new GatewaySourceBroker(() => [source])
    let live = false
    broker.start(1, 'view', () => {}, () => live)
    const read = await broker.read('studio')
    // The linked picker, Settings, badges and notifications use these two.
    assert.equal(read.hidden, undefined)
    assert.equal(broker.sections()[0].hidden, undefined)
    assert.equal(JSON.stringify([read, broker.sections()]).includes('moth'), false)
    assert.equal(broker.snapshot(1, 'view')[0].hidden, undefined)
    live = true
    broker.changed()
    await new Promise(resolve => setImmediate(resolve))
    const section = broker.snapshot(1, 'view')[0]
    assert.deepEqual(section.bots.map(b => b.profile), ['jasper'])
    const hidden = section.hidden![0]
    assert.equal(hidden.profile, 'moth')
    assert.throws(() => broker.resolve(1, 'view', hidden.row, 'open'))
    assert.deepEqual(broker.resolve(1, 'view', hidden.row, 'open', true), { id: 'studio', profile: 'moth' })
    assert.throws(() => broker.resolve(1, 'view', section.bots[0].row, 'open', true))
    // Pins and groups are built from `bots`, so a hidden Bot is in neither.
    assert.deepEqual(sharedPins([section]), [])
    assert.deepEqual(allGatewayGroups(section, { sort: 'recent', flat: true })[0].bots.map(b => b.profile), ['jasper'])
  }
})

test('sections follow the saved order, and this window keeps its empty ones', () => {
  const source = { id: '', name: 'This Mac', row: 'r', state: 'online' as const,
    bots: [{ ...bot, row: 'a', section: 'Home' }, { ...bot, profile: 'atlas', row: 'b', section: 'Work' }] }
  const names = (saved: string[], empty?: boolean) => allGatewayGroups(source, { sort: 'recent', flat: false }, saved, empty).map(g => g.name)
  assert.deepEqual(names([]), ['Home', 'Work'])
  assert.deepEqual(names(['Work', 'Studio', 'Home']), ['Work', 'Home'])
  assert.deepEqual(names(['Work', 'Studio', 'Home'], true), ['Work', 'Studio', 'Home'])
})

test('Mark all as read accepts only bounded row tickets, not handles or renderer-supplied sessions', () => {
  for (const forged of [{ kind: 'readAll', profiles: ['jasper'] }, { kind: 'readAll', rows: [1] },
    { kind: 'readAll', rows: Array(501).fill('a') }, { kind: 'readAll', rows: ['a'], members: [] }])
    assert.throws(() => botCommand(forged))
  assert.deepEqual(botCommand({kind:'readAll',rows:['a']}), {kind:'readAll',rows:['a']})
})

test('Mark all as read: changing just the second session retires its menu ticket', () => {
  let second = 'b1'
  const source: GatewaySource = {id:'studio', name:'Studio',generation:'1',permissions:'', close(){},
    mainSession: id => id === 'jasper' ? 'a1' : second,
    presence: () => ({state:'online',bots:[bot, {...bot,profile:'moth'}]}), read:async()=>presence}
  const broker = new GatewaySourceBroker(() => [source])
  broker.start(1,'view',()=>{},()=>true)
  const before = broker.snapshot(1,'view')[0].bots.map(b=>b.row)
  second = 'b2'
  broker.changed('studio')
  const after = broker.snapshot(1,'view')[0].bots.map(b=>b.row)
  assert.equal(after[0],before[0])
  assert.notEqual(after[1],before[1])
  assert.deepEqual(broker.readMembers(1,'view','studio',before,'owner'),
    [{profile:'jasper',session:'a1',account:'owner'}])
  second = 'b3' // a newer roster arrived even before the next publication
  assert.deepEqual(broker.readMembers(1,'view','studio',after,'owner').map(m=>m.profile), ['jasper'])
})
