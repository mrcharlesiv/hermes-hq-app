import test, { beforeEach } from 'node:test'
import assert from 'node:assert/strict'
import { hasLinkedDrafts, keepLinkedDrafts, linkedDraftsUnsaved, mergeLinks, readLinkedDraft, saveLinkedDraft, watchLinkedDrafts } from '../src/linkedDrafts'

const disk = new Map<string, string>()
let full = false
let locked = false
Object.assign(globalThis, {
  localStorage: {
    getItem: (key: string) => {
      if (locked) throw Error('locked')
      return disk.get(key) ?? null
    },
    setItem: (key: string, value: string) => {
      if (full) throw Error('full')
      disk.set(key, value)
    },
    removeItem: (key: string) => disk.delete(key),
  },
})
beforeEach(() => {
  locked = false
  keepLinkedDrafts([])
  disk.clear()
  full = false
  for (const id of ['a', 'b']) saveLinkedDraft(id, { text: '' }, '')
})

test('Words for a linked Bot are on disk until they are cleared', () => {
  saveLinkedDraft('a', { text: 'Ask about the ferns' }, 'studio')
  saveLinkedDraft('b', { text: 'Second', unconfirmed: true }, 'studio')
  assert.match(disk.get('hq.linkedDrafts.v1')!, /Ask about the ferns/)
  assert.deepEqual(readLinkedDraft('a'), { text: 'Ask about the ferns' })
  assert.deepEqual(readLinkedDraft('b'), { text: 'Second', unconfirmed: true })
  saveLinkedDraft('a', { text: '' }, 'studio')
  saveLinkedDraft('b', { text: '' }, 'studio')
  assert.deepEqual(readLinkedDraft('a'), { text: '' })
  assert.equal(hasLinkedDrafts(), false)
})
test('Removing a gateway removes the drafts for its Bots, and no others', () => {
  saveLinkedDraft('a', { text: 'Studio' }, 'studio')
  saveLinkedDraft('b', { text: 'This Mac' }, '')
  keepLinkedDrafts(['studio'])
  assert.equal(readLinkedDraft('a').text, 'Studio')
  keepLinkedDrafts(['garden'])
  assert.equal(readLinkedDraft('a').text, '')
  assert.equal(readLinkedDraft('b').text, 'This Mac')
})
test('Full storage keeps the words in the window, and damaged storage reads as empty', () => {
  full = true
  saveLinkedDraft('a', { text: 'Not on disk' }, '')
  assert.equal(readLinkedDraft('a').text, 'Not on disk')
  full = false
  saveLinkedDraft('a', { text: '' }, '')
  disk.set('hq.linkedDrafts.v1', '{"a":1}')
  assert.equal(readLinkedDraft('a').text, '')
  disk.set('hq.linkedDrafts.v1', '[["a",{"text":7}],["b",{"text":"Fine","source":""}]]')
  assert.equal(readLinkedDraft('b').text, 'Fine')
})
test('Only the newest hundred drafts stay', () => {
  for (let i = 0; i < 105; i++) saveLinkedDraft('k' + i, { text: 'words ' + i }, '')
  assert.equal(readLinkedDraft('k4').text, '')
  assert.equal(readLinkedDraft('k5').text, 'words 5')
})

test('messages that were not sent are kept with their chat', () => {
  const unsent = [{ id: 'one', text: 'Use blue', time: 1, files: ['plan.png'] }]
  saveLinkedDraft('u', { text: '', unsent }, 'studio')
  assert.deepEqual(readLinkedDraft('u'), { text: '', unsent })
  saveLinkedDraft('u', { text: '' }, 'studio')
  assert.deepEqual(readLinkedDraft('u'), { text: '' })
})

const store = 'hq.linkedDrafts.v1'
const onDisk = () => new Map(JSON.parse(disk.get(store) ?? '[]') as [string, { text: string; unsent?: unknown[] }][])
const undelivered = (count: number) => Array.from({ length: count }, (_, i) => ({ id: 'u' + i, text: 'Note ' + i, time: i }))

for (const count of [99, 100, 101, 250])
  test(count + ' undelivered messages in one chat survive a reload and the next save', () => {
    const unsent = undelivered(count)
    saveLinkedDraft('a', { text: '', unsent }, 'studio')
    saveLinkedDraft('a', { ...readLinkedDraft('a'), text: 'Another thought' }, 'studio')
    assert.deepEqual(readLinkedDraft('a'), { text: 'Another thought', unsent })
    assert.equal(onDisk().get('a')?.unsent?.length, count)
  })
test('Newer chats never push out a message that did not arrive', () => {
  saveLinkedDraft('failed', { text: '', unsent: undelivered(1) }, '')
  saveLinkedDraft('unsure', { text: 'Did this arrive?', unconfirmed: true }, '')
  for (let i = 0; i < 105; i++) saveLinkedDraft('k' + i, { text: 'words ' + i }, '')
  assert.deepEqual(readLinkedDraft('failed').unsent, undelivered(1))
  assert.equal(readLinkedDraft('unsure').unconfirmed, true)
  assert.equal(readLinkedDraft('k4').text, '')
  assert.equal(readLinkedDraft('k5').text, 'words 5')
  // A new draft is kept as well when a hundred chats wait for someone.
  for (let i = 0; i < 101; i++) saveLinkedDraft('w' + i, { text: '', unsent: undelivered(1) }, '')
  saveLinkedDraft('new', { text: 'Newest' }, '')
  assert.equal(readLinkedDraft('w0').unsent?.length, 1)
  assert.equal(readLinkedDraft('new').text, 'Newest')
})
test('A cleared draft stays cleared while storage refuses, and the clear is saved later', () => {
  saveLinkedDraft('a', { text: 'Already sent', unsent: undelivered(2) }, 'studio')
  saveLinkedDraft('b', { text: 'Unrelated' }, 'studio')
  const seen: boolean[] = []
  const stop = watchLinkedDrafts(() => seen.push(linkedDraftsUnsaved()))
  full = true
  saveLinkedDraft('a', { text: '' }, 'studio')
  assert.deepEqual(readLinkedDraft('a'), { text: '' })
  assert.equal(readLinkedDraft('b').text, 'Unrelated')
  assert.equal(onDisk().get('a')?.text, 'Already sent')
  keepLinkedDrafts(['studio'])
  assert.equal(linkedDraftsUnsaved(), true)
  full = false
  keepLinkedDrafts(['studio'])
  stop()
  assert.deepEqual(seen, [true, true, false])
  assert.equal(onDisk().has('a'), false)
  assert.equal(onDisk().get('b')?.text, 'Unrelated')
})
test('Saving another draft also saves what storage refused before', () => {
  saveLinkedDraft('a', { text: 'Old' }, '')
  full = true
  saveLinkedDraft('a', { text: '' }, '')
  saveLinkedDraft('c', { text: 'Waiting' }, '')
  full = false
  saveLinkedDraft('b', { text: 'Next' }, '')
  assert.equal(linkedDraftsUnsaved(), false)
  assert.deepEqual([...onDisk().keys()].sort(), ['b', 'c'])
})
test('Words typed after a refused clear win, and another window’s newer draft is not cleared', () => {
  saveLinkedDraft('a', { text: 'Old' }, '')
  saveLinkedDraft('b', { text: 'Old' }, '')
  full = true
  saveLinkedDraft('a', { text: '' }, '')
  saveLinkedDraft('a', { text: 'New words' }, '')
  saveLinkedDraft('b', { text: '' }, '')
  full = false
  disk.set(store, JSON.stringify([['a', { text: 'Old', source: '' }], ['b', { text: 'From another window', source: '' }]]))
  assert.equal(readLinkedDraft('b').text, 'From another window')
  keepLinkedDrafts([])
  assert.equal(onDisk().get('a')?.text, 'New words')
  assert.equal(onDisk().get('b')?.text, 'From another window')
  assert.equal(linkedDraftsUnsaved(), false)
})
test('Links of two drafts merge up to fifty different ones', () => {
  const links = (from: number, count: number) => Array.from({ length: count }, (_, i) => 'https://example.com/' + (from + i))
  assert.equal(mergeLinks(links(0, 48), links(48, 1)).length, 49)
  assert.equal(mergeLinks(links(0, 49), links(49, 1)).length, 50)
  assert.throws(() => mergeLinks(links(0, 50), links(50, 1)), /up to 50 links/)
  assert.deepEqual(mergeLinks(links(0, 50), links(10, 5)), links(0, 50))
  assert.deepEqual(mergeLinks(undefined, links(0, 1)), links(0, 1))
})

// Storage that cannot be read, or holds something other than a list, while writes may still work.
for (const [name, block] of [
  ['locked', () => void (locked = true)],
  ['not JSON', () => void disk.set(store, '[["a",{"te')],
  ['not a list', () => void disk.set(store, '{"a":1}')],
  ['an empty value', () => void disk.set(store, '')],
] as const) {
  test('Changes wait while storage is unreadable and replace nothing: ' + name, () => {
    saveLinkedDraft('a', { text: 'Already sent' }, 'studio')
    saveLinkedDraft('b', { text: 'First words' }, 'studio')
    saveLinkedDraft('other', { text: 'Unrelated' }, 'studio')
    const before = disk.get(store)!
    block()
    const unreadable = disk.get(store)
    saveLinkedDraft('a', { text: '' }, 'studio')
    saveLinkedDraft('b', { text: 'First words and more' }, 'studio')
    keepLinkedDrafts(['studio'])
    assert.equal(disk.get(store), unreadable)
    assert.equal(linkedDraftsUnsaved(), true)
    assert.equal(readLinkedDraft('a').text, '')
    assert.equal(readLinkedDraft('b').text, 'First words and more')
    // What this window last saw still reads, so moving a draft to its new chat cannot lose it.
    assert.equal(readLinkedDraft('other').text, 'Unrelated')
    locked = false
    disk.set(store, before)
    keepLinkedDrafts(['studio'])
    assert.equal(linkedDraftsUnsaved(), false)
    assert.equal(onDisk().has('a'), false)
    assert.equal(onDisk().get('b')?.text, 'First words and more')
    assert.equal(onDisk().get('other')?.text, 'Unrelated')
  })
}
test('An edit storage refused never replaces another window’s newer draft', () => {
  saveLinkedDraft('a', { text: 'Old' }, '')
  full = true
  saveLinkedDraft('a', { text: 'Typed here' }, '')
  full = false
  disk.set(store, JSON.stringify([['a', { text: 'Typed in another window', source: '' }]]))
  keepLinkedDrafts([])
  saveLinkedDraft('b', { text: 'Another chat' }, '')
  // Both are kept: the newer one on disk, this one in the window, also when typing goes on.
  saveLinkedDraft('a', { text: 'Typed here, and more' }, '')
  assert.equal(onDisk().get('a')?.text, 'Typed in another window')
  assert.equal(onDisk().get('b')?.text, 'Another chat')
  assert.equal(readLinkedDraft('a').text, 'Typed here, and more')
  assert.equal(linkedDraftsUnsaved(), true)
  // Once it is sent or cleared here, the other window's draft is the one left.
  saveLinkedDraft('a', { text: '' }, '')
  assert.equal(linkedDraftsUnsaved(), false)
  assert.equal(readLinkedDraft('a').text, 'Typed in another window')
})
test('An edit storage refused is saved when its row is unchanged, gone or already the same', () => {
  for (const row of ['Old', undefined, 'Typed here']) {
    disk.clear()
    saveLinkedDraft('a', { text: 'Old' }, '')
    full = true
    saveLinkedDraft('a', { text: 'Typed here' }, '')
    full = false
    if (row) disk.set(store, JSON.stringify([['a', { text: row, source: '' }]]))
    else disk.clear()
    keepLinkedDrafts([])
    assert.equal(onDisk().get('a')?.text, 'Typed here')
    assert.equal(linkedDraftsUnsaved(), false)
  }
})
test('Words typed before storage was ever read do not replace the draft found there later', () => {
  locked = true
  saveLinkedDraft('never-read', { text: 'Typed here' }, '')
  locked = false
  disk.set(store, JSON.stringify([['never-read', { text: 'Saved earlier', source: '' }]]))
  keepLinkedDrafts([])
  assert.equal(onDisk().get('never-read')?.text, 'Saved earlier')
  assert.equal(readLinkedDraft('never-read').text, 'Typed here')
  saveLinkedDraft('never-read', { text: '' }, '')
  assert.equal(linkedDraftsUnsaved(), false)
})
