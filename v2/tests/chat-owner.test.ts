import assert from 'node:assert/strict'
import { test } from 'node:test'
import { chatRead } from '../electron/chatRead'
import { chatKey, ownerOf, withThreads, DraftStorage } from '../src/chatOwner'

const owner = ownerOf({ gatewayId: 'desk', pluginAccountScope: 'amber' })
const opposite = ownerOf({ gatewayId: 'desk', pluginAccountScope: 'green' })
const other = ownerOf({ gatewayId: 'other', pluginAccountScope: 'amber' })
const old = 'hq.draft:atlas::shared'
const primary = 'hq.chat-draft.v1:["desk","amber","atlas","shared","text"]'
function fixture() {
  const data = new Map<string, string>()
  const writes: string[] = []
  const storage = {
    getItem: (key: string) => data.get(key) ?? null,
    setItem(key: string, value: string) { writes.push(key); data.set(key, value) },
    removeItem(key: string) { writes.push('-' + key); data.delete(key) },
    key: (i: number) => [...data.keys()][i] ?? null,
    get length() { return data.size },
  }
  return { data, writes, storage }
}

test('Owner books: identical handles and session IDs do not alias; local selectors retain table identity', () => {
  assert.throws(() => ownerOf({ gatewayId: 'desk' }))
  const handles = ['atlas::shared', 'atlas::', 'atlas::draft-new', 'atlas::draft-project-x', 'room:r::shared', 'jasper::shared']
  const keys = [owner, opposite, other].flatMap(a => handles.map(k => chatKey(a, k)))
  assert.equal(new Set(keys).size, keys.length)
  const a = { 'atlas::shared': 'A' }, b = { 'atlas::shared': 'B' }
  const left = withThreads({}, owner, a)
  const right = withThreads(left.books, opposite, b)
  assert.equal(right.threads, b)
  assert.equal(right.books[JSON.stringify(owner)], a)
  assert.equal(left.books[JSON.stringify(opposite)], undefined)
})

test('Verified import precedes the downgrade mirror; a released edit is accepted in that partition only', () => {
  const { storage, data, writes } = fixture()
  data.set(old, '"amber"')
  const drafts = new DraftStorage(storage, owner, true)
  assert.equal(drafts.getItem(old), '"amber"')
  assert.equal(data.get(primary), '"amber"')
  writes.length = 0
  drafts.setItem(old, '"second"')
  assert.ok(writes.indexOf(primary) >= 0 && writes.indexOf(primary) < writes.indexOf(old))
  assert.equal(data.get(old), '"second"')
  const guest = new DraftStorage(storage, opposite, true)
  assert.equal(guest.getItem(old), null)
  guest.setItem(old, '"green"')
  assert.equal(data.get(old), '"second"')
  assert.equal(guest.getItem(old), '"green"')
  data.set(old, '"release edit"')
  assert.equal(drafts.getItem(old), '"release edit"')
  assert.equal(data.get(primary), '"release edit"')
  drafts.removeItem(old)
  assert.equal(data.has(primary) || data.has(old), false)
  assert.equal(guest.getItem(old), '"green"')
})

const upgradeKeys = ['atlas::', 'atlas::shared', 'atlas::draft-new', 'atlas::draft-new::title',
  'atlas::draft-project-fern', 'atlas::reply-atlas-main-row:3'].map(key => 'hq.draft:' + key)
function upgrade() {
  const setup = fixture()
  upgradeKeys.forEach((key, index) => setup.data.set(key, JSON.stringify('note ' + index)))
  return setup
}

test('First local home adopts all released drafts and the title immediately and across restart', () => {
  const { storage, data } = upgrade()
  for (let i = 0; i < 2; i++) {
    const drafts = new DraftStorage(storage, owner, false)
    assert.equal([...data.keys()].filter(k => k.startsWith('hq.chat-draft.v1:')).length, upgradeKeys.length)
    assert.deepEqual(drafts.keys().sort(), [...upgradeKeys].sort())
    upgradeKeys.forEach((key, n) => assert.equal(drafts.getItem(key), JSON.stringify('note ' + n)))
  }
})

test('A later home cannot see, change or remove any adopted local draft or title', () => {
  const { storage, data } = upgrade()
  new DraftStorage(storage, owner, false)
  const guest = new DraftStorage(storage, opposite, false)
  assert.deepEqual(guest.keys(), [])
  for (const key of upgradeKeys) {
    assert.equal(guest.getItem(key), null)
    guest.setItem(key, '"other"')
    guest.removeItem(key)
  }
  const back = new DraftStorage(storage, owner, false)
  upgradeKeys.forEach((key, n) => {
    assert.equal(back.getItem(key), JSON.stringify('note ' + n))
    assert.equal(data.get(key), JSON.stringify('note ' + n))
  })
})

test('Interrupt midway, leave unreadable aliases alone, resume per key and never overwrite newer text', () => {
  const { storage, data } = upgrade()
  data.set(primary, '"newer"')
  data.set('hq.draft:atlas::broken', '{')
  data.set('hq.draft:invalid', '"invalid"')
  const put = storage.setItem
  let n = 0
  storage.setItem = (key, value) => {
    if (key.startsWith('hq.chat-draft.v1:') && ++n > 2) throw Error('interrupted')
    put(key, value)
  }
  new DraftStorage(storage, owner, false)
  assert.equal([...data.keys()].filter(k => k.startsWith('hq.chat-draft.v1:')).length, 3)
  assert.equal(new DraftStorage(storage, opposite, false).getItem(upgradeKeys[5]), null)
  storage.setItem = put
  const resumed = new DraftStorage(storage, owner, false)
  assert.equal(resumed.getItem(old), '"newer"')
  assert.equal(data.get(primary), '"newer"')
  assert.equal([...data.keys()].filter(k => k.startsWith('hq.chat-draft.v1:')).length, upgradeKeys.length)
  assert.equal(data.get('hq.draft:atlas::broken'), '{')
  assert.equal(data.get('hq.draft:invalid'), '"invalid"')
})

test('Quota during import leaves the old value readable and retries on read and restart', () => {
  const { storage, data } = upgrade()
  const put = storage.setItem
  storage.setItem = (key, value) => {
    if (key === primary) throw Error('quota')
    put(key, value)
  }
  const drafts = new DraftStorage(storage, owner, false)
  assert.equal(data.has(primary), false)
  assert.equal(drafts.getItem(old), '"note 1"')
  assert.equal(new DraftStorage(storage, opposite, false).getItem(old), null)
  storage.setItem = put
  assert.equal(drafts.getItem(old), '"note 1"')
  assert.equal(data.get(primary), '"note 1"')
  drafts.setItem(old, '"new build"')
  assert.equal(data.get(old), '"new build"')
  data.set(old, '"older build edits"')
  assert.equal(new DraftStorage(storage, owner, false).getItem(old), '"older build edits"')
  assert.equal(data.get(primary), '"older build edits"')
})

test('Even with no Web Storage quota the first home verified by main can still read release drafts', () => {
  const { storage, data } = upgrade()
  const put = storage.setItem
  storage.setItem = () => { throw Error('quota') }
  assert.equal(new DraftStorage(storage, owner, false, true).getItem(old), '"note 1"')
  storage.setItem = put
  assert.equal(new DraftStorage(storage, opposite, false, false).getItem(old), null)
  assert.equal(new DraftStorage(storage, owner, false, true).getItem(old), '"note 1"')
  assert.equal(data.get(primary), '"note 1"')
})

test('Failed read-back and failed writes cannot destroy the release draft', () => {
  for (const fail of ['write', 'verify']) {
    const { data, storage } = fixture()
    data.set(old, '"original"')
    const drafts = new DraftStorage(storage, owner, true)
    const { setItem, getItem } = storage
    storage.setItem = (key, value) => {
      if (key === primary && fail === 'write') throw Error('full')
      setItem(key, value)
    }
    storage.getItem = key => key === primary && fail === 'verify' ? null : getItem(key)
    assert.equal(drafts.getItem(old), '"original"')
    assert.throws(() => drafts.setItem(old, '"replacement"'))
    assert.equal(data.get(old), '"original"')
  }
})

test('A full partition cannot block gateway boot or expose an unverified legacy key', () => {
  const { storage, data } = fixture()
  data.set(old, '"old"')
  storage.setItem = () => { throw Error('full') }
  const drafts = new DraftStorage(storage, owner, false)
  assert.equal(drafts.getItem(old), null)
  assert.throws(() => drafts.setItem(old, '"new"'))
  assert.equal(data.get(old), '"old"')
})

test('Typing verifies the owner key but never rescans the release alias', () => {
  const { storage, data } = fixture()
  const drafts = new DraftStorage(storage, owner, true)
  const get = storage.getItem
  const reads: string[] = []
  storage.getItem = key => { reads.push(key); return get(key) }
  drafts.setItem(old, '"one"')
  assert.ok(reads.includes(primary))
  assert.ok(!reads.includes(old))
  assert.equal(data.get(old), '"one"')
})

test('An interrupted mirror write is retried and not mistaken for a downgrade edit', () => {
  const { storage, data } = fixture()
  data.set(old, '"old"')
  const drafts = new DraftStorage(storage, owner, true)
  const set = storage.setItem
  storage.setItem = (key, value) => {
    if (key === old) throw Error('interrupted')
    set(key, value)
  }
  assert.throws(() => drafts.setItem(old, '"new"'))
  assert.equal(data.get(old), '"old"')
  storage.setItem = set
  assert.equal(new DraftStorage(storage, owner, true).getItem(old), '"new"')
  assert.equal(data.get(old), '"new"')
  assert.equal(data.get(primary), '"new"')
})

test('First connection is allowed, but a replaced socket or owner cannot publish a thread', async () => {
  let connection: number | undefined, current = true, count = 0
  const capture = () => chatRead(() => current, () => connection, async () => { count++; connection ??= 1; return 'rows' })
  assert.equal(await capture(), 'rows')
  const socket = capture()
  connection = 2
  await assert.rejects(socket)
  const account = capture()
  current = false
  await assert.rejects(account)
  await assert.rejects(capture())
  assert.equal(count, 3)
})

test('The prototype exclusion list is replaced once, not reapplied to imported words on restart', () => {
  const { storage, data } = fixture()
  data.set('hq.chat-draft.partition.v1', JSON.stringify({ owner, orphaned: [old] }))
  data.set(old, '"old"')
  assert.equal(new DraftStorage(storage, owner, false).getItem(old), '"old"')
  data.set(old, '"rollback edit"')
  assert.equal(new DraftStorage(storage, owner, false).getItem(old), '"rollback edit"')
})
