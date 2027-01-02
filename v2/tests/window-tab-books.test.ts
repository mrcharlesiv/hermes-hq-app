import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test, { type TestContext } from 'node:test'
import { GatewayTabs } from '../electron/gatewayTabs'
import type { GatewayTabRequest, GatewayTabSnapshot } from '../src/shared/gatewayTabs'
import type { RemoteGatewayState } from '../src/shared/types'
import type { WindowTab } from '../src/shared/windowTabs'

// Invented gateways. Both carry a Bot with the same handle.
const studio = { id: 'studio', name: 'Studio', base: 'https://studio.test' }
const home = { gateway: '', profile: 'jasper', title: 'Jasper' }
const away = { ...home, gateway: studio.id }
const homeChat = { ...home, sid: 'proofs', title: 'Home proofs' }
const awayChat = { ...away, sid: 'proofs', title: 'Studio proofs' }
const none = { history: [], index: -1 }

function fixture(t: TestContext) {
  const root = mkdtempSync(join(tmpdir(), 'hqbot-window-books-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const cipher = {
    isEncryptionAvailable: () => true,
    encryptString: (text: string) => Buffer.from(text).reverse(),
    decryptString: (bytes: Buffer) => Buffer.from(bytes).reverse().toString(),
  }
  const directory: RemoteGatewayState = { active: '', gateways: [{ ...studio }] }
  const events: GatewayTabSnapshot[] = []
  const start = () => new GatewayTabs(root, cipher, () => directory, (s) => events.push(s))
  const file = join(root, 'gateway-tabs.bin')
  const read = () => JSON.parse(cipher.decryptString(readFileSync(file)))
  const write = (value: unknown) => writeFileSync(file, cipher.encryptString(JSON.stringify(value)))
  return { directory, start, events, read, write, cipher }
}

const at = (tabs: GatewayTabs, id: string) => tabs.request(id, {})
const put = (tabs: GatewayTabs, id: string, list: WindowTab[], history = none.history as GatewayTabSnapshot['history']) =>
  tabs.request(id, { revision: at(tabs, id).revision, tabs: list, history, index: history.length - 1 })
const status = (tabs: GatewayTabs, id: string, list: object[]) =>
  tabs.request(id, { status: list } as unknown as GatewayTabRequest)
const names = (s: GatewayTabSnapshot) => s.tabs.map((t) => [t.gateway, t.profile, t.sid ?? null])
const ready = (t: TestContext) => {
  const f = fixture(t)
  const tabs = f.start()
  tabs.request('', { enabled: true })
  return { ...f, tabs }
}

test('confirmed Bot loss retires saved pins and routes across hidden books, including stale updates', t=>{
  const {tabs,start}=ready(t)
  const pin={...awayChat,pinned:true}, room={...away,profile:'room:group'}
  tabs.request('',{presentation:true})
  put(tabs,'',[homeChat,pin,room],[awayChat,homeChat])
  const stale=put(tabs,'studio',[pin],[pin])
  tabs.request('',{presentation:false})
  // Complete membership includes hidden Bots; a Bot going hidden isn't removal.
  tabs.reconcileRoster('studio',new Set(['jasper','atlas']))
  assert.equal(at(tabs,'studio').tabs.length,1)
  tabs.reconcileRoster('studio',new Set(['atlas']))
  const staleWrite=()=>tabs.request('studio',{revision:stale.revision,tabs:[pin],history:[pin],index:0})
  assert.equal(staleWrite().conflict,true)
  assert.deepEqual(at(tabs,'studio').history,[])
  put(tabs,'studio',[pin],[pin]) // even a rebase while the Bot is absent
  tabs.reconcileRoster('studio',new Set(['jasper','atlas']))
  assert.equal(staleWrite().conflict,true)
  const restored=start()
  assert.deepEqual(at(restored,'studio').tabs,[])
  assert.deepEqual(names(restored.request('',{presentation:true})),[['studio','room:group',null],['','jasper','proofs']])
  assert.equal(put(restored,'studio',[away]).tabs[0].pinned,undefined)
})

test('two gateway windows keep separate tabs, pins, order and history', (t) => {
  const { tabs, events, start } = ready(t)
  put(tabs, '', [home, homeChat], [home, homeChat])
  events.length = 0
  put(tabs, 'studio', [away, awayChat], [away, awayChat])
  assert.equal(events.length, 0, 'the other window is not told about tabs it does not hold')
  const before = at(tabs, '')
  put(tabs, 'studio', [{ ...awayChat, pinned: true }, away], [away])
  put(tabs, 'studio', [{ ...awayChat, pinned: true }], [away, awayChat])
  put(tabs, 'studio', [], [])
  assert.deepEqual(at(tabs, ''), before)
  put(tabs, 'studio', [{ ...awayChat, pinned: true }, away], [away, awayChat])
  const restored = start()
  assert.deepEqual(names(at(restored, '')), [['', 'jasper', null], ['', 'jasper', 'proofs']])
  // The pinned chat leads its window's strip.
  assert.deepEqual(names(at(restored, 'studio')), [['studio', 'jasper', 'proofs'], ['studio', 'jasper', null]])
  assert.equal(at(restored, 'studio').tabs[0].pinned, true)
  assert.equal(at(restored, '').tabs[1].pinned, undefined)
})

test('a gateway window never keeps a tab or history entry of another gateway', (t) => {
  const { tabs } = ready(t)
  const saved = put(tabs, '', [home, awayChat], [awayChat, home])
  assert.deepEqual(names(saved), [['', 'jasper', null]])
  assert.deepEqual(saved.history.map((e) => e.gateway), [''])
  assert.equal(saved.index, 0)
  assert.deepEqual(at(tabs, 'studio').tabs, [])
})

test('an All Gateways window owns its mixed tabs and hides the others while the view is off', (t) => {
  const { tabs, start } = ready(t)
  put(tabs, 'studio', [away], [away])
  tabs.request('', { presentation: true })
  put(tabs, '', [home, awayChat, homeChat], [home, awayChat, homeChat])
  assert.deepEqual(names(at(tabs, 'studio')), [['studio', 'jasper', null]])
  const off = tabs.request('', { presentation: false })
  assert.deepEqual(names(off), [['', 'jasper', null], ['', 'jasper', 'proofs']])
  assert.deepEqual(off.history.map((e) => e.gateway), ['', ''])
  assert.equal(off.index, 1)
  // Editing the visible strip keeps the hidden tabs and their pins.
  put(tabs, '', [{ ...homeChat, pinned: true }, home], off.history)
  const restored = start()
  const on = restored.request('', { presentation: true })
  // The hidden tab is kept, and the pinned chat leads.
  assert.deepEqual(names(on), [['', 'jasper', 'proofs'], ['', 'jasper', null], ['studio', 'jasper', 'proofs']])
  assert.equal(on.tabs.find((x) => x.gateway === '' && x.sid)?.pinned, true)
})

test('title, working, unread and needs-you follow the owning gateway into an All Gateways window', (t) => {
  const { tabs, start, events } = ready(t)
  tabs.request('', { presentation: true })
  put(tabs, '', [home, awayChat])
  assert.deepEqual(at(tabs, 'studio').watched, [{ profile: 'jasper', sid: 'proofs' }])
  assert.deepEqual(at(tabs, '').watched, [])
  events.length = 0
  status(tabs, 'studio', [{ profile: 'jasper', sid: 'proofs', title: 'Renamed proofs', busy: true, unread: true, needs: true }])
  assert.deepEqual(events.map((e) => e.id), [''])
  const live = () => at(tabs, '').tabs.find((x) => x.gateway === 'studio')!
  assert.deepEqual([live().title, live().busy, live().unread, live().needs], ['Renamed proofs', true, true, true])
  // A status can neither add a tab nor speak for another gateway.
  status(tabs, 'studio', [{ profile: 'jasper', title: 'Injected', busy: true }, { gateway: '', profile: 'jasper', busy: true }])
  assert.equal(at(tabs, '').tabs.length, 2)
  assert.equal(at(tabs, '').tabs[0].busy, undefined)
  assert.equal(at(tabs, '').tabs[0].title, 'Jasper')
  tabs.closed('studio')
  assert.deepEqual([live().busy, live().unread, live().needs], [undefined, true, undefined])
  const restored = start()
  const tab = at(restored, '').tabs.find((x) => x.gateway === 'studio')!
  assert.deepEqual([tab.title, tab.busy, tab.unread, tab.needs], ['Renamed proofs', undefined, undefined, undefined])
})

test('rename, removal and chat deletion reach every book, including closed windows', (t) => {
  const { tabs, start } = ready(t)
  tabs.request('', { presentation: true })
  put(tabs, '', [home, away, homeChat, awayChat])
  put(tabs, 'studio', [away, awayChat])
  const fresh = start()
  fresh.request('studio', { destination: { profile: 'jasper', sid: 'proofs' } })
  assert.deepEqual(names(at(fresh, '')), [['', 'jasper', null], ['studio', 'jasper', null], ['', 'jasper', 'proofs']])
  assert.deepEqual(names(at(fresh, 'studio')), [['studio', 'jasper', null]])
  fresh.request('studio', { destination: { profile: 'jasper', rename: 'atlas' } })
  assert.deepEqual(names(at(start(), '')), [['', 'jasper', null], ['studio', 'atlas', null], ['', 'jasper', 'proofs']])
  assert.deepEqual(names(at(start(), 'studio')), [['studio', 'atlas', null]])
  fresh.request('studio', { destination: { profile: 'atlas' } })
  assert.deepEqual(names(at(start(), '')), [['', 'jasper', null], ['', 'jasper', 'proofs']])
  assert.deepEqual(at(start(), 'studio').tabs, [])
})

test('signing out of a closed gateway removes it from every saved book', (t) => {
  const { tabs, directory, read, start } = ready(t)
  directory.gateways.push({ ...studio, id: 'attic', name: 'Attic' })
  tabs.accountsChanged()
  tabs.request('', { presentation: true })
  put(tabs, '', [home, away])
  put(tabs, 'studio', [away])
  const fresh = start()
  at(fresh, '')
  directory.gateways.shift()
  fresh.accountsChanged()
  assert.deepEqual(names(at(fresh, '')), [['', 'jasper', null]])
  assert.doesNotMatch(JSON.stringify(read()), /studio/)
})

const present = {
  enabled: true,
  tabs: [
    { ...home, pinned: true },
    { ...away, used: 5 },
    { ...awayChat, pinned: true },
    homeChat,
  ],
}

test('the present shared file splits once into one book per window, in order and with pins', (t) => {
  const { write, start, read } = fixture(t)
  write(present)
  const tabs = start()
  assert.deepEqual(names(at(tabs, '')), [['', 'jasper', null], ['', 'jasper', 'proofs']])
  assert.deepEqual(names(at(tabs, 'studio')), [['studio', 'jasper', 'proofs'], ['studio', 'jasper', null]])
  assert.equal(at(tabs, '').tabs[0].pinned, true)
  assert.equal(at(tabs, 'studio').tabs[0].pinned, true)
  put(tabs, '', [{ ...home, pinned: true }])
  // Once split, the books are read, not derived from the compatibility list again.
  assert.deepEqual(names(at(start(), '')), [['', 'jasper', null]])
  assert.deepEqual(Object.keys(read().windows).sort(), ['', 'studio'])
  // An older app reads the same fields as before and finds every tab and pin.
  assert.equal(read().enabled, true)
  assert.deepEqual(read().tabs.map((x: WindowTab) => [x.gateway, x.sid ?? null, !!x.pinned]), [
    ['', null, true], ['studio', 'proofs', true], ['studio', null, false],
  ])
})

test('a window saved in All Gateways view migrates with every tab', (t) => {
  const { write, start } = fixture(t)
  write({ ...present, presentations: [''] })
  const tabs = start()
  assert.deepEqual(names(at(tabs, '')), [
    ['', 'jasper', null], ['studio', 'jasper', 'proofs'], ['studio', 'jasper', null], ['', 'jasper', 'proofs'],
  ])
  assert.deepEqual(names(at(tabs, 'studio')), [['studio', 'jasper', 'proofs'], ['studio', 'jasper', null]])
  assert.deepEqual(names(tabs.request('', { presentation: false })), [['', 'jasper', null], ['', 'jasper', 'proofs']])
})

test('a file written back by an older app is split again', (t) => {
  const { write, start, read } = fixture(t)
  write(present)
  put(start(), '', [home])
  const { windows, ...older } = read()
  assert.ok(windows)
  write({ ...older, tabs: [...older.tabs, { ...home, sid: 'later', title: 'Later' }] })
  assert.ok(at(start(), '').tabs.some((x) => x.sid === 'later'))
})
