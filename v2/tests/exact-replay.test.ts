import assert from 'node:assert/strict'
import { test, type TestContext } from 'node:test'
import { mkdtempSync, rmSync, cpSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Recovery } from '../electron/recovery'
import { transmit } from '../electron/transmit'
import { Authority, conflict } from './support/authority'
import type { CanonicalSubmitParams as Params } from '../vendor/hermes/gateway-contract.generated'

const cipher = { isEncryptionAvailable: () => true, encryptString: (s: string) => Buffer.from(s).reverse(),
  decryptString: (b: Buffer) => Buffer.from(b).reverse().toString() }
const profile = 'jasper', sid = 'plan', text = 'Check the plan'
test('fixture admission key, attachment contents and retention',()=>{
  const a = new Authority()
  a.media.set('file','A'); a.media.set('again','A')
  const q = {input_id:'one',session_id:sid,text,attachments:[{path:'file',mime:'image/png'}]}
  a.admit(q); a.admit({...q,attachments:[{...q.attachments[0],path:'again'}]})
  assert.throws(()=>a.admit({...q,attachments:[{path:'file',mime:'image/jpeg'}]}))
  a.media.set('file','B'); assert.throws(()=>a.admit(q))
  assert.equal(a.executions,1)
  a.admit(q,'another');a.admit({...q,session_id:'other'})
  a.now += 7*86400000; a.admit(q)
  assert.equal(a.executions,4)
})
function setup(t: TestContext, peer: boolean) {
  const root = mkdtempSync(join(tmpdir(),'authority-'))
  t.after(() => rmSync(root,{recursive:true,force:true}))
  const scope = {gateway:peer?'studio':'home',account:'owner',adopt:false}
  const api = new Authority()
  api.media.set('photo.png','pixels')
  const open = (account = scope.account, path = 'live', home = 'bot-home') =>
    new Recovery(join(root,path),cipher,()=>home,undefined,undefined,{...scope,account},peer?'host':undefined)
  const params = (id: string): Params => ({session_id:sid,input_id:id,text,api_text:'frozen context',clarify_batch:true})
  let online = true
  const port = {current:()=>online, submit: async (p:Params) => api.admit(p)}
  async function send(id: string, stage: string) {
    const q = {profile,sid,text,id,files:[]}
    await transmit(open(),q,async assign => {
      const p = params(id)
      assign(sid,text,p)
      const kill = () => cpSync(join(root,'live'),join(root,'restart'),{recursive:true})
      if (stage === 'before') kill()
      else if (stage !== 'dropped') {
        api.admit(p)
        if (stage === 'admitted') kill()
      }
      if (stage === 'answered') return {sid,run:'receipt:'+id,status:'terminal'}
      return {sid,run:'',status:'unknown'}
    },()=>assert.fail('save failed'))
  }
  return {api,open,params,port,send,disconnect:()=>{online=false},
    own:()=>new Recovery(join(root,'live'),cipher,()=>'bot-home',undefined,undefined,scope)}
}
for (const peer of [false,true]) {
  const role = peer?'source':'own'
  for (const stage of ['before','dropped','admitted','lost','answered']) test(`${role} journal: ${stage} and two replacement windows`, async t => {
    const {api,open,params,port,send} = setup(t,peer)
    await send('one',stage)
    const restart = () => open('owner',stage==='before'||stage==='admitted'?'restart':'live')
    assert.ok(!JSON.stringify(restart().list()).includes('frozen context'))
    if (stage !== 'answered') {
      const check = () => restart().replay(profile,sid,'one',port)
      assert.deepEqual(await Promise.all([check(),check()]),['accepted','accepted'])
    }
    assert.deepEqual(restart().list(),[])
    assert.equal(api.calls.length,stage==='before'||stage==='dropped'||stage==='answered'?1:2)
    for (const p of api.calls) assert.deepEqual(p,params('one'))
    assert.equal(api.stored.size,1); assert.equal(api.executions,1)
  })
  test(`${role} journal: exact proof survives socket loss after dispatch`,async t=>{
    const {api,open,send,disconnect,port}=setup(t,peer)
    await send('one','lost')
    const verdict=await open().replay(profile,sid,'one',{...port, submit: async p=>{
      const receipt=api.admit(p)
      disconnect()
      return receipt
    }})
    assert.equal(verdict,'accepted')
    assert.deepEqual(open().list(),[])
    assert.equal(api.executions,1)
  })
  test(`${role} journal: wrong owner, session, offline and equal words`,async t=>{
    const {api,open,port,send} = setup(t,peer)
    await send('one','lost'); await send('two','lost')
    await open('other').replay(profile,sid,'one',port)
    await open('owner','live','replacement-home').replay(profile,sid,'one',port)
    await open().replay(profile,'replacement','one',port)
    assert.deepEqual(open('other').list(),[])
    assert.deepEqual(open('owner','live','replacement-home').list(),[])
    await open().replay(profile,sid,'one',{...port,current:()=>false},true)
    assert.equal(api.calls.length,2)
    for (const id of ['one','two']) assert.equal(await open().replay(profile,sid,id,port),'accepted')
    assert.equal(api.executions,2); assert.equal(api.stored.size,2)
  })
  test(`${role} journal: expiry, last offline, cancellation fences queued writes`,async t=>{
    const {api,open,send,port} = setup(t,peer)
    for (const action of ['stop','dismiss','withdraw','expire']) {
      await send(action,'lost')
      assert.equal(await open().replay(profile,sid,action,{...port,current:()=>false},true),'offline')
      const work = open().replay(profile,sid,action,port)
      if (action==='dismiss') open().dismiss(action,profile)
      else if (action==='expire') {
        const future = Date.now()+7*86400000
        t.mock.method(Date,'now',()=>future)
      } else open().revoke(profile,sid,action==='stop'?undefined:action)
      await work
      await open().replay(profile,sid,action,port)
    }
    assert.equal(api.calls.length,4); assert.equal(api.executions,4)
  })
  for (const state of ['present','changed','missing','cancelled']) test(`${role} journal: attachment ${state}`, async t => {
    const {api,params,port} = setup(t,peer)
    const dir = mkdtempSync(join(tmpdir(),'authority-file-'))
    t.after(() => rmSync(dir,{recursive:true,force:true}))
    const { Files } = await import('../electron/files')
    const { writeFileSync } = await import('node:fs')
    const files = new Files(dir,peer)
    const file = await files.stage('photo.png',new TextEncoder().encode('pixels').buffer)
    const scope = {gateway:role,account:'owner',adopt:false}
    const journal = new Recovery(dir,cipher,()=>profile,files,undefined,scope,peer?'host':undefined)
    const frozen = {...params('one'),attachments:[{path:'photo.png',mime:file.mime}]}
    await transmit(journal,{profile,sid,id:'one',text,files:[file]},async assign=>{
      assign(sid,text,frozen); api.admit(frozen); return {sid,run:'',status:'unknown'}
    },()=>assert.fail())
    const path = files.grant(file.id).file.path!
    if (state==='missing') rmSync(path)
    if (state==='changed') writeFileSync(path,'edited')
    const restored = new Files(dir,peer)
    const after = new Recovery(dir,cipher,()=>profile,restored,undefined,scope,peer?'host':undefined)
    if (state==='cancelled') {
      const recover = restored.recover.bind(restored)
      restored.recover = async grant => {
        const result = await recover(grant)
        journal.dismiss('one',profile)
        return result
      }
    }
    await after.replay(profile,sid,'one',port)
    assert.equal(api.calls.length,state==='present'?2:1)
    assert.equal(api.executions,1); assert.equal(api.stored.size,1)
    for (const call of api.calls) assert.deepEqual(call,frozen)
  })
  test(`${role} journal: wrong receipt and late success after Stop cannot restore permission`, async t=>{
    const {api,open,send,port} = setup(t,peer)
    await send('one','lost')
    const wrong = {ref:{session_id:sid,profile_id:profile},status:'terminal',admission_id:'r',input_id:'another'}
    for (const bad of [wrong,{...wrong,input_id:'one',ref:{session_id:'other',profile_id:profile}},
      {...wrong,input_id:'one',ref:{session_id:sid,profile_id:'other'}}]) {
      assert.equal(await open().replay(profile,sid,'one',{...port,submit:async()=>bad}),'unknown')
    }
    let release!:()=>void
    const gate = new Promise<void>(resolve=>{release=resolve})
    const active = open().replay(profile,sid,'one',{...port,submit:async p=>{
      const answer = api.admit(p); await gate; return answer
    }})
    await Promise.resolve()
    assert.equal(api.calls.length,2)
    open().revoke(profile,sid)
    release()
    assert.equal(await active,'exhausted')
    assert.equal(await open().replay(profile,sid,'one',port),undefined)
    assert.equal(api.calls.length,2); assert.equal(api.executions,1)
    assert.equal(open().list()[0].failure?.exhausted,true)
  })
  test(`${role} journal: withdrawal during preparation fences the eventual first write`, async t=>{
    const {open,params,api}=setup(t,peer)
    const id='slow'
    const pending=transmit(open(),{profile,sid,text,id,files:[]},async assign=>{
      await Promise.resolve()
      assign(sid,text,params(id))
      api.admit(params(id))
      return {sid,run:'',status:'unknown'}
    },()=>assert.fail())
    open().revoke(profile,sid,id)
    const receipt=await pending
    assert.equal(api.calls.length,0)
    assert.equal(receipt.failure?.retry,false)
    assert.equal(open().list()[0].failure?.retry,false)
  })
  test(`${role} journal: no authority for a digest-only entry`,async t=>{
    const {api,open,port,params} = setup(t,peer)
    await transmit(open(),{profile,sid,text,id:'legacy',files:[]},async assign=>{
      assign(sid,text); api.admit(params('legacy'));return {sid,status:'unknown',run:''}
    },()=>assert.fail())
    assert.equal(await open().replay(profile,sid,'legacy',port),undefined)
    assert.equal(open().list().length,1); assert.equal(api.calls.length,1);assert.equal(api.executions,1)
  })
  test(`${role} journal: a preflight error cannot impersonate an authority refusal`,async t=>{
    const {open,send,port}=setup(t,peer)
    await send('one','lost')
    let first=true
    const result=await open().replay(profile,sid,'one',{...port,current:()=>{
      if (!first) throw conflict(true)
      first=false
      return true
    }}).catch(()=>undefined)
    assert.notEqual(result,'accepted')
    assert.equal(open().list().length,1)
  })
  for (const typed of [false,true]) test(`${role} journal: conflict typed=${typed}`,async t=>{
    const {api,open,send,port} = setup(t,peer)
    await send('one','lost')
    const result = await open().replay(profile,sid,'one',{...port, submit:async ()=>{throw conflict(typed)}})
    assert.equal(result==='accepted',typed)
    assert.equal(open().list().length,typed?0:1); assert.equal(api.executions,1)
  })
  test(`${role} journal: the horizon runs from the first dispatch and no attempt renews it`,async t=>{
    const {api,open,send,port} = setup(t,peer)
    const start = Date.now()
    let now = start
    t.mock.method(Date,'now',()=>now)
    await send('one','lost'); await send('early','lost')
    const unproved = {...port,submit:async()=>({status:'terminal'})}
    now = start + 6*86400000
    assert.equal(await open().replay(profile,sid,'one',unproved),'unknown')
    now = start + 7*86400000 - 60001
    assert.equal(await open().replay(profile,sid,'one',unproved),'unknown')
    now = start + 7*86400000 - 60000
    assert.equal(await open().replay(profile,sid,'one',port),'exhausted')
    now = start + 3600000
    assert.equal(await open().replay(profile,sid,'one',port),undefined)
    // A clock set back before the first dispatch proves no age at all.
    now = start - 1000
    assert.equal(await open().replay(profile,sid,'early',port),'exhausted')
    now = start + 1000
    assert.equal(await open().replay(profile,sid,'early',port),undefined)
    assert.equal(api.calls.length,2); assert.equal(api.executions,2)
    assert.deepEqual(open().list().map(r=>[r.id,r.text,r.failure]),
      ['one','early'].map(id=>[id,text,{stage:'unanswered',retry:false,exhausted:true}]))
  })
}

for (const hold of [false,true]) test(`interrupt with hold_queue=${hold}: another window parked a message`,async t=>{
  const {open,own,send,port}=setup(t,true)
  await send('sealed','dropped')
  open().park(profile,sid,'later',text,[])
  const waiting=()=>open().parked(profile,sid).find(r=>r.id==='later')?.waiting
  assert.equal(waiting(),true)
  own().revoke(profile,sid,undefined,hold)
  assert.equal(await open().replay(profile,sid,'sealed',port),undefined)
  assert.equal(waiting(),!hold)
})
