import assert from 'node:assert/strict'
import test from 'node:test'
import { LinkedChats, type LinkedClient } from '../electron/linkedChat'
import { conversationClient } from '../electron/conversationClient'
import { GatewaySourceBroker } from '../electron/gatewaySourceBroker'
import { emptyThread } from '../src/shared/messages'
import {
  linkedDraftKey,
  type LinkedRequest,
  type LinkedSource,
  type LinkedView,
} from '../src/shared/linkedBots'
import type { Attachment, Bot, DesktopEvent } from '../src/shared/types'

function fixture(cached = false) {
  const sources = ['A', 'B'].map(id => ({id, name:'Jasper', generation:'1', permissions:'write',
    read:async () => ({state:'online' as const, bots:[]}), close() {}}))
  const broker = new GatewaySourceBroker(() => sources)
  const saved: LinkedSource[] = sources.map(s => ({id:s.id, name:s.id, all:false,
    bots:[{profile:'jasper', name:'Jasper', individual:true}]}))
  const calls: {source:string; operation:string; input?:unknown}[] = []
  const emits = new Map<string, (event: DesktopEvent) => void>()
  let beforeSend = async () => {}
  let picked: Attachment[] = []
  const chats = new LinkedChats(
    'window',
    { read: () => saved, save() {} },
    async () =>
      sources.map((s) => ({
        id: s.id,
        name: s.id,
        state: 'online' as const,
        bots: [{ profile: 'jasper', name: 'Jasper', unread: 0, working: false }],
      })),
    (id, emit) =>
      conversationClient(broker, 'account-' + id, id, (source, check): LinkedClient => {
        emits.set(source, emit)
        const log = (operation: string, input?: unknown) => {
          check()
          calls.push({ source, operation, input })
        }
        return {
          hermes: true,
          http: async (input) => {
            log('http', input)
            return {}
          },
          roster: async () => [{ id: 'jasper', name: 'Jasper' } as Bot],
          mainSession: async () => 'same-session',
          open: async (input) => {
            log('history', input)
            const sid = input.sid || 'same-session'
            return { ...emptyThread('jasper'), sid, storedId: sid, generation: 1, ...(cached ? { cachedAt: 4000 } : {}),
              rows: input.sid ? [{ id: 'm1', role: 'assistant' as const, text: 'Notes ready.', time: 5000 }] : [] }
          },
          readMark: async (profile, sid, through, current, main) => {
            if (current()) log('read', { profile, sid, through, main })
          },
          sessions: async () => {
            log('sessions')
            return { scope: 'stored', sessions: [{ id: 'notes', session_id: 'notes', source: 'gui', title: 'Notes', started_at: null, running: false, message_count: 1 }] }
          },
          send: async (input, _assigned, upload) => {
            await beforeSend()
            upload.commit()
            log('send', input)
            return { sid: 'same-session', status: 'started', run: input.id }
          },
          supportsSide: () => true,
          queue: async (...input) => {
            log('queue', input)
            return {}
          },
          side: async () => {
            throw Error('No side chat requested.')
          },
          stop: async (...input) => {
            log('stop', input)
          },
          answer: async (input) => {
            log('answer', input)
          },
          model: async (input) => {
            log('model', input)
          },
          pick: async (_remaining, files) => {
            log('pick', files)
            return picked
          },
          save: async (...input) => {
            log('save', input)
          },
          close() {},
        }
      }),
    () => false,
    () => {},
  )
  async function open(id: string, token = id) {
    await chats.list({})
    return (await chats.request({ action: 'open', id, profile: 'jasper', token }))!
  }
  const request = (view: LinkedView, action: object, token = 'B') =>
    chats.request({
      ...action,
      token,
      owner: view.owner,
      scope: view.scope,
    } as LinkedRequest)
  return {
    broker,
    saved,
    sources,
    chats,
    calls,
    emits,
    open,
    request,
    setPicked(files: Attachment[]) {
      picked = files
    },
    setBeforeSend(fn: () => Promise<void>) {
      beforeSend = fn
    },
  }
}

test('selection-only sends preserve staged files, failure and queue rules on the exact owner', async () => {
  const f = fixture()
  try {
    const view = await f.open('B')
    const file = {
      id: 'fictional-file',
      name: 'sample.txt',
      mime: 'text/plain',
      path: '/tmp/fictional-sample.txt',
      bytes: 12,
    }
    f.setPicked([file])
    const staged = (await f.request(view, {
      action: 'pick',
      files: [{ path: '/tmp/fictional-sample.txt' }],
    }))!
    assert.deepEqual(
      staged.attachments?.map((file) => file.id),
      ['fictional-file'],
    )
    f.setBeforeSend(async () => {
      throw Error('Fictional refusal')
    })
    await assert.rejects(
      f.request(staged, { action: 'send', textOnly: true, text: '> excerpt\n\nReply' }),
      /Fictional refusal/,
    )
    f.setBeforeSend(async () => {})
    const sent = (await f.request(staged, { action: 'send', textOnly: true, text: '> excerpt\n\nReply' }))!
    assert.deepEqual(
      sent.attachments?.map((file) => file.id),
      ['fictional-file'],
    )
    assert.deepEqual(
      (f.calls.find((call) => call.operation === 'send')!.input as { files: unknown[] }).files,
      [],
    )
    const queued = (await f.request(sent, {
      action: 'send',
      queued: true,
      textOnly: true,
      text: '> another\n\nQueued',
    }))!
    assert.deepEqual(
      queued.attachments?.map((file) => file.id),
      ['fictional-file'],
    )
    assert.ok(f.calls.every((call) => call.source === 'B'))
    await assert.rejects(
      f.request(
        { ...queued, owner: { ...queued.owner!, account: 'account-A' } },
        { action: 'send', queued: true, textOnly: true, text: 'Never A' },
      ),
      /changed/,
    )
  } finally {
    f.chats.close()
  }
})

test('two Jasper bots with identical session IDs: send, stop, approval, attach, history and model reach B only', async () => {
  const f = fixture()
  await f.open('A')
  const view = await f.open('B')
  f.calls.length = 0
  await f.request(view, {action:'read'})
  await f.request(view, {action:'pick'})
  await f.request(view, {action:'model', change:{action:'model', model:'fictional', provider:'fixture'}})
  const sent = (await f.request(view, {action:'send', text:'For Jasper B only'}))!
  await f.request(sent, {action:'stop'})
  f.emits.get('B')!({kind:'request', profile:'jasper', sid:'same-session', request:{
    id:'approval', type:'approval', title:'Review fictional action', detail:'fixture', choices:['once','deny'],
    generation:1, frame:'frame', rpc:true,
  }} as DesktopEvent)
  // Read the current projected approval without granting it.
  const reviewed = (await f.request(sent, {action:'sessions'}))!
  assert.ok(reviewed.approval)
  await f.request(reviewed, {action:'answer', ticket:reviewed.approval.ticket, value:'deny'})
  assert.deepEqual(f.calls.map(c => [c.source,c.operation]), [
    ['B','history'],['B','pick'],['B','model'],['B','send'],['B','stop'],['B','sessions'],['B','answer'],
  ])
  f.chats.close()
})

test('an in-flight B send keeps its owner when display title changes; no request reaches A', async () => {
  const f = fixture()
  const view = await f.open('B')
  f.calls.length = 0
  f.setBeforeSend(async () => { f.sources[1].name = 'Another title' })
  await f.request(view, {action:'send', text:'Still B'})
  assert.equal(f.calls.filter(c => c.operation === 'send').length, 1)
  assert.ok(f.calls.every(c => c.source === 'B'))
  f.chats.close()
})

test('selection changes mid-send cancel before commit rather than rerouting to the newly selected Jasper', async () => {
  const f = fixture()
  const view = await f.open('B')
  f.calls.length = 0
  f.setBeforeSend(async () => { await f.open('A') })
  await assert.rejects(f.request(view, {action:'send', text:'Never A'}), /changed/)
  assert.equal(f.calls.filter(c => c.operation === 'send').length, 0)
  f.chats.close()
})

test('missing, forged or stale owner identities reject every operation before the adapter', async () => {
  for (const action of [{action:'send',text:'No'}, {action:'stop'}, {action:'answer',ticket:'old',value:'deny'},
    {action:'read'}, {action:'pick'}, {action:'model',change:{action:'model',model:'fake',provider:'fixture'}}]) {
    const f = fixture()
    const view = await f.open('B')
    f.calls.length = 0
    await assert.rejects(f.request({...view,owner:undefined}, action), /changed/)
    await assert.rejects(f.request({...view,owner:{...view.owner!,account:'account-A'}}, action), /changed/)
    f.sources[1].generation = '2'
    await assert.rejects(f.request(view, action), /changed/)
    assert.deepEqual(f.calls, [])
    f.chats.close()
  }
})

test('returning A → B → A cannot revive a previous conversation handle', async () => {
  const f = fixture()
  const old = await f.open('A', 'old-A')
  await f.open('B')
  await f.open('A', 'new-A')
  f.calls.length = 0
  await assert.rejects(f.request(old, {action:'send',text:'Stale A'}, 'old-A'), /changed/)
  assert.deepEqual(f.calls, [])
  f.chats.close()
})

test('changed permissions and source removal revoke an already-open Jasper, without a fallback', async () => {
  for (const change of ['permission','remove'] as const) {
    const f = fixture()
    const view = await f.open('B')
    f.calls.length = 0
    if (change === 'permission') f.sources[1].permissions = 'read'
    else f.sources.pop()
    assert.doesNotThrow(()=>f.chats.accessChanged('B'))
    await assert.rejects(f.request(view, {action:'pick'}), /changed/)
    await assert.rejects(f.request(view, {action:'send',text:'No fallback'}), /changed/)
    assert.deepEqual(f.calls, [])
    f.chats.close()
  }
})

test('draft keys isolate account, bot and session while surviving connection generations', () => {
  const owner = {account:'account-B', bot:'jasper', session:'same-session', generation:'1'}
  const key = linkedDraftKey(owner)
  assert.notEqual(key, linkedDraftKey({...owner, account:'account-A'}))
  assert.notEqual(key, linkedDraftKey({...owner, bot:'another'}))
  assert.notEqual(key, linkedDraftKey({...owner, session:'another'}))
  assert.equal(key, linkedDraftKey({...owner, generation:'2'} as typeof owner))
})

test('projecting a live browse read never re-enters the offered-row directory resolver', async () => {
  const f = fixture()
  await f.chats.list({})
  const offered = f.chats.offerBot('B', { profile: 'jasper', name: 'Jasper', individual: false }, () => {
    f.broker.sections()
    return true
  }, () => {})
  await f.chats.request({ action: 'open', token: 'browse', ...offered })
  let projections = 0
  Object.assign(f.sources[1], { project: (value: import('../src/shared/gateways').GatewayPresence) => {
    projections++
    f.chats.rowActivity('B', 'jasper')
    return value
  } })
  f.broker.sections()
  assert.equal(projections, 1)
  f.chats.close()
})

test('the list is told about an open chat only when its row would change', async () => {
  const f = fixture()
  assert.equal(f.chats.rowStamp(), '')
  await f.open('B')
  const link = (f.chats as unknown as { link: { thread: ReturnType<typeof emptyThread> } }).link
  const reply = (text: string, time = 6000) => {
    link.thread = { ...link.thread, rows: [{ id: 'row:9', role: 'assistant', text, time }] }
    return f.chats.rowStamp()
  }
  const short = reply('Notes')
  assert.notEqual(reply('Notes ready.'), short)
  // A long reply still being written no longer changes the one line the row shows.
  const long = reply('word '.repeat(80))
  assert.equal(reply('word '.repeat(400)), long)
  assert.notEqual(reply('word '.repeat(400), 7000), long)
  f.chats.close()
  assert.equal(f.chats.rowStamp(), '')
})

test('a visible linked side chat records only its exact saved-session read', async () => {
  const f = fixture()
  const main = await f.open('B')
  await f.request(main, { action: 'sessions' })
  const view = (await f.request(main, { action: 'select', session: 'notes' }))!
  const owner = f.chats.viewing({ profile: 'jasper', session: 'notes', linked: { token: 'B', scope: view.scope, owner: view.owner! } })
  f.calls.length = 0
  await owner.read!(() => true)
  assert.deepEqual(f.calls, [{ source: 'B', operation: 'read', input: { profile: 'jasper', sid: 'notes', through: 5000, main: false } }])
  f.chats.close()
})

test('a cached linked transcript cannot acquire a viewing or read admission', async () => {
  const f = fixture(true)
  try {
    const view = await f.open('B')
    const q = { profile: 'jasper', session: 'same-session', linked: { token: 'B', scope: view.scope, owner: view.owner! } }
    assert.throws(() => f.chats.viewing(q), /changed/)
    assert.equal(f.calls.some(c => c.operation === 'read'), false)
  } finally { f.chats.close() }
})

test('linked viewing validates the main-issued owner, token, scope and saved chat before HTTP', async () => {
  const f=fixture()
  const view=await f.open('B')
  const q={profile:'jasper',session:'same-session',linked:{token:'B',scope:view.scope,owner:view.owner!}}
  const bound=f.chats.viewing(q)
  assert.equal(bound.current(),true)
  f.calls.length=0
  await bound.http({profile:'default',method:'PUT',path:'/api/plugins/hermes-hq-push/viewing/fixture'})
  assert.deepEqual(f.calls.map(c=>[c.source,c.operation]),[['B','http']])
  for(const changed of [{...q,profile:'scout'},{...q,session:'other'},
    {...q,linked:{...q.linked,token:'A'}},{...q,linked:{...q.linked,scope:'stale'}},
    {...q,linked:{...q.linked,owner:{...q.linked.owner,account:'account-A'}}}])
    assert.throws(()=>f.chats.viewing(changed),/changed/)
  f.sources[1].generation='replacement'
  assert.equal(bound.current(),false)
  assert.equal(bound.owner('jasper'),undefined)
  await assert.rejects(bound.http({profile:'default',method:'PUT',path:'/api/plugins/hermes-hq-push/viewing/fixture'}),/changed/)
  assert.equal(f.calls.length,1)
  f.chats.close()
})

test('browse admission is window-owned and never creates a saved link or a fallback session', async () => {
  const a = fixture(),
    b = fixture()
  a.saved.length = 0
  b.saved.length = 0
  let valid = true,
    closed = 0
  const target = a.chats.offerBot(
    'B',
    { profile: 'jasper', name: 'Jasper', individual: false },
    () => valid,
    () => {
      closed++
    },
  )
  await assert.rejects(b.chats.request({ action: 'open', token: 'cross-window', ...target }), /changed/)
  await assert.rejects(
    a.chats.request({ action: 'open', token: 'wrong-source', ...target, id: 'A' }),
    /changed/,
  )
  assert.deepEqual(b.calls, [])
  await assert.rejects(
    a.chats.request({ action: 'open', token: 'foreign-session', ...target, session: 'not-this-bot' }),
    /changed/,
  )
  assert.equal(
    a.calls.some((c) => c.operation === 'history'),
    false,
  )
  const view = (await a.chats.request({ action: 'open', token: 'browse', ...target }))!
  assert.equal(view.owner?.account, 'account-B')
  assert.equal(a.saved.length, 0)
  const binding = a.chats.viewing({
    profile: 'jasper',
    session: 'same-session',
    linked: { token: 'browse', scope: view.scope, owner: view.owner! },
  })
  assert.equal(binding.current(), true)
  valid = false
  assert.equal(binding.current(), false)
  await assert.rejects(a.request(view, { action: 'send', text: 'Never fallback' }, 'browse'), /changed/)
  a.chats.clearBrowse()
  assert.equal(closed, 1)
  await assert.rejects(a.chats.request({ action: 'open', token: 'stale', ...target }), /changed/)
  a.chats.close()
  b.chats.close()
})

test('a stale browse token cannot fall back to a separately saved membership', async () => {
  const f = fixture()
  await f.chats.list({})
  const offered = f.chats.offerBot(
    'B',
    { profile: 'jasper', name: 'Jasper', individual: false },
    () => true,
    () => {},
  )
  // This fixture already has Jasper B saved as a link. Browse grants still
  // have their own lifetime and may never borrow that independent admission.
  await assert.rejects(
    f.chats.request({ action: 'open', token: 'forged-browse', ...offered, browse: 'wrong' }),
    /changed/,
  )
  f.chats.clearBrowse()
  await assert.rejects(f.chats.request({ action: 'open', token: 'retired-browse', ...offered }), /changed/)
  assert.deepEqual(f.calls, [])
  assert.ok((await f.open('B')).owner)
  f.chats.close()
})

for (const joined of [false,true]) test(`open linked row previews the person's words, joined=${joined}`,async()=>{
  const {toMessages} = await import('../src/shared/messages')
  const {mixedPictures} = await import('./support/mixed-pictures')
  const f=fixture(), text='Check the dots.', raw=text+'\n\n[Sent from HQ on iPhone]'
  await f.open('B')
  try {
    const link=(f.chats as unknown as {link:{thread:ReturnType<typeof emptyThread>}}).link
    const {content,display_metadata}=mixedPictures(undefined,raw)
    const rows=toMessages([joined ? {row_id:71,role:'user',row_kind:'message',content,display_metadata} :
      {row_id:71,role:'user',row_kind:'message',content:raw,display_metadata:{submission_id:'demo-71'}}])
    link.thread={...link.thread,rows}
    assert.equal(f.chats.rowPreview('B','jasper'),text)
    assert.equal(f.chats.rowPreview('A','jasper'),undefined)
    assert.equal(JSON.parse(f.chats.rowStamp())[2],text)
  } finally {f.chats.close()}
})
