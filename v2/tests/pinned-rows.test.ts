import test from 'node:test'
import assert from 'node:assert/strict'
import { pinnedRows } from '../src/sessionPage'

type Request = { profile: string; scope?: string; cursor?: string; pinsOnly?: boolean; refresh?: boolean }
const row = (id: string, pinned: boolean) => ({ id, session_id: id, title: id, pinned })
const signal = () => new AbortController().signal
function gateway(answer: (q: Request) => unknown) {
  const calls: Request[] = []
  Object.assign(globalThis, {
    window: { hq: { call: async (_: string, q: Request) => { calls.push(q); return answer(q) } } },
    localStorage: { getItem: () => null, setItem: () => {} },
  })
  return calls
}

test('the pinned index is read in at most four pages', async () => {
  const calls = gateway((q) => ({ sessions: [row('p' + (q.cursor ?? 0), true)], next_cursor: String(Number(q.cursor ?? 0) + 1) }))
  const rows = await pinnedRows('jasper', signal())
  assert.equal(calls.length, 4)
  assert.ok(calls.every((c) => c.scope === 'pinned'))
  assert.deepEqual(rows.map((r) => r.id), ['p0', 'p1', 'p2', 'p3'])
})

test('a gateway without the index is paged past the first page, at most ten times', async () => {
  const calls = gateway((q) => {
    if (q.scope) throw Error('no local history index')
    const n = Number(q.cursor ?? 0)
    return { sessions: [row('chat' + n, n % 3 === 0), row('other' + n, false)], next_cursor: String(n + 1) }
  })
  const rows = await pinnedRows('jasper', signal())
  assert.equal(calls.filter((c) => !c.scope).length, 11)
  assert.deepEqual(rows.map((r) => r.id), ['chat0', 'chat3', 'chat6', 'chat9'])
})

test('an unfinished lookup keeps rows already held, unless a page showed them unpinned', async () => {
  gateway((q) => {
    if (q.scope) throw Error('no local history index')
    if (q.cursor) throw Error('offline')
    return { sessions: [row('unpinned', false)], next_cursor: '1' }
  })
  const rows = await pinnedRows('jasper', signal(), () => [row('unpinned', true), row('older', true)] as never)
  assert.deepEqual(rows.map((r) => r.id), ['older'])
})

test('a read that answers nothing fails, so the caller keeps what it shows', async () => {
  gateway(() => { throw Error('offline') })
  await assert.rejects(pinnedRows('jasper', signal(), () => [row('older', true)] as never))
})


test('returning to Pinned only rechecks the fallback without warming an unopened directory', async () => {
  const calls = gateway((q) => {
    if (q.scope) throw Error('no local history index')
    return { sessions: [row('sample', !!q.refresh)] }
  })
  assert.deepEqual(await pinnedRows('jasper', signal()), [])
  assert.deepEqual((await pinnedRows('jasper', signal(), undefined, true)).map(r => r.id), ['sample'])
  assert.deepEqual(calls.map(q => [!!q.pinsOnly, !!q.refresh]), [
    [false, false], [true, false], [false, false], [true, true],
  ])
})
