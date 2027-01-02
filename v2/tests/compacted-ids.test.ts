// A compacted local chat is listed by its root. An earlier build saved its tab,
// pin, read mark and draft under the newest segment ("tip"). The lists carry
// that tip, taken from the gateway's own lineage, and the saved state follows
// the chat once. Fictional data only.
import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import type { GatewayClient } from '../vendor/hermes/node/gateway-client'
import { Files } from '../electron/files'
import { Hermes } from '../electron/gateway'
import { GatewayTabs } from '../electron/gatewayTabs'
import { hermesSidebar } from '../electron/linkedHistory'
import { scopedHistory } from '../electron/scopedHistory'
import { selectTabs, tabOrder, visitTab, dismissTab, type ChatTab } from '../src/shared/chatTabs'
import { readChatTabOrder, savedChatTabOrder } from '../src/chatTabState'
import { storedId } from '../src/shared/identity'
import { joinDrafts, listedAliases, moveDraft, moveMark, moveTabOrder, readingLineage, watchLineage } from '../src/shared/lineageMove'
import { changeTabDestination, type TabBook } from '../src/shared/windowTabs'
import type { RemoteGatewayState } from '../src/shared/types'

type Params = Record<string, unknown>
class Stub extends EventEmitter {
  constructor(private handler: (name: string, params: Params) => unknown) { super() }
  start() {}
  drain() {}
  holdAttach() {}
  settleAttach() {}
  kill() {}
  async request(method: string, params: Params) { return this.handler(method, params) }
}
const tip = 'segment-2', root = 'local-project'
const listed = { profile: 'default', id: tip, _lineage_root_id: root, title: 'Study notes', pinned: true, unread: true, source: 'gui', message_count: 2 }
const plain = { profile: 'default', id: 'segment-9', _lineage_root_id: 'cloud-root', title: 'Trip plan', pinned: false, unread: false, source: 'gui', message_count: 3 }
const single = { profile: 'default', id: 'local-alone', title: 'Shopping', pinned: false, unread: false, source: 'gui', message_count: 1 }
function hermes(sessions: unknown[]) {
  const service = new Hermes(new Files(tmpdir()), () => {}, () => new Stub(() => { throw Error('no RPC expected') }) as unknown as GatewayClient,
    undefined, async () => Response.json({ sessions, total: sessions.length }))
  service.profiles.rows.set('default', { name: 'default', path: '/profiles/default' })
  return service
}
function storage(seed: Record<string, string> = {}, fail?: (key: string) => boolean) {
  const data = new Map(Object.entries(seed))
  return {
    data,
    getItem: (key: string) => data.get(key) ?? null,
    setItem: (key: string, value: string) => { if (fail?.(key)) throw Error('quota'); data.set(key, value) },
    removeItem: (key: string) => { data.delete(key) },
  }
}
const draft = (sid: string) => 'hq.draft:default::' + sid

test('the lists of a gateway window carry the tip beside the root, and only for a chat named by its local root', async (t) => {
  const service = hermes([listed, plain, single])
  t.after(() => service.close())
  const page = await service.sessions({ profile: 'default', scope: 'stored' })
  assert.deepEqual(page.sessions.map(r => [storedId(r), (r as { lineage_tip?: string }).lineage_tip]),
    [[root, tip], ['segment-9', undefined], ['local-alone', undefined]])
  const pins = await scopedHistory(async () => ({ sessions: [listed, { ...plain, pinned: true }] }), { profile: 'default', scope: 'pinned' })
  assert.deepEqual(pins.sessions.map(r => [storedId(r), (r as { lineage_tip?: string }).lineage_tip]), [[root, tip], ['segment-9', undefined]])
  assert.deepEqual(listedAliases(page.sessions), [{ tip, root, pinned: true, unread: true }])
  assert.deepEqual(listedAliases(pins.sessions), [{ tip, root, pinned: true, unread: true }])
})

test('another gateway\'s list reports the tip per Bot', async () => {
  const batch = await hermesSidebar(async () => ({ recents: { sessions: [{ ...listed, profile: 'studio' }, { ...plain, profile: 'studio' },
    { ...listed, profile: 'atlas', id: 'segment-5', _lineage_root_id: 'local-other' }] } }), () => true, () => undefined)
  assert.deepEqual(batch.rows.get('studio')?.map(row => row.sid), [root, 'segment-9'])
  assert.deepEqual([...batch.aliases ?? []], [['studio', [{ tip, root }]], ['atlas', [{ tip: 'segment-5', root: 'local-other' }]]])
})

test('only the gateway\'s lineage joins two ids: never a title, a shown chat or a doubtful claim', () => {
  const row = (id: string, more: Record<string, unknown> = {}) => ({ id, session_id: id, resolved_id: id, title: 'Study notes', ...more })
  // Same title and time, no lineage: two chats.
  assert.deepEqual(listedAliases([row(root), row(tip)]), [])
  // The tip is itself a listed chat: leave both.
  assert.deepEqual(listedAliases([row(root, { lineage_tip: tip }), row(tip)]), [])
  // Two roots claim one tip: leave all three.
  assert.deepEqual(listedAliases([row(root, { lineage_tip: tip }), row('local-second', { lineage_tip: tip })]), [])
  // A root that is not local keeps the tip as its name, so there is nothing to move.
  assert.deepEqual(listedAliases([row('cloud-root', { lineage_tip: tip })]), [])
  // Malformed or oversized values are ignored.
  assert.deepEqual(listedAliases([row(root, { lineage_tip: 7 }), row('local-b', { lineage_tip: 'x'.repeat(201) }), row('local-c', { lineage_tip: '' }),
    row('local-d', { lineage_tip: 'local-d' })]), [])
  assert.deepEqual(listedAliases([row(root, { lineage_tip: tip }), row('local-b', { lineage_tip: 'segment-7', pinned: false })]),
    [{ tip, root }, { tip: 'segment-7', root: 'local-b', pinned: false }])
})

test('the Bot\'s chat strip keeps one tab in the old tab\'s place', () => {
  const order = tabOrder()
  for (const [id, at] of [['a', 1], [tip, 2], ['b', 3]] as const) visitTab(order, id, at)
  order.order = ['a', tip, 'b']
  assert.equal(moveTabOrder(order, tip, root), true)
  assert.deepEqual([order.order, [...order.kept].sort(), [...order.used]], [['a', root, 'b'], ['a', 'b', root], [['a', 1], ['b', 3], [root, 2]]])
  const row: ChatTab = { id: root, title: 'Study notes', working: false, needs: false, unread: false, pinned: false, at: 5 }
  assert.deepEqual(selectTabs([row], undefined, order).tabs.map(tab => tab.id), [root])
  // Repeating it, or a tip that was never saved, changes nothing.
  const before = JSON.stringify(savedChatTabOrder(order))
  assert.equal(moveTabOrder(order, tip, root), false)
  assert.equal(moveTabOrder(order, 'segment-unknown', 'local-unknown'), false)
  assert.equal(JSON.stringify(savedChatTabOrder(order)), before)
  // The saved form is the one an earlier build reads.
  assert.deepEqual(readChatTabOrder(JSON.parse(before)).order, ['a', root, 'b'])
})

test('a strip that already has the root keeps one tab, and an open tab wins over a closed copy', () => {
  const both = tabOrder()
  visitTab(both, tip, 10); visitTab(both, 'a', 20); visitTab(both, root, 30)
  both.order = [tip, 'a', root]
  moveTabOrder(both, tip, root)
  assert.deepEqual([both.order, [...both.kept].sort(), both.used.get(root)], [[root, 'a'], ['a', root], 30])
  const closedTwin = tabOrder()
  visitTab(closedTwin, tip, 10); dismissTab(closedTwin, root)
  moveTabOrder(closedTwin, tip, root)
  assert.deepEqual([[...closedTwin.kept], [...closedTwin.closed.keys()], [...closedTwin.removed]], [[root], [], []])
  // A tab the person closed stays closed under the root.
  const closed = tabOrder()
  dismissTab(closed, tip, { id: tip, title: '', working: false, needs: false, unread: false, pinned: false, at: 4, count: 2 })
  moveTabOrder(closed, tip, root)
  assert.deepEqual([[...closed.kept], [...closed.closed], [...closed.removed]], [[], [[root, { at: 4, count: 2, reply: undefined, working: false, needs: false, attention: undefined }]], [root]])
})

test('a top tab moves in place with its pin, and folds a second tab for the same chat into it', () => {
  const here = { gateway: '', profile: 'jasper' }
  const book: TabBook = {
    tabs: [{ profile: 'jasper' }, { profile: 'jasper', sid: 'other', used: 1 }, { profile: 'jasper', sid: tip, title: 'Study notes', pinned: true, used: 5 },
      { profile: 'jasper', sid: 'last', used: 2 }, { profile: 'jasper', sid: root, title: 'Study notes v2', used: 9 }, { profile: 'atlas', sid: tip, used: 3 },
      { profile: 'jasper', draftKey: 'jasper::draft-new' }],
    history: [{ ...here, sid: tip }, { ...here, sid: root }, here, { ...here, sid: root }, { ...here, sid: tip }],
    index: 4,
  }
  const next = changeTabDestination(book, { profile: 'jasper', sid: tip, moved: root })
  assert.deepEqual(next.tabs, [{ profile: 'jasper' }, { profile: 'jasper', sid: 'other', used: 1 },
    { profile: 'jasper', sid: root, title: 'Study notes v2', pinned: true, used: 9 }, { profile: 'jasper', sid: 'last', used: 2 },
    { profile: 'atlas', sid: tip, used: 3 }, { profile: 'jasper', draftKey: 'jasper::draft-new' }])
  assert.deepEqual([next.history, next.index], [[{ ...here, sid: root }, here, { ...here, sid: root }], 2])
  // Idempotent, and another Bot's chat with the same id is a different chat.
  assert.equal(changeTabDestination(next, { profile: 'jasper', sid: tip, moved: root }), next)
  assert.equal(changeTabDestination(next, { profile: 'jasper', sid: 'never-saved', moved: 'local-never' }), next)
})

test('gateway-tabs.bin: the owner moves its chat in every window\'s book, a same-named chat of another gateway stays, and a restart keeps it', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'hq-compacted-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const cipher = { isEncryptionAvailable: () => true, encryptString: (s: string) => Buffer.from(s), decryptString: (b: Buffer) => b.toString() }
  const directory: RemoteGatewayState = { active: '', gateways: [{ id: 'studio', name: 'Studio', base: 'https://studio.test' },
    { id: 'annex', name: 'Annex', base: 'https://annex.test' }] }
  const published: string[] = []
  const start = () => new GatewayTabs(dir, cipher, () => directory, snapshot => published.push(snapshot.id))
  const old = start()
  old.request('', { enabled: true })
  const tab = (gateway: string, sid: string, more: Record<string, unknown> = {}) => ({ gateway, profile: 'jasper', sid, title: 'Study notes', ...more })
  // Studio's own window, Annex's own window with the same ids, and an All Gateways window that holds both.
  old.request('studio', { revision: old.request('studio', {}).revision, tabs: [tab('studio', 'first'), tab('studio', tip, { pinned: true })], history: [], index: -1 })
  old.request('annex', { revision: old.request('annex', {}).revision, tabs: [tab('annex', tip, { pinned: true })], history: [], index: -1 })
  old.request('', { presentation: true })
  old.request('', { revision: old.request('', {}).revision, tabs: [tab('annex', tip), tab('studio', tip), tab('studio', root)], history: [], index: -1 })

  // After the update the same file is read. Studio's list names the chat by its root.
  const next = start()
  next.request('studio', {})
  const visited = next.request('', {})
  next.request('', { revision: visited.revision, tabs: visited.tabs, history: [{ gateway: 'studio', profile: 'jasper', sid: tip }], index: 0 })
  published.length = 0
  const mine = next.request('studio', { destination: { profile: 'jasper', sid: tip, moved: root } })
  assert.deepEqual(mine.tabs.map(x => [x.gateway, x.sid, !!x.pinned]), [['studio', root, true], ['studio', 'first', false]])
  const all = next.request('', {})
  assert.deepEqual(all.tabs.map(x => [x.gateway, x.sid]), [['annex', tip], ['studio', root]])
  assert.deepEqual(all.history.map(x => [x.gateway, x.sid]), [['studio', root]])
  assert.deepEqual(next.request('annex', {}).tabs.map(x => [x.gateway, x.sid, !!x.pinned]), [['annex', tip, true]])
  assert.ok(published.includes('') && !published.includes('annex'))
  // Twice is once. Annex cannot move Studio's chat, and nobody moves a chat that was never saved.
  const stable = JSON.stringify([next.request('studio', {}), next.request('', {})])
  next.request('studio', { destination: { profile: 'jasper', sid: tip, moved: root } })
  next.request('annex', { destination: { profile: 'jasper', sid: root, moved: 'local-elsewhere' } })
  next.request('studio', { destination: { profile: 'jasper', sid: 'never-saved', moved: 'local-never' } })
  assert.equal(JSON.stringify([next.request('studio', {}), next.request('', {})]), stable)
  assert.throws(() => next.request('studio', { destination: { profile: 'jasper', sid: tip, moved: tip } }))
  assert.throws(() => next.request('studio', { destination: { profile: 'jasper', moved: root } }))
  assert.throws(() => next.request('studio', { destination: { profile: 'jasper', rename: 'atlas', moved: root } }))

  // A restart reads the moved books; the shared list an earlier build reads holds the same tabs.
  const again = start()
  assert.deepEqual(again.request('studio', {}).tabs.map(x => [x.sid, !!x.pinned]), [[root, true], ['first', false]])
  assert.deepEqual(again.request('', {}).tabs.map(x => [x.gateway, x.sid]), [['annex', tip], ['studio', root]])
  assert.deepEqual(again.request('annex', {}).tabs.map(x => [x.sid, !!x.pinned]), [[tip, true]])

  // Annex is closed and another account reports its list. The other windows' books follow;
  // Annex's own book waits for its own window, which knows what still waits under the old id.
  published.length = 0
  again.moveLinked('annex', 'jasper', tip, root)
  assert.deepEqual(again.request('', {}).tabs.map(x => [x.gateway, x.sid]), [['annex', root], ['studio', root]])
  assert.deepEqual(again.request('annex', {}).tabs.map(x => [x.sid, !!x.pinned]), [[tip, true]])
  // Annex also hears which chats the other windows now watch for it.
  assert.ok(published.includes('') && !published.includes('studio'))
  published.length = 0
  again.moveLinked('annex', 'jasper', tip, root)
  again.moveLinked('unknown', 'jasper', tip, root)
  again.moveLinked('annex', 'jasper', tip, tip)
  assert.deepEqual(published, [])
  // Its own window then moves its own book, with the pin.
  assert.deepEqual(again.request('annex', { destination: { profile: 'jasper', sid: tip, moved: root } }).tabs.map(x => [x.sid, !!x.pinned]), [[root, true]])
  assert.deepEqual(start().request('', {}).tabs.map(x => [x.gateway, x.sid]), [['annex', root], ['studio', root]])
})

test('the pin and read mark follow the chat, and what the list says now wins', () => {
  const mark = { title: 'Study notes', count: 2, time: 1, pinned: true, unread: true }
  const moved: Record<string, typeof mark & { archived?: boolean }> = { [tip]: mark, keep: { ...mark, title: 'Other' } }
  assert.equal(moveMark(moved, { tip, root }), true)
  assert.deepEqual(moved, { [root]: { ...mark, archived: undefined }, keep: { ...mark, title: 'Other' } })
  assert.equal(moveMark(moved, { tip, root }), false)
  // Unpinned and read on another device since: no pin icon is left behind.
  const stale = { [tip]: mark }
  moveMark(stale, { tip, root, pinned: false, unread: false })
  assert.deepEqual(stale, {})
  // The root's own newer mark is kept; an archive mark saved under the tip is not carried.
  const both: Record<string, Partial<typeof mark> & { archived?: boolean }> = { [tip]: { ...mark, archived: true }, [root]: { title: 'Study notes', count: 3, time: 2, pinned: false, unread: true } }
  moveMark(both, { tip, root })
  assert.deepEqual(both, { [root]: { title: 'Study notes', count: 3, time: 2, pinned: false, unread: true, archived: undefined } })
})

test('a draft follows the chat, and two drafts both stay in the one composer', () => {
  const only = storage({ [draft(tip)]: JSON.stringify('Old draft'), [draft('keep')]: JSON.stringify('Mine') })
  assert.deepEqual(moveDraft(only, 'default', tip, root), { draft: 'Old draft', moved: true })
  assert.deepEqual([...only.data], [[draft('keep'), JSON.stringify('Mine')], [draft(root), JSON.stringify('Old draft')]])
  assert.deepEqual(moveDraft(only, 'default', tip, root), { draft: 'Old draft', moved: false })

  const both = storage({ [draft(tip)]: JSON.stringify('Old draft'), [draft(root)]: JSON.stringify('New draft') })
  assert.deepEqual(moveDraft(both, 'default', tip, root), { draft: 'New draft\n\nOld draft', moved: true })
  assert.deepEqual([...both.data], [[draft(root), JSON.stringify('New draft\n\nOld draft')]])
  assert.equal(joinDrafts('Same', 'Same'), 'Same')
  assert.equal(joinDrafts('', 'Old'), 'Old')
  assert.equal(joinDrafts('New', '  '), 'New')
})

test('a crash halfway, a full disk or an unreadable entry loses no draft and repeats cleanly', () => {
  // Crash after the root was written and before the old entry was removed.
  const crashed = storage({ [draft(tip)]: JSON.stringify('Old draft'), [draft(root)]: JSON.stringify('New draft\n\nOld draft') })
  assert.deepEqual(moveDraft(crashed, 'default', tip, root), { draft: 'New draft\n\nOld draft', moved: true })
  assert.deepEqual([...crashed.data], [[draft(root), JSON.stringify('New draft\n\nOld draft')]])
  // Storage refuses the write: both entries stay and the move is tried again later.
  const full = storage({ [draft(tip)]: JSON.stringify('Old draft'), [draft(root)]: JSON.stringify('New draft') }, key => key === draft(root))
  assert.equal(moveDraft(full, 'default', tip, root), undefined)
  assert.deepEqual([...full.data], [[draft(tip), JSON.stringify('Old draft')], [draft(root), JSON.stringify('New draft')]])
  // Storage that silently drops the write.
  const dropped = storage({ [draft(tip)]: JSON.stringify('Old draft') })
  dropped.setItem = () => {}
  assert.equal(moveDraft(dropped, 'default', tip, root), undefined)
  assert.equal(dropped.data.get(draft(tip)), JSON.stringify('Old draft'))
  const corrupt = storage({ [draft(tip)]: '{not json', [draft(root)]: JSON.stringify('New draft') })
  assert.equal(moveDraft(corrupt, 'default', tip, root), undefined)
  assert.equal(corrupt.data.size, 2)
})

test('a list read reports to the owner of the saved state, and a failing owner never breaks the list', async () => {
  const seen: unknown[] = []
  watchLineage(profile => rows => { seen.push([profile, listedAliases(rows)]) })
  const page = { sessions: [{ id: root, session_id: root, resolved_id: root, lineage_tip: tip }] }
  assert.equal(readingLineage('jasper')(page), page)
  assert.deepEqual(seen, [['jasper', [{ tip, root }]]])
  watchLineage(() => { throw Error('no store yet') })
  assert.equal(readingLineage('jasper')(page), page)
  watchLineage(() => () => { throw Error('storage') })
  assert.equal(readingLineage('jasper')(page), page)
  watchLineage()
  assert.equal(readingLineage('jasper')(page), page)
})
