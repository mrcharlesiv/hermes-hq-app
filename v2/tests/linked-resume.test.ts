import assert from 'node:assert/strict'
import test from 'node:test'
import { GatewayTransportError } from '../vendor/hermes/gateway-failure'
import { JsonRpcGatewayError } from '../vendor/hermes/json-rpc-channel'
import { LinkedChats, type LinkedClient } from '../electron/linkedChat'
import { conversationClient } from '../electron/conversationClient'
import { GatewaySourceBroker } from '../electron/gatewaySourceBroker'
import { emptyThread } from '../src/shared/messages'
import { linkedDraftKey, type LinkedSource, type LinkedView } from '../src/shared/linkedBots'
import { memoRate } from '../src/shared/voiceMemo'
import type { Attachment, Bot } from '../src/shared/types'

const file = {id:'fictional-file', name:'sample.txt', mime:'text/plain', path:'/tmp/fictional-sample.txt', bytes:12} as Attachment

function silence() {
  const data = new ArrayBuffer(44 + memoRate * 2), head = new DataView(data)
  for (const [at, value] of [[0, 0x52494646], [8, 0x57415645], [12, 0x666d7420], [36, 0x64617461]]) head.setUint32(at, value)
  head.setUint32(4, data.byteLength - 8, true); head.setUint32(16, 16, true); head.setUint16(20, 1, true); head.setUint16(22, 1, true)
  head.setUint32(24, memoRate, true); head.setUint32(28, memoRate * 2, true); head.setUint16(32, 2, true); head.setUint16(34, 16, true)
  head.setUint32(40, data.byteLength - 44, true)
  return data
}

function fixture(overrides: Partial<LinkedClient> = {}) {
  const sources = ['A', 'B'].map(id => ({id, name:id, generation:'1', permissions:'write',
    read:async () => ({state:'online' as const, bots:[]}), close() {}}))
  const broker = new GatewaySourceBroker(() => sources)
  const saved: LinkedSource[] = sources.map(s => ({id:s.id, name:s.id, all:false,
    bots:[{profile:'jasper', name:'Jasper', individual:true}]}))
  const state = {account:'first', bot:'jasper', locked:false}
  const published: LinkedView[] = [], sends: unknown[] = [], restored: unknown[] = []
  let released = 0
  const chats = new LinkedChats('window', {read:() => saved, save() {}}, async () => sources.map(s => ({id:s.id, name:s.id,
    state:'online' as const, bots:[{profile:'jasper', name:'Jasper', unread:0, working:false}]})),
    id => conversationClient(broker, state.account + '-' + id, id, (): LinkedClient => ({
      hermes:true,
      roster:async () => [{id:state.bot, name:'Jasper'} as Bot],
      mainSession:async () => 'main',
      open:async () => ({...emptyThread('jasper'), sid:'main', storedId:'main', generation:1}),
      sessions:async () => ({scope:'stored', sessions:[]}),
      send:async input => { sends.push(input); return {sid:'main', status:'started', run:input.id} },
      answer:async () => {},
      pick:async () => [file],
      memo:async () => ({file:{...file, id:'memo', memo:{} as never}, release:() => { released++ }}),
      keep:files => files.map(file => ({file, fingerprint:'same'})),
      restore:async grants => { restored.push(grants); return grants.map(g => g.file) },
      save:async () => {},
      close() {},
      ...overrides,
      ...(id!=='B' && {delivery:undefined,send:async()=>assert.fail('wrong gateway')}),
    } as LinkedClient)), () => state.locked, (_token, view) => published.push(view))
  broker.onChange = () => chats.revalidate()
  chats.source = () => ({ready:true})
  const open = (token: string, resume?: string, id = 'B') =>
    chats.request({action:'open', id, profile:'jasper', token, ...(resume && {resume})}) as Promise<LinkedView>
  async function staged() {
    await chats.list({})
    const view = await open('one')
    await chats.request({action:'pick', token:'one', scope:view.scope, owner:view.owner})
    return view
  }
  const retire = () => { sources[1].generation += '+'; broker.changed('B') }
  // A quit runs no handoff: nothing of this instance may act afterwards.
  const quit = () => { saved.length = 0; chats.close() }
  return {chats, sources, broker, state, published, sends, restored, open, staged, retire, quit, released:() => released}
}

test('an All Gateways text snapshot requires the same account, Bot, lease and session', async () => {
  for (const change of ['none', 'account', 'session', 'token', 'profile', 'invalidate', 'offer']) {
    let account = 'one', sid = 'first', valid = true
    const updates: LinkedView[] = []
    const chats = new LinkedChats('window', { read: () => [], save() {} }, async () => [],
      (_, emit) => ({
        owner: { account, generation: 'lease' }, hermes: true,
        mainSession: async () => sid,
        send: async () => assert.fail('an opening page cannot send'),
        roster: async () => [{ id: 'jasper', name: 'Jasper' } as Bot],
        open: async ({ opening }) => {
          if (opening === 'two' && change === 'offer') valid = false
          emit({ kind: 'openingHistory', profile: opening === 'two' && change === 'profile' ? 'atlas' : 'jasper',
            id: change === 'token' ? 'other' : opening!, sid, rows: [] })
          return { ...emptyThread('jasper'), sid, generation: 1,
            rows: [{ id: 'gateway-id', role: 'assistant', time: 1, text: 'Sample', thought: 'Not public' }] }
        },
        close() {},
      } as LinkedClient), () => false, (_, view) => updates.push(view))
    const open = (token: string) => chats.request({ action: 'open', token,
      ...chats.offerBot('peer', { profile: 'jasper', name: 'Jasper', individual: true }, () => valid, () => {}) })
    await open('one')
    chats.close()
    if (change === 'account') account = 'two'
    if (change === 'session') sid = 'second'
    if (change === 'invalidate') chats.invalidate('peer')
    if (change === 'offer') await assert.rejects(open('two'))
    else await open('two')
    assert.deepEqual(updates.map(v => v.opening), change === 'none' ? [[{ role: 'assistant', text: 'Sample' }]] : [], change)
    chats.close()
  }
})

test('only the current source roster can authorize an inert return before the network lookup', async () => {
  for (const change of ['none', 'account', 'session', 'missing', 'invalidate', 'profile', 'gateway', 'directory']) {
    const updates: LinkedView[] = []
    let account = 'one', visits = 0
    const chats = new LinkedChats('window', { read: () => [], save() {} }, async () => [],
      () => ({
        owner: { account, generation: 'lease' }, hermes: true,
        roster: async () => {
          if (++visits === 2) {
            assert.deepEqual(updates.map(v => v.opening),
              change === 'none' ? [[{ role: 'assistant', text: 'Sample' }]] : [], change)
            assert.deepEqual(updates.map(v => v.openingDraft), change === 'none'
              ? [linkedDraftKey({ account: 'one', bot: 'jasper', session: 'stored' })] : [], change)
            assert.ok(updates.every(v => !v.owner && !v.writable))
          }
          return ['jasper', 'atlas'].map(id => ({ id, name: id, session: 'first' } as Bot))
        },
        mainSession: async () => 'first',
        send: async () => assert.fail('an opening page cannot send'),
        open: async ({ profile }) => ({ ...emptyThread(profile), sid: 'first', storedId: 'stored', generation: 1,
          rows: [{ id: 'gateway-id', role: 'assistant', time: 1, text: 'Sample', thought: 'Not public' }] }),
        close() {},
      } as LinkedClient), () => false, (_, view) => updates.push(view))
    const open = (second: boolean) => chats.request({ action: 'open', token: second ? 'two' : 'one',
      directory: second && change === 'directory',
      ...chats.offerBot(second && change === 'gateway' ? 'other' : 'peer',
        { profile: second && change === 'profile' ? 'atlas' : 'jasper', name: 'Example', individual: true },
        () => true, () => {}, () => change === 'missing' ? undefined : change === 'session' ? 'second' : 'first') })
    await open(false)
    chats.close()
    if (change === 'invalidate') chats.invalidate('peer')
    if (change === 'account') account = 'two'
    await open(true)
    assert.equal(visits, 2)
    chats.close()
  }
})

test('a changed canonical lookup immediately retires the roster-bound text before attach', async () => {
  const updates: LinkedView[] = []
  const chats = new LinkedChats('window', { read: () => [], save() {} }, async () => [],
    (_, emit) => ({
      owner: { account: 'one', generation: 'lease' }, hermes: true,
      roster: async () => [{ id: 'jasper', name: 'Jasper', session: 'first' } as Bot],
      mainSession: async () => 'first',
      send: async () => assert.fail('an opening page cannot send'),
      open: async ({ opening }) => {
        const sid = opening === 'one' ? 'first' : 'replacement'
        emit({ kind: 'openingHistory', profile: 'jasper', id: opening!, sid, rows: [] })
        if (opening !== 'one') assert.deepEqual(updates.map(v => v.opening), [
          [{ role: 'assistant', text: 'Sample' }], [],
          ...(opening === 'three' ? [[{ role: 'assistant', text: 'Replacement' }]] : []),
        ])
        if (opening === 'two') assert.equal(updates.at(-1)?.openingDraft, undefined)
        return { ...emptyThread('jasper'), sid, generation: 1,
          rows: [{ id: 'gateway-id', role: 'assistant', time: 1, text: sid === 'first' ? 'Sample' : 'Replacement' }] }
      },
      close() {},
    } as LinkedClient), () => false, (_, view) => updates.push(view))
  for (const token of ['one', 'two', 'three']) {
    await chats.request({ action: 'open', token,
      ...chats.offerBot('peer', { profile: 'jasper', name: 'Jasper', individual: true }, () => true, () => {}, () => 'first') })
    chats.close()
  }
})

test('a retired connection resumes the same chat once, with its files and no send', async () => {
  const f = fixture()
  await f.staged()
  f.retire()
  assert.equal(f.published.at(-1)!.moved, true)
  assert.equal(f.published.at(-1)!.ready, true)
  const view = await f.open('two', 'one')
  assert.deepEqual(view.attachments!.map(a => a.id), ['fictional-file'])
  assert.equal(view.blocked, undefined)
  assert.equal(f.restored.length, 1)
  assert.equal(f.sends.length, 0)
  // The retired token is spent.
  await assert.rejects(f.open('three', 'one'), /link changed/)
  const count = f.published.length
  f.broker.changed()
  assert.equal(f.published.length, count, 'a healthy chat hears nothing')
  f.chats.close()
})

import { Recovery } from '../electron/recovery'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

for (const opened of [true,false,'close','login','sleep','lock'] as const) test(`linked authority: restart replays only the frozen head before successors (open=${opened})`,async t=>{
  t.mock.timers.enable({apis:['Date','setTimeout']})
  const root = mkdtempSync(join(tmpdir(),'source-replay-'))
  t.after(()=>rmSync(root,{recursive:true,force:true}))
  const cipher = {isEncryptionAvailable:()=>true,encryptString:(s:string)=>Buffer.from(s),decryptString:(b:Buffer)=>b.toString()}
  const admitted = new Map<string,string>()
  const calls:string[] = []
  const make = () => fixture({
    delivery:{journal:new Recovery(root,cipher,()=>'/jasper',undefined,undefined,
      {gateway:'B',account:'first-B',adopt:false},'window'),
      port:(_profile,_sid,current)=>({current,submit:async p=>{
        calls.push(JSON.stringify(p))
        assert.equal(admitted.get(p.input_id!),JSON.stringify(p))
        return {ref:{profile_id:'jasper',session_id:'main'},status:'terminal',admission_id:'receipt'}
      }})},
    queue:async()=>{throw Error('not steering')},confirm:async()=>false,
    send:async (q,assign,upload)=>{
      const p = {input_id:q.id,session_id:'main',text:q.text,api_text:'first context'}
      upload.commit();assign('main',q.text,p)
      calls.push(JSON.stringify(p)); admitted.set(q.id,JSON.stringify(p))
      return {sid:'main',status:'unknown',run:''}
    },
  })
  const tick=async(ms=0)=>{t.mock.timers.tick(ms); await new Promise(resolve=>setImmediate(resolve))}
  const a=make(); await a.chats.list({}); const view=await a.open('one')
  for(const text of ['one','two','three']) {
    await a.chats.request({action:'send',token:'one',scope:view.scope,owner:view.owner,text,automatic:true})
    await tick()
  }
  assert.equal(calls.length,1)
  if (opened==='sleep' || opened==='lock') {
    a.chats.asleep=()=>opened==='sleep'; a.state.locked=opened==='lock'
    a.chats.close(); await tick(1600); await tick(60000)
    assert.equal(calls.length,1)
    a.chats.asleep=()=>false; a.state.locked=false
    await tick(60000); assert.equal(calls.length,2)
    return
  }
  if (opened==='login' || opened==='close') {
    if (opened==='login') { a.chats.invalidate('B'); a.retire() }
    else a.chats.close()
    await tick(1600)
    assert.equal(calls.length,2); assert.equal(calls[0],calls[1]);assert.equal(admitted.size,1)
    for (let i=0;i<8;i++) await tick(60000)
    assert.deepEqual(calls.map(c=>JSON.parse(c).text),['one','one','two','two','three','three'])
    return
  }
  a.quit()
  const b=make(); await b.chats.list({})
  const targets = Recovery.linkedTargets(root,cipher,'window','first-B')
  assert.equal(targets.length,1)
  assert.deepEqual(Recovery.linkedTargets(root,cipher,'other','first-B'),[])
  b.chats.restoreLinked('B',targets[0],()=>true,()=>Recovery.linkedTargets(root,cipher,'window','first-B'))
  if (opened) {
    const restored=await b.open('two')
    assert.deepEqual(restored.delivery?.map(d=>d.phase),['checking','queued','queued'])
    // The frozen head settles first; then each waiting message leaves once, in order.
    for (let i=0;i<12;i++) await tick(2000)
    await tick(100000)
    assert.deepEqual(calls.map(c=>JSON.parse(c).text),['one','one','two','two','three','three'])
    for (const i of [0,2,4]) assert.equal(calls[i],calls[i+1])
    assert.equal(admitted.size,3)
    b.chats.close()
    return
  }
  for (let i=0;i<8;i++) await tick(60000)
  assert.deepEqual(calls.map(c=>JSON.parse(c).text),['one','one','two','two','three','three'])
  b.chats.close()
})

for (const [action,moment] of [['dismiss','waiting'],['dismiss','writing'],['stop','writing'],['withdraw','waiting']] as const)
test(`linked authority: ${action} while the replay is ${moment} revokes it durably first and nothing is written again`,async t=>{
  t.mock.timers.enable({apis:['Date','setTimeout']})
  const root = mkdtempSync(join(tmpdir(),'source-cancel-'))
  t.after(()=>rmSync(root,{recursive:true,force:true}))
  const cipher = {isEncryptionAvailable:()=>true,encryptString:(s:string)=>Buffer.from(s),decryptString:(b:Buffer)=>b.toString()}
  const journal = new Recovery(root,cipher,()=>'/jasper',undefined,undefined,{gateway:'B',account:'first-B',adopt:false},'window')
  const saved = () => journal.evidence('jasper','main').map(e=>[e.id,e.failure?.stage,e.failure?.exhausted === true])
  const calls:string[] = [], order:string[] = []
  let id = '', admitted = false
  let release!:()=>void
  const gate = new Promise<void>(resolve=>{release=resolve})
  const f = fixture({
    delivery:{journal,port:(_profile,_sid,current)=>({current,submit:async p=>{
      calls.push(JSON.stringify(p)); await gate
      return {ref:{profile_id:'jasper',session_id:'main'},status:'terminal',admission_id:'receipt'}
    }})},
    open:async()=>({...emptyThread('jasper'),sid:'main',storedId:'main',generation:1,running:admitted,
      queued:admitted && action==='withdraw' ? [{admission_id:'adm',input_id:id,text:'one',status:'queued',
        ref:{session_id:'main',profile_id:'jasper'}} as never] : []}),
    confirm:async()=>false,
    stop:async()=>{order.push('stop '+JSON.stringify(saved()))},
    queue:async(_profile,operation)=>{
      if (operation!=='cancel') throw Error('not steering')
      order.push('cancel '+JSON.stringify(saved()))
      return {admission_id:'adm',ref:{session_id:'main'},status:'terminal',outcome:'cancelled'}
    },
    send:async (q,assign,upload)=>{
      const p = {input_id:q.id,session_id:'main',text:q.text,api_text:'first context'}
      upload.commit();assign('main',q.text,p)
      id = q.id; calls.push(JSON.stringify(p)); admitted = true
      return {sid:'main',status:'unknown',run:''}
    },
  })
  const tick=async(ms=0)=>{t.mock.timers.tick(ms); await new Promise(resolve=>setImmediate(resolve))}
  await f.chats.list({}); const view=await f.open('one')
  const ask = (q:object) => f.chats.request({token:'one',scope:view.scope,owner:view.owner,...q} as never)
  await ask({action:'send',text:'one',automatic:true})
  await tick()
  assert.equal(calls.length,1)
  assert.deepEqual(saved(),[[id,'unanswered',false]])
  if (moment==='writing') {
    await tick(1600)
    assert.equal(calls.length,2,'the replay write is in flight')
  } else if (action==='withdraw') {
    // The first read shows the admitted, still queued turn: no write starts.
    await tick(1600)
    assert.equal(calls.length,1)
  }
  await tick(100)
  const shown = f.published.at(-1)!
  if (action==='dismiss') await ask({action:'delivery',operation:'dismiss',ticket:shown.delivery![0].ticket})
  else if (action==='stop') await ask({action:'stop'})
  else await ask({action:'queue',operation:'cancel',ticket:shown.queue![0].ticket})
  const before = calls.length
  if (action==='dismiss') assert.deepEqual(saved(),[])
  else {
    assert.deepEqual(order,[(action==='stop'?'stop ':'cancel ')+JSON.stringify([[id,'unanswered',true]])])
    assert.deepEqual(saved(),[[id,'unanswered',true]])
  }
  release()
  await tick(); await tick(1600); await tick(200000)
  assert.equal(calls.length,before)
  assert.ok(calls.every(c=>c===calls[0]))
  assert.deepEqual(Recovery.linkedTargets(root,cipher,'window','first-B'),[])
  f.chats.close()
  await tick(200000)
  assert.equal(calls.length,before)
})

for (const change of ['account','session'] as const)
test(`linked authority: a changed ${change} never receives the saved request and keeps it for its owner`,async t=>{
  t.mock.timers.enable({apis:['Date','setTimeout']})
  const root = mkdtempSync(join(tmpdir(),'source-moved-'))
  t.after(()=>rmSync(root,{recursive:true,force:true}))
  const cipher = {isEncryptionAvailable:()=>true,encryptString:(s:string)=>Buffer.from(s),decryptString:(b:Buffer)=>b.toString()}
  const calls:string[] = []
  let main = 'main', account = 'first'
  const make = () => {
    const f = fixture({
      get delivery() {
        return {journal:new Recovery(root,cipher,()=>'/jasper',undefined,undefined,
          {gateway:'B',account:account+'-B',adopt:false},'window'),
          port:(_profile:string,_sid:string,current:()=>boolean)=>({current,submit:async (p:unknown)=>{
            calls.push(JSON.stringify(p))
            return {ref:{profile_id:'jasper',session_id:'main'},status:'terminal',admission_id:'receipt'}
          }})}
      },
      mainSession:async()=>main,
      open:async()=>({...emptyThread('jasper'),sid:main,storedId:main,generation:1}),
      queue:async()=>{throw Error('not steering')},confirm:async()=>false,
      send:async (q,assign,upload)=>{
        const p = {input_id:q.id,session_id:'main',text:q.text,api_text:'first context'}
        upload.commit();assign('main',q.text,p)
        calls.push(JSON.stringify(p))
        return {sid:'main',status:'unknown',run:''}
      },
    })
    f.state.account = account
    return f
  }
  const tick=async(ms=0)=>{t.mock.timers.tick(ms); await new Promise(resolve=>setImmediate(resolve))}
  const a=make(); await a.chats.list({}); const view=await a.open('one')
  await a.chats.request({action:'send',token:'one',scope:view.scope,owner:view.owner,text:'one',automatic:true})
  await tick()
  assert.equal(calls.length,1)
  a.quit()
  const targets = Recovery.linkedTargets(root,cipher,'window','first-B')
  assert.equal(targets.length,1)
  if (change==='account') account='second'; else main='replacement'
  const b=make(); await b.chats.list({})
  assert.deepEqual(Recovery.linkedTargets(root,cipher,'window',account+'-B'),change==='account'?[]:targets)
  b.chats.restoreLinked('B',targets[0],()=>true,()=>Recovery.linkedTargets(root,cipher,'window','first-B'))
  const reopened = await b.open('two')
  assert.deepEqual(reopened.delivery ?? [],[])
  await tick(1600); await tick(200000)
  assert.equal(calls.length,1)
  b.chats.close()
  await tick(200000)
  assert.equal(calls.length,1)
  // Nothing was dropped: the original owner and session still hold the one sealed request.
  assert.deepEqual(Recovery.linkedTargets(root,cipher,'window','first-B'),targets)
})

function waitingSource(t: import('node:test').TestContext, authority = true) {
  t.mock.timers.enable({apis:['Date','setTimeout']})
  const root = mkdtempSync(join(tmpdir(),'source-waiting-'))
  t.after(()=>rmSync(root,{recursive:true,force:true}))
  const cipher = {isEncryptionAvailable:()=>true,encryptString:(s:string)=>Buffer.from(s),decryptString:(b:Buffer)=>b.toString()}
  const world = {account:'first', main:'main', running:false, missing:false, refuse:false, attempts:0, away:false, reads:0, home:"/jasper", gate:undefined as Promise<void>|undefined, preparing:0}
  const sent:{id:string;sid:string;text:string;files:string[]}[] = [], stops:string[] = []
  const grants = {grant:()=>({file,fingerprint:'same'}), recover:async()=>file}
  const journal = (account = world.account) => new Recovery(root,cipher,()=>world.home,grants as never,undefined,
    {gateway:'B',account:account+'-B',adopt:false},'window')
  const make = () => {
    const f = fixture({
      get delivery() {
        return {journal:journal(), port:(_profile:string,_sid:string,current:()=>boolean)=>authority
          ? {current,submit:async()=>assert.fail('a message that never left is not a replay')} : undefined}
      },
      roster:async()=>{
        world.reads++
        if (world.away) throw new GatewayTransportError('disconnected','away')
        return [{id:'jasper', name:'Jasper'} as Bot]
      },
      mainSession:async()=>world.main,
      open:async()=>({...emptyThread('jasper'),sid:world.main,storedId:world.main,generation:1,running:world.running}),
      restore:async g=>g.map(x=>({...x.file,...(world.missing && {missing:true})})),
      stop:async()=>{stops.push('stop')},
      queue:async()=>{throw Error('not steering')},confirm:async()=>false,
      send:async (q,assign,upload)=>{
        world.preparing++
        await world.gate
        upload.commit()
        assign(q.sid!,q.text,authority ? {input_id:q.id,session_id:q.sid!,text:q.text} : undefined)
        world.attempts++
        if (world.refuse) throw new JsonRpcGatewayError('refused',{code:4000})
        sent.push({id:q.id,sid:q.sid!,text:q.text,files:q.files.map(x=>x.id)})
        return {sid:q.sid!,status:'started',run:'run-'+q.id}
      },
    })
    f.state.account = world.account
    return f
  }
  const tick=async(ms=0)=>{t.mock.timers.tick(ms); await new Promise(resolve=>setImmediate(resolve))}
  const settle=async()=>{for (let i=0;i<8;i++) await tick(300)}
  const saved = (account = 'first') => journal(account).list().map(r=>r.text)
  async function queue(texts: string[], attached = false) {
    const a = make(); await a.chats.list({})
    const view = attached ? await a.staged() : await a.open('one')
    let last: LinkedView | undefined
    for (const text of texts)
      last = await a.chats.request({action:'send',token:'one',scope:view.scope,owner:view.owner,text,automatic:true,
        ...(world.running && {queued:true})})
    assert.deepEqual(sent,[])
    return {a,view,last:last!}
  }
  const restart = async () => {
    const b = make(); await b.chats.list({})
    const discover = () => Recovery.linkedTargets(root,cipher,'window',world.account+'-B')
    for (const target of discover()) b.chats.restoreLinked('B',target,()=>true,discover)
    return b
  }
  const drain = async()=> { for(let i=0;i<8;i++) await tick(61000) }
  return {world,sent,stops,make,tick,settle,saved,queue,journal,restart,drain}
}
const shown = (view?: LinkedView) => (view?.delivery ?? []).map(d=>[d.text,d.phase,...d.names])

for (const authority of [true,false]) for (const texts of [['one'],['one','two']]) for (const attached of [false,true])
test(`linked waiting: ${texts.length} message(s)${attached?' with a file':''} survive a quit before dispatch and go out once, in order (authority=${authority})`,async t=>{
  const s = waitingSource(t,authority)
  const {a} = await s.queue(texts,attached)
  // The journal holds the words before the composer is cleared.
  assert.deepEqual(s.saved(),texts)
  const ids = s.journal().list().map(r=>r.id)
  a.quit()
  const b = s.make(); await b.chats.list({})
  const view = await b.open('two')
  assert.deepEqual(shown(view),texts.map((text,i)=>[text,'queued',...(attached && !i ? ['sample.txt'] : [])]))
  assert.equal(s.sent.length,0)
  await s.settle()
  assert.deepEqual(s.sent,texts.map((text,i)=>({id:ids[i],sid:'main',text,files:attached && !i ? ['fictional-file'] : []})))
  assert.deepEqual(s.saved(),[])
  assert.deepEqual(shown(b.published.at(-1)),[])
  b.chats.close()
  const c = s.make(); await c.chats.list({})
  assert.deepEqual(shown(await c.open('three')),[])
  await s.settle()
  assert.equal(s.sent.length,texts.length)
  c.chats.close()
})

for (const change of ['account','session','file'] as const)
test(`linked waiting: after a changed ${change} the message stays visible, unsent and saved`,async t=>{
  const s = waitingSource(t)
  const {a} = await s.queue(['one'],change==='file')
  a.quit()
  if (change==='account') s.world.account='second'
  if (change==='session') s.world.main='replacement'
  if (change==='file') s.world.missing=true
  const b = s.make(); await b.chats.list({})
  const view = await b.open('two')
  await s.settle()
  const now = b.published.at(-1) ?? view
  assert.deepEqual(shown(now),[['one','failed',...(change==='file'?['sample.txt']:[])]])
  assert.equal(s.sent.length,0)
  assert.deepEqual(s.saved(),['one'])
  if (change==='account') {
    // Cancel is the person's decision and removes the only copy durably.
    await b.chats.request({action:'delivery',operation:'cancel',token:'two',scope:view.scope,owner:view.owner,
      ticket:now.delivery![0].ticket})
    assert.deepEqual(s.saved(),[])
    b.chats.close()
    return
  }
  b.chats.close()
  s.world.main='main'; s.world.missing=false
  const c = s.make(); await c.chats.list({})
  assert.deepEqual(shown(await c.open('three')),[['one','queued',...(change==='file'?['sample.txt']:[])]])
  await s.settle()
  assert.deepEqual(s.sent.map(x=>[x.sid,x.text]),[['main','one']])
  assert.deepEqual(s.saved(),[])
  c.chats.close()
})

for (const action of ['cancel','edit','stop'] as const)
test(`linked waiting: ${action} ends the saved permission to send by itself`,async t=>{
  const s = waitingSource(t)
  s.world.running = action==='stop'
  const {a,view,last} = await s.queue(['one'])
  const ask = (q:object) => a.chats.request({token:'one',scope:view.scope,owner:view.owner,...q} as never)
  if (action==='stop') await ask({action:'stop'})
  else await ask({action:'delivery',operation:action,ticket:last.delivery![0].ticket})
  assert.deepEqual(s.saved(),action==='stop'?['one']:[])
  a.quit()
  s.world.running=false
  const b = s.make(); await b.chats.list({})
  const again = await b.open('two')
  await s.settle()
  assert.deepEqual(shown(b.published.at(-1) ?? again),action==='stop'?[['one','exhausted']]:[])
  assert.equal(s.sent.length,0)
  if (action!=='stop') { b.chats.close(); return }
  // Send again is the person's decision; from then on a quit no longer pauses it.
  await b.chats.request({action:'delivery',operation:'retry',token:'two',scope:again.scope,owner:again.owner,
    ticket:(b.published.at(-1) ?? again).delivery![0].ticket})
  b.quit()
  const c = s.make(); await c.chats.list({})
  assert.deepEqual(shown(await c.open('three')),[['one','queued']])
  await s.settle()
  assert.deepEqual(s.sent.map(x=>x.text),['one'])
  assert.deepEqual(s.saved(),[])
  c.chats.close()
})

test('linked waiting: a refusal is saved as not sent and never repeats by itself',async t=>{
  const s = waitingSource(t)
  s.world.refuse = true
  const {a} = await s.queue(['one'])
  await s.settle()
  assert.deepEqual(shown(a.published.at(-1)),[['one','failed']])
  assert.equal(s.world.attempts,1)
  assert.deepEqual(s.saved(),['one'])
  a.quit()
  s.world.refuse = false
  const b = s.make(); await b.chats.list({})
  const view = await b.open('two')
  await s.settle()
  assert.deepEqual(shown(b.published.at(-1) ?? view),[['one','exhausted']])
  assert.equal(s.world.attempts,1)
  b.chats.close()
})

for (const leave of ['close','switch','quit'] as const) for (const attached of [false,true])
for (const texts of [['one'],['one','two']])
test(`headless ${leave}: ${texts.length} waiting, file=${attached}, once in order and no more reads`,async t=>{
  const s = waitingSource(t,attached)
  const {a} = await s.queue(texts,attached)
  const ids = s.journal().list().map(r=>r.id)
  if (leave==='quit') { a.quit(); await s.restart() }
  if (leave==='switch') await a.open('another',undefined,'A')
  if (leave==='close') await a.chats.request({action:'close',token:'one'})
  await s.drain()
  assert.deepEqual(s.sent,texts.map((text,i)=>({text,sid:'main',id:ids[i],files:attached && !i ? ['fictional-file']:[]})))
  assert.deepEqual(s.saved(),[])
  const before = s.world.reads
  await s.drain(); assert.equal(s.world.reads,before)
  a.chats.close()
})
for (const wait of ['offline','busy','asleep','locked'] as const)
test(`headless ${wait}: no write, continues on return even beyond the last backoff`,async t=>{
  const s = waitingSource(t)
  const {a} = await s.queue(['one','two'],true)
  a.quit()
  const b = await s.restart()
  const before = s.world.reads
  s.world.away=wait==='offline'; s.world.running=wait==='busy'
  b.chats.asleep=()=>wait==='asleep'; b.state.locked=wait==='locked'
  await s.drain()
  if (wait==='asleep'||wait==='locked') assert.equal(s.world.reads,before)
  else assert.ok(s.world.reads>before)
  assert.equal(s.world.attempts,0)
  b.chats.asleep=()=>false; b.state.locked=s.world.away=s.world.running=false
  await s.drain()
  assert.deepEqual(s.sent.map(x=>x.text),['one','two'])
})
for (const change of ['account','session','home','missing','refused','cancel','edit','stop'] as const)
test(`headless change: ${change} fences both rows`,async t=>{
  const s=waitingSource(t)
  const {a,view,last}=await s.queue(['one','two'],true)
  const b=await s.restart()
  if (change==='stop' || change==='cancel' || change==='edit') {
    if (change==='stop') {
      s.world.running=true
      const other=await b.open('other')
      await b.chats.request({action:'stop',token:'other',scope:other.scope,owner:other.owner})
      b.chats.close(); s.world.running=false
    } else for(const row of last.delivery!)
      await a.chats.request({action:'delivery',operation:change,token:'one',scope:view.scope,owner:view.owner,ticket:row.ticket})
  }
  a.quit()
  if(change==='account') b.state.account='replacement'
  if(change==='session') s.world.main='replacement'
  if(change==='home') s.world.home='/replacement'
  if(change==='missing') s.world.missing=true
  if(change==='refused') s.world.refuse=true
  await s.drain()
  assert.equal(s.world.attempts,change==='refused'?1:0)
  assert.equal(s.sent.length,0)
  const again=await b.open('check')
  assert.deepEqual(again.delivery?.map(d=>d.text),change==='cancel'||change==='edit'?[]:['one','two'])
  b.chats.close()
})
test('headless two windows and a reopened chat at dispatch share one claim',async t=>{
  const s=waitingSource(t)
  const {a}=await s.queue(['one','two'],true)
  a.quit()
  let release!:()=>void
  s.world.gate=new Promise<void>(resolve=>{release=resolve})
  const b=await s.restart(), c=await s.restart()
  await s.tick(2000)
  assert.equal(s.world.preparing,1)
  await b.open('reopened'); await s.tick(2000)
  assert.equal(s.world.attempts,0)
  release(); await s.drain()
  assert.deepEqual(s.sent.map(x=>x.text),['one','two'])
  assert.deepEqual(s.saved(),[])
  b.chats.close(); c.chats.close()
})

function peer(t: import('node:test').TestContext, mode: 'timeout'|'lost'|'after'|'during'|'refused'|'before') {
  t.mock.timers.enable({apis:['Date','setTimeout']})
  const attempts:string[] = [], stored:string[] = [], ids:string[] = [], checks:string[] = []
  let sid='main', first=true, ready=false
  const f = fixture({
    mainSession:async () => {
      if (ready && mode==='before' && first) { first=false; throw new GatewayTransportError('disconnected','before') }
      return sid
    },
    queue:async () => { throw Error('not steering') },
    send:async (input, assigned, upload) => {
      attempts.push(input.text+':'+input.files.map(f=>f.name).join()); ids.push(input.id)
      if (mode==='refused') throw Error('missing image')
      if (first && (mode==='timeout'||mode==='lost')) {
        first=false
        throw new GatewayTransportError(mode==='timeout'?'no_reply':'disconnected','opaque')
      }
      upload.commit(); assigned('main',input.text)
      if (mode==='during') throw new GatewayTransportError('disconnected','opaque')
      stored.push(input.id)
      if (mode==='after') return {sid:'main',run:'',status:'unknown'}
      return {sid:'main',run:'r'+stored.length,status:'started'}
    },
    confirm:async entry => {
      assert.equal(entry.sid,'main'); assert.equal(entry.profile,'jasper')
      checks.push(entry.id)
      if (checks.length===1) throw new GatewayTransportError('disconnected','opaque')
      return stored.includes(entry.id)
    },
  })
  const tick=async (ms=0)=>{t.mock.timers.tick(ms); await new Promise(resolve=>setImmediate(resolve))}
  const send=async (v:LinkedView,text:string) => {
    ready=true
    const view=await f.chats.request({action:'send',token:'one',owner:v.owner,scope:v.scope,text,automatic:true})
    assert.ok(view?.delivery?.length)
    await tick()
  }
  t.after(()=>f.chats.close())
  return {...f, attempts, stored, ids, checks, send, tick, replace:()=>{sid='replaced'}, last:()=>f.published.at(-1)?.delivery?.[0]}
}
for (const mode of ['timeout','lost','before'] as const) test(`peer ${mode}: same ID, one stored file send, then text`,async t=>{
  const f=peer(t,mode), v=await f.staged()
  await f.send(v,'first'); assert.equal(f.last()?.phase,'waiting')
  await f.send(v,'second'); assert.equal(f.stored.length,0)
  await f.tick(2500); await f.tick(1)
  assert.deepEqual(f.attempts.slice(-2),['first:sample.txt','second:'])
  assert.deepEqual(f.stored,[f.ids[0],f.ids.at(-1)])
  assert.equal(new Set(f.ids).size,2); assert.equal(f.last(),undefined)
})
for (const mode of ['during','after'] as const) test(`peer loss ${mode} submit: retry the check, never the message`,async t=>{
  const f=peer(t,mode), v=await f.staged()
  await f.send(v,'once'); assert.equal(f.last()?.phase,'checking')
  await f.tick(1500); await f.chats.request({action:'close',token:'one'})
  await f.open('reopened'); for(const delay of [4000,10000,25000,60000]) await f.tick(delay)
  assert.deepEqual(f.attempts,['once:sample.txt']); assert.equal(f.checks.length,mode==='after'?2:5)
  assert.deepEqual(f.stored,mode==='after'?[f.ids[0]]:[])
  assert.equal(f.last()?.phase,mode==='after'?undefined:'unknown')
})
for (const change of ['account','session','gateway','same','revoked']) test(`peer waiting on reopen: ${change}`,async t=>{
  const f=peer(t,'lost'), v=await f.staged()
  await f.send(v,'held'); await f.chats.request({action:'close',token:'one'})
  if(change==='account') f.state.account='next'
  if(change==='revoked') f.chats.invalidate('B')
  await f.tick(3000); assert.equal(f.stored.length,0)
  const view=await f.open('two',undefined,change==='gateway'?'A':'B')
  if(change==='session') f.replace()
  if(['account','gateway','revoked'].includes(change)) assert.ok(!view.delivery?.length)
  await f.tick(3000); assert.deepEqual(f.stored,change==='same'?[f.ids[0]]:[])
})
test('removing a saved link revokes its waiting file even if the same Bot is added back',async t=>{
  const f=peer(t,'lost'), v=await f.staged(); await f.send(v,'gone')
  await f.chats.list({refresh:true})
  for (const enabled of [false,true]) await f.chats.list({change:{id:'B',profile:'jasper',enabled}})
  const reopened=await f.open('two'); await f.tick(3000)
  assert.deepEqual(f.stored,[]); assert.ok(!reopened.delivery?.length)
})
test('All Gateways browse reopens with a fresh token and still verifies the original peer',async t=>{
  const f=peer(t,'lost')
  const open=(token:string)=>f.chats.request({action:'open',token,
    ...f.chats.offerBot('B',{profile:'jasper',name:'Jasper',individual:true},()=>true,()=>{})})
  const view=await open('one'); await f.send(view!,'inspect')
  f.chats.clearBrowse(); await f.tick(3000); assert.equal(f.attempts.length,1)
  await open('two'); await f.tick(1)
  assert.deepEqual(f.stored,[f.ids[0]])
})
for(const operation of ['cancel','edit'] as const) test(`peer ${operation} spends the only unsent copy`,async t=>{
  const f=peer(t,'timeout'), v=await f.staged(); await f.send(v,'mine')
  const q={action:'delivery' as const,token:'one',scope:v.scope,owner:v.owner,ticket:f.last()!.ticket,operation}
  const next=await f.chats.request(q); assert.ok(!next?.delivery?.length)
  assert.equal(next?.attachments?.length??0,operation==='edit'?1:0)
  await assert.rejects(f.chats.request(q)); await f.tick(5000); assert.equal(f.attempts.length,1)
})
test('a chat without a session starts once, then retries only against the assigned ID',async t=>{
  t.mock.timers.enable({apis:['Date','setTimeout']})
  let sid:string|undefined, starts=0
  const ids:string[]=[]
  const f=fixture({
    mainSession:async()=>sid,
    open:async()=>({...emptyThread('jasper'),sid}),
    start:async()=>{starts++; sid='first-session'; return {sid,revision:0,generation:0}},
    confirm:async()=>false,
    send:async input=>{
      assert.equal(input.sid,'first-session'); ids.push(input.id)
      if(ids.length===1) throw new GatewayTransportError('no_reply','opaque')
      return {sid:input.sid,status:'started',run:'run'}
    },
  })
  t.after(()=>f.chats.close())
  const v=await f.staged()
  await f.chats.request({action:'send',token:'one',owner:v.owner,scope:v.scope,text:'new',automatic:true})
  for(const ms of [0,2500]) {t.mock.timers.tick(ms); await new Promise(resolve=>setImmediate(resolve))}
  assert.equal(starts,1); assert.equal(ids.length,2); assert.equal(ids[0],ids[1])
})
test('a refused attachment is never retried',async t=>{
  const f=peer(t,'refused'), v=await f.staged(); await f.send(v,'bad')
  await f.tick(60000); assert.equal(f.attempts.length,1); assert.equal(f.last()?.phase,'failed')
})

test('another account, Bot, gateway or token never receives the retired chat', async () => {
  for (const change of ['account', 'renamed', 'other gateway', 'unknown token', 'removed gateway', 'closed']) {
    const f = fixture()
    await f.staged()
    f.retire()
    if (change === 'account') f.state.account = 'second'
    if (change === 'renamed') f.state.bot = 'jasper-renamed'
    if (change === 'removed gateway') f.sources.splice(1, 1)
    if (change === 'closed') await f.chats.request({action:'close', token:'one'})
    await assert.rejects(
      f.open('two', change === 'unknown token' ? 'forged' : 'one', change === 'other gateway' ? 'A' : 'B'),
      /changed/, change)
    assert.equal(f.restored.length, 0, change)
    assert.equal(f.sends.length, 0, change)
    f.chats.close()
  }
})

test('signing in again keeps the files but waits to be asked', async () => {
  const f = fixture()
  await f.staged()
  f.chats.invalidate('B')
  assert.equal(f.published.at(-1)!.resumable, true)
  assert.equal(f.published.at(-1)!.moved, undefined)
  const count = f.published.length
  f.broker.changed()
  assert.equal(f.published.length, count)
  assert.deepEqual((await f.open('two', 'one')).attachments!.map(a => a.id), ['fictional-file'])
  f.chats.close()
})

test('a waiting voice memo is released only when the chat is given up', async () => {
  const f = fixture()
  await f.chats.list({})
  const view = await f.open('one')
  await f.chats.request({action:'memo', token:'one', scope:view.scope, owner:view.owner, data:silence(), wave:Array(48).fill(0)} as never)
  f.retire()
  assert.equal(f.released(), 0)
  const next = await f.open('two', 'one')
  assert.equal(f.released(), 0)
  await f.chats.request({action:'close', token:'two'})
  assert.equal(f.released(), 1)
  assert.ok(next)
})
