import { test } from 'node:test'
import assert from 'node:assert/strict'
import { threadKey } from '../src/shared/threads'
import { DraftStorage } from '../src/chatOwner'

function setup() {
  const data = new Map<string,string>()
  const disk = {
    getItem: (key:string) => data.get(key) ?? null,
    setItem(key:string, value:string) { data.set(key, value) },
    removeItem(key:string) { data.delete(key) },
    key: (i:number) => [...data.keys()][i] ?? null,
    get length() { return data.size },
  }
  return { data, open: () => new DraftStorage(disk, ['studio','blue'], true) }
}
const text = (key:string) => 'hq.draft:' + key
const title = (key:string) => text(key) + '::title'

test('parent and anchor are structured; ambiguous old slots are not split', () => {
  const left = threadKey('otto','a-b','c'), right = threadKey('otto','a','b-c')
  assert.notEqual(left, right)
  const { data, open } = setup()
  const old = 'otto::reply-a-b-c'
  data.set(text(old), '"unknown"')
  for (const key of [left,right]) {
    assert.equal(open().getItem(text(key)), null)
    open().setItem(text(key),JSON.stringify(key))
  }
  assert.equal(data.get(text(old)), '"unknown"')
  for (const key of [left,right]) assert.equal(open().getItem(text(key)),JSON.stringify(key))
})

test('a released attachment read cannot clear the second draft as a deleted downgrade mirror', () => {
  const { data, open } = setup()
  const route = 'otto::draft-project-garden'
  const first = open().resolve(route), extra = open().allocate(route)
  const v1 = (kind: string) => 'hq.chat-draft.v1:' + JSON.stringify(['studio','blue','otto',extra.split('::')[1],kind])
  const draft = open()
  draft.setItem(text(first),'"projected"')
  draft.setItem(text(extra),'"second"')
  draft.setItem(title(extra),'"two"')
  // 29 Dec restores attached files by the exact key. Its DraftStorage
  // reconciles each v1 owner key with a missing unpartitioned alias.
  for (const [key,kind] of [[text(extra),'text'],[title(extra),'title']]) {
    assert.equal(data.has(key), false)
    data.delete(v1(kind))
  }
  data.set(text(route),'"rollback"')
  const back = open()
  assert.equal(back.getItem(text(first)),'"rollback"')
  assert.equal(back.getItem(text(extra)),'"second"')
  assert.equal(back.getItem(title(extra)),'"two"')
  assert.ok(back.keys().includes(text(extra)))
  assert.ok(back.keys().includes(title(extra)))
  back.removeItem(text(extra))
  assert.equal(open().getItem(text(extra)),null)
  // An earlier prototype kept private allocations in the v1 namespace.
  data.set(v1('text'),'"older"')
  assert.equal(open().getItem(text(extra)),'"older"')
  data.delete(v1('text'))
  assert.equal(open().getItem(text(extra)),'"older"')
  back.removeItem(text(extra))
  assert.equal(open().getItem(text(extra)),null)
})

test('two new drafts, same Bot/project: restart, released edit and re-entry do not cross', () => {
  const { data, open } = setup()
  const route = 'otto::draft-project-garden'
  data.set(text(route),'"old"')
  const a = open().resolve(route), b = open().allocate(route)
  assert.notEqual(a,b)
  assert.notEqual(a,route)
  assert.equal(open().getItem(text(a)),'"old"')
  for (const key of [a,b]) {
    open().setItem(text(key),JSON.stringify(key))
    open().setItem(title(key),JSON.stringify('Title '+key))
  }
  assert.equal(data.get(text(route)),JSON.stringify(a))
  data.set(text(route),'"rollback"')
  data.set(title(route),'"rollback name"')
  const next = open()
  assert.equal(next.resolve(route),a)
  assert.equal(next.getItem(text(a)),'"rollback"')
  assert.equal(next.getItem(title(a)),'"rollback name"')
  assert.equal(next.getItem(text(b)),JSON.stringify(b))
  assert.equal(next.getItem(title(b)),JSON.stringify('Title '+b))
})
