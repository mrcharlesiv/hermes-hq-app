import assert from 'node:assert/strict'
import test from 'node:test'
import { LinkedChats, type LinkedClient } from '../electron/linkedChat'
import { emptyThread } from '../src/shared/messages'
import type { LinkedView } from '../src/shared/linkedBots'
import type { Bot, DesktopEvent } from '../src/shared/types'

function fixture() {
  const views: LinkedView[] = []
  let notify!: (e: DesktopEvent) => void
  let sid = 'first', account = 'one', count = 0
  let rosterWait: Promise<void> | undefined
  const chats = new LinkedChats('window', { read: () => [], save() {} }, async () => [],
    (_, emit) => {
      notify = emit
      return {
        owner: { account, generation: 'lease' }, hermes: true,
        roster: async () => { await rosterWait; return [{ id: 'jasper', name: 'Jasper', session: sid } as Bot] },
        mainSession: async () => sid,
        send: async () => assert.fail('an opening cannot send'),
        open: async ({ profile }) => ({ ...emptyThread(profile), sid, storedId: sid, generation: 1,
          rows: [{ id: 'row:1', role: 'assistant', time: 1, text: 'Old end' }] }),
        close() {},
      } as LinkedClient
    }, () => false, (_, view) => views.push(view))
  return {
    chats, views, replace: () => { sid = 'second' }, signIn: () => { account = 'two' },
    pause() { let release!: () => void; rosterWait = new Promise<void>(r => { release = r }); return release },
    reply: () => notify({ kind: 'chat', profile: 'jasper', sid, type: 'message.complete', run: 'new',
      payload: { text: 'Last words', status: 'completed' } }),
    open: async (source = 'peer') => {
      views.length = 0
      await chats.request({ action: 'open', token: 'visit' + ++count,
        ...chats.offerBot(source, { profile: 'jasper', name: 'Jasper', individual: true },
          () => true, () => {}, () => sid) })
      assert.ok(views.every(v => !v.opening || (!v.owner && !v.writable)))
      return views[0]?.opening?.at(-1)?.text
    },
  }
}

test('immediate return after a live completion paints the last words, not the pre-run transcript', async () => {
  const f = fixture()
  await f.open()
  f.reply()
  f.chats.close()
  assert.equal(await f.open(), 'Last words')
  f.chats.close()
})

test('a later stored answer refreshes a pending return without a second open; revocation withdraws it', async () => {
  const f = fixture()
  let page: { at: number; rows: import('../src/shared/types').Message[] } | undefined
  let valid = true
  f.chats.openingSource = () => valid ? { session: 'first', account: 'one', generation: 'A', page } : undefined
  await f.open()
  f.chats.close()
  const release = f.pause()
  const opening = f.open()
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(f.views.at(-1)?.opening?.at(-1)?.text, 'Old end')
  page = { at: Date.now() + 1, rows: [
    { id: 'row:1', role: 'assistant', time: 1, text: 'Old end' },
    { id: 'row:2', role: 'assistant', time: 2, text: 'New end' },
  ] }
  f.chats.revalidate()
  assert.deepEqual(f.views.at(-1)?.opening?.map(r => r.text), ['Old end', 'New end'])
  valid = false
  f.chats.revalidate()
  assert.deepEqual(f.views.at(-1)?.opening, [])
  release()
  await opening
  f.chats.close()
})

for (const why of ['person', 'generation', 'removed Bot', 'read revoked', 'vault lock']) {
  test('withdraw an outstanding one-shot offer before it mounts: ' + why, async () => {
    const f = fixture()
    let source: { account: string; session: string; generation: string } | undefined =
      { session: 'first', account: 'one', generation: 'A' }
    let valid = true
    f.chats.openingSource = () => source
    await f.open()
    f.chats.close()
    const paints: [string, string | undefined][] = []
    f.chats.firstPaint = (ticket, rows) => paints.push([ticket, rows.at(-1)?.text])
    const { browse } = f.chats.offerBot('peer', { profile: 'jasper', name: 'Jasper', individual: true },
      () => valid, () => {}, () => 'first')
    if (why === 'person') source.account = 'two'
    if (why === 'generation') source.generation = 'B'
    if (why === 'removed Bot') source = undefined
    if (why === 'read revoked') valid = false
    if (why === 'vault lock') f.chats.clearOpenings()
    f.chats.revalidate()
    assert.deepEqual(paints, [[browse, 'Old end'], [browse, undefined]])
    f.chats.clearBrowse()
  })
}

for (const reason of ['unrelated', 'owner', 'source', 'session', 'account', 'same names on another gateway']) {
  test('opening isolation: ' + reason, async () => {
    const f = fixture()
    await f.open()
    f.chats.close()
    if (reason === 'session') f.replace()
    else if (reason === 'account') f.signIn()
    else f.chats.invalidate(reason === 'owner' ? 'window' : reason === 'source' ? 'peer' : 'third')
    assert.equal(await f.open(reason.startsWith('same') ? 'third' : 'peer'), reason === 'unrelated' ? 'Old end' : undefined)
    f.chats.close()
  })
}
