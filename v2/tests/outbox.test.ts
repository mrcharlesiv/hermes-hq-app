import { transmit } from '../electron/transmit'
import test from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Outbox } from '../electron/outbox'
import { SealedFile, Continuity } from '../electron/continuity'
import { firstChatHome } from '../electron/chatPartition'
import type { Files } from '../electron/files'
import { Recovery } from '../electron/recovery'
import { queueWords, type OutboxEntry } from '../src/shared/outbox'
import { allowsRead } from '../src/shared/readOnly'
import type { FileGrant } from '../electron/files'
import type { Attachment } from '../src/shared/types'

const cipher = {
  isEncryptionAvailable: () => true,
  encryptString: (s: string) => Buffer.from(s).reverse(),
  decryptString: (b: Buffer) => Buffer.from(b).reverse().toString(),
}
const files = {
  draftGrant: (id: string): FileGrant => {
    if (id !== 'picked') throw Error('Choose this file again.')
    return { file: { id, name: 'plan.txt', mime: 'text/plain', bytes: 4 }, fingerprint: 'one' }
  },
  recover: async (grant: FileGrant): Promise<Attachment> => ({ ...grant.file, id: 'restored' }),
}
const entry = (id: string, text = id, more: Partial<OutboxEntry> = {}): OutboxEntry => ({
  id,
  text,
  profile: 'otto',
  key: 'otto::',
  files: [],
  ...more,
})
function setup(t: { after(fn: () => void): void }) {
  const root = mkdtempSync(join(tmpdir(), 'hq-outbox-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const homes: Record<string, string> = { otto: '/Users/me/otto', wren: '/Users/me/wren' }
  const recovery = new Recovery(root, cipher, (profile) => homes[profile])
  const open = () =>
    new Outbox(
      root,
      cipher,
      (profile) => homes[profile],
      files,
      () => new Set(recovery.list().map((r) => r.id)),
    )
  const send = async (
    box: Outbox,
    id: string,
    deliver = async () => ({ sid: 's', status: 'started', run: 'r' }),
  ) => {
    const payload = await box.draft({ profile: 'otto', id })
    box.expect(payload)
    return recovery.track(
      payload,
      () => {
        box.handoff(payload)
        return deliver()
      },
      () => assert.fail('journal'),
    )
  }
  return { root, homes, recovery, open, send }
}

test('queued messages keep their order, stay encrypted and leave once', async (t) => {
  const { root, open, send } = setup(t)
  const box = open()
  box.perform({ action: 'add', ...entry('one', 'First note') })
  const items = box.perform({ action: 'add', ...entry('two', 'Second note', { files: ['picked'] }) })
  assert.deepEqual(
    items.map((i) => [i.id, i.text, i.files, i.paused]),
    [
      ['one', 'First note', [], false],
      ['two', 'Second note', ['plan.txt'], false],
    ],
  )
  assert(!JSON.stringify(items).includes('fingerprint'))
  assert(!readFileSync(join(root, 'outbox.bin'), 'utf8').includes('First note'))
  const twice = await box.draft({ profile: 'otto', id: 'one' })
  await send(box, 'one')
  assert.throws(() => box.expect(twice), /already sent/)
  assert.throws(() => box.handoff(twice), /already sent/)
  assert.deepEqual(
    box.list().map((i) => i.id),
    ['two'],
  )
  assert.deepEqual(
    (await box.draft({ profile: 'otto', id: 'two' })).files.map((f) => f.id),
    ['restored'],
  )
})

test('a chosen message goes ahead of its own chat only', (t) => {
  const { open } = setup(t)
  const box = open()
  for (const [id, key] of [
    ['other', 'otto::side'],
    ['one', 'otto::'],
    ['two', 'otto::'],
    ['three', 'otto::'],
  ])
    box.perform({ action: 'add', ...entry(id, id, { key }) })
  const ids = (id: string) => box.perform({ action: 'first', profile: 'otto', id }).map((i) => i.id)
  assert.deepEqual(ids('three'), ['other', 'three', 'one', 'two'])
  assert.deepEqual(ids('three'), ['other', 'three', 'one', 'two'])
  assert.deepEqual(ids('other'), ['other', 'three', 'one', 'two'])
  assert.deepEqual(
    open()
      .list()
      .map((i) => i.id),
    ['other', 'three', 'one', 'two'],
  )
  assert.throws(() => box.perform({ action: 'first', profile: 'wren', id: 'one' }), /already sent/)
  assert.throws(() => box.perform({ action: 'first', profile: 'otto', id: 'gone' }), /already sent/)
  assert.equal(allowsRead('outbox', { action: 'first', profile: 'otto', id: 'one' }), false)
})

test('a queue read back after a restart waits for the person', (t) => {
  const { open } = setup(t)
  open().perform({ action: 'add', ...entry('one') })
  const next = open()
  assert.equal(next.list()[0].paused, true)
  assert.equal(next.perform({ action: 'resume', profile: 'otto', key: 'otto::' })[0].paused, false)
  assert.equal(next.perform({ action: 'pause', profile: 'otto', key: 'otto::' })[0].paused, true)
  next.perform({ action: 'add', ...entry('two') })
  const one = next.perform({ action: 'resume', profile: 'otto', key: 'otto::', id: 'one' })
  assert.deepEqual(one.map((i) => i.paused), [false, false])
  assert.deepEqual(next.perform({ action: 'pause', profile: 'otto', key: 'otto::', id: 'two' }).map((i) => i.paused), [false, true])
})

test('a lost response leaves the message with the recovery journal, never the queue', async (t) => {
  const { open, send, recovery } = setup(t)
  const box = open()
  box.perform({ action: 'add', ...entry('one') })
  await assert.rejects(
    send(box, 'one', async () => {
      throw Error('connection closed')
    }),
  )
  assert.deepEqual(box.list(), [])
  assert.deepEqual(open().list(), [])
  assert.deepEqual(
    recovery.list().map((r) => r.id),
    ['one'],
  )
})

test('a crash between the journal and the handoff does not send the message again', async (t) => {
  const { root, homes, open, recovery } = setup(t)
  const box = open()
  box.perform({ action: 'add', ...entry('one') })
  const payload = await box.draft({ profile: 'otto', id: 'one' })
  void recovery.track(
    payload,
    () => new Promise<never>(() => {}),
    () => {},
  )
  // A new process sees both files.
  const journal = new Recovery(root, cipher, (profile) => homes[profile])
  const next = new Outbox(
    root,
    cipher,
    (profile) => homes[profile],
    files,
    () => new Set(journal.list().map((r) => r.id)),
  )
  assert.deepEqual(next.list(), [])
  await assert.rejects(next.draft({ profile: 'otto', id: 'one' }), /already sent/)
  next.perform({ action: 'list', profiles: ['otto'] })
  journal.dismiss('one', 'otto')
  assert.deepEqual(next.list(), [])
})

test('the queue belongs to its Bot and survives a cold offline start', (t) => {
  const { homes, open } = setup(t)
  const box = open()
  box.perform({ action: 'list', profiles: ['otto', 'wren', 'nobody'] })
  delete homes.otto
  const cold = open()
  assert.equal(cold.perform({ action: 'add', ...entry('one') }).length, 1)
  assert.throws(
    () => cold.perform({ action: 'add', ...entry('two', 'x', { profile: 'nobody', key: 'nobody::' }) }),
    /Reconnect before/,
  )
  homes.otto = '/Users/me/replaced'
  assert.deepEqual(cold.list(), [])
  homes.otto = '/Users/me/otto'
  assert.equal(cold.list().length, 1)
  cold.forget('otto')
  assert.deepEqual(cold.list(), [])
})

test('messages can be edited, cancelled and follow a new chat to its session', async (t) => {
  const { open } = setup(t)
  const box = open()
  box.perform({
    action: 'add',
    ...entry('one', 'Draft words', { key: 'otto::draft-', fresh: true, draftTitle: 'Plan' }),
  })
  assert.throws(
    () => box.perform({ action: 'edit', profile: 'otto', id: 'one', text: ' ' }),
    /Enter a message/,
  )
  assert.throws(() => box.perform({ action: 'edit', profile: 'wren', id: 'one', text: 'No' }), /already sent/)
  box.perform({ action: 'edit', profile: 'otto', id: 'one', text: 'New words' })
  const [item] = box.perform({ action: 'move', profile: 'otto', key: 'otto::draft-', to: 'otto::s9' })
  assert.deepEqual([item.key, item.requested, item.text], ['otto::s9', 's9', 'New words'])
  const payload = await box.draft({ profile: 'otto', id: 'one' })
  assert.deepEqual([payload.fresh, payload.draftTitle, payload.outbox], [undefined, undefined, true])
  assert.deepEqual(box.perform({ action: 'remove', profile: 'otto', id: 'one' }), [])
})

test('renderer input is checked before anything is stored', (t) => {
  const { root, open } = setup(t)
  const box = open()
  const add = (more: Partial<OutboxEntry>) => () =>
    box.perform({ action: 'add', ...entry('one', 'Hello', more) })
  assert.throws(add({ key: 'wren::' }), /valid chat/)
  assert.throws(add({ profile: 'room:a', key: 'room:a::' }), /valid chat/)
  assert.throws(add({ files: ['/Users/me/secret.txt'] }), /again/)
  assert.throws(add({ text: ' ' }), /Enter a message/)
  assert.throws(add({ text: 'x'.repeat(256 * 1024 + 1) }), /too long/)
  assert(!existsSync(join(root, 'outbox.bin')))
})

test('a read-only gateway can review and cancel, never add or resume', () => {
  assert.deepEqual(
    ['list', 'remove', 'pause', 'add', 'edit', 'resume', 'move'].map((action) =>
      allowsRead('outbox', { action }),
    ),
    [true, true, true, false, false, false, false],
  )
})

test('the heading matches the iPhone queue card', () => {
  assert.deepEqual(
    [
      queueWords(1, false),
      queueWords(3, false),
      queueWords(1, true),
      queueWords(2, true),
      queueWords(1, false, true),
      queueWords(2, false, true),
      queueWords(1, true, true),
    ].map((w) => w.text.replace('%@', String(w.count))),
    [
      'Queued',
      '3 Queued',
      'Queue Paused',
      'Queue Paused · 2 Messages',
      'Queued · Sends After This Reply',
      '2 Queued · Send After This Reply',
      'Queue Paused',
    ],
  )
})

test('a queued reply keeps the message it answers through a relaunch and an edit', async (t) => {
  const { open } = setup(t)
  const replyTo = { author: 'assistant' as const, excerpt: 'Two samples fit.', row_id: 42 }
  const box = open()
  box.perform({ action: 'add', ...entry('one', 'Order both', { replyTo }) })
  box.perform({ action: 'add', ...entry('two', 'Plain', { replyTo: { ...replyTo, row_id: 0 } }) })
  box.perform({ action: 'edit', profile: 'otto', id: 'one', text: 'Order one' })
  const later = open()
  const draft = await later.draft({ profile: 'otto', id: 'one' })
  assert.deepEqual([draft.text, draft.replyTo], ['Order one', replyTo])
  assert.equal((await later.draft({ profile: 'otto', id: 'two' })).replyTo, undefined)
})

const first = { gateway: 'desk', account: 'amber', adopt: true }
const second = { gateway: 'desk', account: 'green', adopt: false }

test('Only the first local binding adopts the single release queue and its sealed files', async t => {
  const { root, open, homes } = setup(t)
  assert.equal(firstChatHome(root, first.gateway, first.account), true)
  assert.equal(firstChatHome(root, second.gateway, second.account), false)
  assert.equal(firstChatHome(root, first.gateway, first.account), true)
  const home = () => homes.otto
  const queue = (scope: typeof first) => new Outbox(root, cipher, home, files, undefined, scope)
  const continuity = (scope?: typeof first) => new Continuity(root, cipher, files as unknown as Files, home, undefined, scope)
  continuity().remember({ profile: 'otto', key: 'otto::', ids: ['picked'] })
  open().perform({ action: 'add', ...entry('old', 'Words', { key: 'otto::draft-new', fresh: true }) })
  assert.deepEqual(queue(second).list(), [])
  assert.deepEqual(continuity(second).index(), [])
  const a = queue(first)
  assert.equal(a.list()[0].paused, true)
  assert.equal(continuity(first).index()[0].labels[0].name, 'plan.txt')
  assert.throws(() => queue(second).perform({ action: 'edit', profile: 'otto', id: 'old', text: 'Bad' }))
  queue(second).forget('otto')
  continuity(second).forget('otto')
  assert.equal(continuity().index().length, 1)
  a.perform({ action: 'edit', profile: 'otto', id: 'old', text: 'New' })
  assert.equal(open().list()[0].text, 'New')
  open().perform({ action: 'move', profile: 'otto', key: 'otto::draft-new', to: 'otto::saved' })
  assert.equal(queue(first).list()[0].key, 'otto::saved')
  const disk = new SealedFile<{ items: { address: unknown }[] }>(root, cipher, 'outbox')
  assert.deepEqual(disk.read()?.items[0].address, { gateway: 'desk', account: 'amber', profile: 'otto',
    submission: 'old', conversation: JSON.stringify(['saved', null]) })
  delete homes.otto
  assert.equal(queue(first).list()[0].id, 'old')
  assert.deepEqual(queue(second).list(), [])
})

test('Failed verification keeps the release queue readable, retries migration and preserves malformed neighbors', t => {
  const { root, open, homes } = setup(t)
  open().perform({ action: 'add', ...entry('one') })
  const disk = new SealedFile<{ items: { address?: unknown }[] }>(root, cipher, 'outbox')
  const saved = disk.read()!
  const broken = { address: 17 }
  saved.items.push(broken)
  disk.save(saved)
  const original = readFileSync(join(root, 'outbox.bin'))
  const damaged = { ...cipher, encryptString: () => Buffer.from('invalid') }
  const box = (vault: typeof cipher) => new Outbox(root, vault, () => homes.otto, files, undefined, first)
  assert.equal(box(damaged).list()[0].text, 'one')
  assert.deepEqual(readFileSync(join(root, 'outbox.bin')), original)
  assert.equal(box(cipher).list().length, 1)
  assert.ok(disk.read()?.items[0].address)
  box(cipher).forget('otto')
  assert.deepEqual(disk.read()?.items, [broken])
})

test('Uncertain journal wins over a duplicate queue copy without any replay or foreign removal', async t => {
  const { root, open, homes, recovery } = setup(t)
  const home = () => homes.otto
  open().perform({ action: 'add', ...entry('same') })
  const payload = await open().draft({ profile: 'otto', id: 'same' })
  await recovery.track({ ...payload, sid: 'saved' }, async assign => {
    assign('saved', payload.text)
    return { sid: 'saved', run: 'run', status: 'unknown', failure: { stage: 'unanswered' as const, retry: false } }
  }, () => assert.fail())
  const journal = (scope: typeof first) => new Recovery(root, cipher, home, undefined, undefined, scope)
  const box = new Outbox(root, cipher, home, files, () => journal(first).journaled(), first)
  assert.deepEqual(journal(second).list(), [])
  journal(second).dismiss('same', 'otto')
  journal(second).forget('otto')
  assert.deepEqual(box.perform({ action: 'list', profiles: ['otto'] }), [])
  assert.equal(journal(first).list()[0].failure?.retry, false)
  assert.equal((await journal(first).draft('otto', 'same')).retryToken, undefined)
  assert.deepEqual(recovery.list()[0].failure, { stage: 'unanswered', retry: false })
  journal(first).dismiss('same', 'otto')
  assert.deepEqual(open().list(), [])
})

test('A full journal cannot consume a queued message or start its upload', async t => {
  const { root, open, homes } = setup(t)
  open().perform({ action: 'add', ...entry('one') })
  const journal = new Recovery(root, { ...cipher, encryptString: () => { throw Error('full') } }, () => homes.otto,
    undefined, undefined, first)
  const payload = await open().draft({ profile: 'otto', id: 'one' })
  let calls = 0
  await assert.rejects(journal.track(payload, async () => { calls++; return {} }, () => {}), /safely/)
  assert.equal(calls, 0)
  assert.equal(open().list()[0].text, 'one')
})


const roster = {action:'list',profiles:['otto']} as const
const resume = {action:'resume',profile:'otto',key:'otto::'} as const
function waiting(t: import('node:test').TestContext) {
  const {root, homes} = setup(t)
  const home = () => homes.otto
  const journal = new Recovery(root,cipher,home,undefined,undefined,first)
  const window = (scope=first) => new Outbox(root,cipher,home,files,()=>journal.journaled(),scope)
  const box = window()
  for (const id of ['one','two']) box.perform({action:'add',...entry(id),session:'main'})
  const start = () => { const b=window(); b.note(roster.profiles); return b }
  return {window,box,start,journal,homes,root}
}
test('own waiting: after roster only on the exact Bot generation, gateway and account',t=>{
  const {window,homes,start}=waiting(t)
  assert.ok(window().list().every(row=>row.paused))
  assert.deepEqual(window(second).list(),[])
  assert.deepEqual(window({...first,gateway:'another'}).list(),[])
  const home = homes.otto
  delete homes.otto
  assert.ok(start().list().every(row=>row.paused))
  homes.otto='replacement'; assert.deepEqual(start().list(),[])
  homes.otto=home; assert.deepEqual(start().list().map(r=>[r.session,r.paused]),[['main',false],['main',false]])
})
for(const change of ['pause','edit','session','legacy-edit'] as const)
test(`own waiting: ${change} fences a second window before claim and survives another restart`,async t=>{
  const {box,start,root}=waiting(t)
  const other=start()
  const q={...await other.draft({profile:'otto',id:'one'}),sid:'main'}
  if(change==='pause') box.perform({...resume,action:'pause'})
  if(change==='edit') box.perform({action:'edit',profile:'otto',id:'one',text:'new'})
  if(change==='legacy-edit') {
    const disk=new SealedFile<{items:{text:string}[]}>(root,cipher,'outbox')
    const saved=disk.read()!;saved.items[0].text='edited by older version';disk.save(saved)
  }
  if(change==='session') assert.throws(()=>other.expect({...q,sid:'changed'}))
  assert.throws(()=>other.expect(q))
  assert.equal(start().list()[0].paused,true)
  if(change==='pause') {
    box.perform(resume)
    assert.deepEqual(start().list().map(i=>i.paused),[false,false])
  }
})
for(const crash of [false,true]) test(`own waiting: two windows and a journal-first handoff (crash=${crash})`,async t=>{
  const {start,journal}=waiting(t)
  const a=start(),b=start()
  const q={...await a.draft({profile:'otto',id:'one'}),sid:'main'}
  a.expect(q)
  let submits=0
  const submit=async (assign: Parameters<Parameters<typeof transmit>[2]>[0])=>{
    assign('main','one'); submits++
    return {sid:'main',status:'started' as const,run:'run'}
  }
  if (crash) {
    // Capture the journal after it owns a retry, before dropping the queue copy.
    await journal.track(q,async ()=>{throw Error('quit')},()=>assert.fail(),
      ()=>({stage:'unsent',retry:true,token:'receipt'})).then(()=>assert.fail(),e=>assert.match(e.message,/quit/))
    assert.deepEqual(start().list().map(r=>[r.id,r.paused]),[['two',false]])
    const retry=await journal.draft('otto','one')
    await transmit(journal,retry,submit,()=>assert.fail())
    await assert.rejects(transmit(journal,retry,submit,()=>assert.fail()))
  } else {
    await transmit(journal,q,async assign=>{ a.handoff(q);return submit(assign) },()=>assert.fail())
  }
  assert.throws(()=>b.expect(q))
  assert.equal(submits,1)
  assert.equal(journal.list().length,0)
  assert.deepEqual(start().list().map(r=>[r.id,r.paused]),[['two',false]])
})

test('allocations fence sealed grants, queue moves and released session assignments', async t => {
  const { unsentKey } = await import('../src/shared/unsent')
  const {root, homes} = setup(t)
  const home = () => homes.otto
  const queue = () => new Outbox(root, cipher, home, files, undefined, first)
  const continuity = () => new Continuity(root, cipher, files as unknown as Files, home, undefined, first)
  const key = 'otto::draft-project-garden', profile = 'otto'
  const a = unsentKey(profile,{project:'garden'},crypto.randomUUID())
  const b = unsentKey(profile,{project:'garden'},crypto.randomUUID())
  const primary = {key,profile,localKey:a}, other = {key:b,profile}
  for (const [i,ref] of [primary,other].entries()) {
    continuity().remember({...ref,ids:['picked']})
    queue().perform({action:'add',...entry('id'+i,'hello',{...ref,fresh:true, files:['picked']})})
  }
  const restored = continuity()
  assert.deepEqual(restored.index('batch').map(r => r.localKey ?? r.key),[b,a])
  assert.equal(await restored.restore({...primary,localKey:b,generation:'batch'}),undefined)
  restored.endRestore()
  assert.throws(() => restored.remember({...primary,localKey:b,ids:[]}))
  assert.throws(() => restored.remember({...primary,key:'otto::draft-new',ids:[]}))
  assert.equal(queue().perform({action:'move',...primary,localKey:b,to:'otto::wrong'})[0].key,key)
  const moved = queue().perform({action:'move',...primary,to:'otto::saved'})
  assert.deepEqual(moved.map(r => [r.id,r.localKey ?? r.key,r.files]),[
    ['id0','otto::saved',['plan.txt']],['id1',b,['plan.txt']]])
  const disk = new SealedFile<{ items: { address: {submission:string};localKey?:string }[] }>(root,cipher,'outbox')
  const state = disk.read()!
  assert.equal(state.items[0].address.submission,'id0')
  state.items[0].localKey = a
  disk.save(state)
  assert.equal(queue().list()[0].key,'otto::saved')
  assert.equal(disk.read()?.items[0].localKey,undefined)
})
