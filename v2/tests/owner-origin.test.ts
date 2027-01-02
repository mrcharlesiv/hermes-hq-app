import assert from 'node:assert/strict'
import test from 'node:test'

// The store reads these at import time. Every name and message is fictional.
const saved = new Map<string, string>()
const storage = {
  getItem: (k: string) => saved.get(k) ?? null,
  setItem(k: string, v: string) {
    saved.set(k, String(v))
    Object.defineProperty(storage, k, { value: String(v), enumerable: true, configurable: true })
  },
  removeItem(k: string) {
    saved.delete(k)
    delete (storage as Record<string, unknown>)[k]
  },
}
for (const k of Object.keys(storage)) Object.defineProperty(storage, k, { enumerable: false })
type Reply = (method: string, params: never) => Promise<unknown>
let call: Reply = async () => undefined
let rpc: (profile: string, method: string, params: never) => Promise<unknown> = async () => ({})
const page = Object.assign(globalThis, {
  localStorage: storage as unknown as Storage,
  hq: {
    call: (method: string, params: never) => call(method, params),
    rpc: (profile: string, method: string, params: never) => rpc(profile, method, params),
    windowAction: async () => undefined,
  },
  innerWidth: 1280,
  matchMedia: () => ({ matches: false, addEventListener() {} }),
  requestAnimationFrame: (f: () => void) => setTimeout(f, 0),
  document: {
    querySelector: () => null, querySelectorAll: () => [], getElementById: () => null, activeElement: null,
    hasFocus: () => true, visibilityState: 'visible', addEventListener() {}, documentElement: { dataset: {}, style: {} },
  },
})
Object.assign(page, { window: page })
const { bindChats, drafts, withThreads } = await import('../src/chatOwner')
const { emptyThread } = await import('../src/shared/messages')
const { captureOrigin, currentOrigin, earlier, receive, resend, sendPayload, useHQ, update } = await import('../src/store')
const profile = 'otto', sid = 'same', key = 'otto::same', id = 'submission'
const host = (gatewayId: string) => ({gatewayId, pluginAccountScope:'studio',engine:'hermes' as const})
const a = bindChats(host('left')), b = bindChats(host('right'))
const get = useHQ.getState
const make = () => ({ ...emptyThread(profile,sid),sid,next:'older',generation:3,epoch:'one' })
const payload = {profile,sid,id,text:'Fictional',files:[]}
function project(owner: typeof a, reset = false) {
  const book = get().books?.[JSON.stringify(owner)]
  useHQ.setState({chatOwner:owner,host:{...host(owner[0]),pluginAccountScope:owner[1]} as never,key,status:'online',
    bots:[{id:profile,name:'Otto'} as never],
    ...withThreads(get().books ?? {},owner,reset || !book ? {[key]:make()} : book)})
}
const thread = () => get().threads[key]
const { send, sendQueued, setDraft, checkFailed, loadChat } = await import('../src/store')
const { useOutbox, watchOutbox } = await import('../src/outbox')
// The original projection-only tests share a fake bridge; explicitly admit
// it for the second host rather than relying on a host fallback.
const { admitPort } = await import('../src/chatSources')
const alias = admitPort(window.hq,{...host('right'),chatChannel:'legacy-test'} as never,()=>{})
const replacement = bindChats({...host('left'),pluginAccountScope:'other'})
const tick = () => new Promise(resolve => setImmediate(resolve))

for (const queued of [false,true]) {
  for (const change of ['drop','back','provider','account','digest','generation','epoch','sid','login','away','return']) {
    for (const status of ['accepted','queued','steered','scheduled','terminal','unknown']) {
      test(`${queued ? 'queue' : 'composer'}: ${status} after ${change}`, async () => {
        project(a,true)
        const source = captureOrigin(profile)!
        const input = `${change}-${status}-${queued}`
        let release!: (p:unknown)=>void
        const submitted:string[] = []
        call = async (method,q:{id:string}) => {
          if (method === 'open') return new Promise(()=>{}) // inspect before any reread
          if (method !== 'send') return
          submitted.push(q.id)
          return new Promise(done=>{release=done})
        }
        if (!queued) setDraft(input,key)
        const pending = queued ? sendQueued(key,{...payload,id:input,text:input,outbox:true}) : send()
        assert.equal(thread().submitting,true)
        assert.equal(submitted.length,1)
        const sent = submitted[0]
        if (change === 'drop' || change === 'back') receive({kind:'connection',profile,state:'reconnecting'},source)
        if (change === 'back') receive({kind:'connection',profile,state:'online'},captureOrigin(profile))
        if (change === 'provider') receive({kind:'usageChanged',profile,accounts:true},source)
        // A host reread after the provider or favorite account changed in place.
        if (change === 'account') useHQ.setState({host:{...get().host!,account:{provider:'fictional',user:'second'}} as never})
        if (change === 'digest') useHQ.setState({host:{...get().host!,favoriteAccountDigest:'second'} as never})
        if (change === 'generation') update(key,{generation:7,running:true,activity:'Newer work'})
        if (change === 'epoch') update(key,{epoch:'two',running:true,activity:'Newer work'})
        if (change === 'sid') update(key,{sid:'two',running:true,activity:'Newer work'})
        if (change === 'login') project(replacement,true)
        if (change === 'away' || change === 'return') project(b,true)
        if (change === 'return') project(a)
        const before = thread()
        const failure = status === 'unknown' ? {stage:'unanswered',retry:false} : undefined
        release({sid,status,run:'exact',generation:3,failure})
        await pending
        if (get().chatOwner !== a) {
          assert.equal(thread(),before)
          assert.equal(sendPayload(sent),undefined)
          project(a)
        }
        assert.equal(thread().submitting,false)
        const row = thread().rows.find(r=>r.id===sent)!
        assert.equal(row.delivery,['queued','unknown'].includes(status) ? status : undefined)
        assert.equal(row.failure?.stage,failure?.stage)
        if (status !== 'unknown') {
          assert.equal(sendPayload(sent),undefined)
          if (!queued) assert.equal(JSON.parse(drafts(a).getItem('hq.draft:'+key) ?? '""'),'')
        }
        if (['sid','epoch','generation'].includes(change)) {
          assert.equal(thread().generation,change === 'generation' ? 7 : 3)
          assert.equal(thread().sid,change === 'sid' ? 'two' : sid)
          assert.equal(thread().activity,'Newer work')
          assert.equal(thread().running,true)
        }
        assert.deepEqual(submitted,[sent])
      })
    }
  }
}

test('lost IPC is uncertain, not a stuck or retryable send; exact verification can settle after revoke', async () => {
  project(a,true)
  const source = captureOrigin(profile)!
  let submits = 0
  call = async method => {
    if (method === 'send') { submits++; throw Error('IPC lost') }
    if (method === 'recoveryCheck') return 'accepted'
    if (method === 'open') return new Promise(()=>{})
  }
  const sendA = resend(key,payload)
  update(key,{generation:9})
  await sendA
  assert.equal(thread().submitting,false)
  assert.equal(thread().rows[0].delivery,'unknown')
  assert.equal(thread().rows[0].failure?.retry,false)
  const check = checkFailed(id,key,true)
  receive({kind:'usageChanged',profile,accounts:true},source)
  await tick()
  assert.equal(thread().rows.length,0)
  assert.equal(sendPayload(id),undefined)
  assert.equal(submits,1)
  assert.equal(await check,true)
})

test('a room receipt after revoke settles its own book', async () => {
  project(a,true)
  const room = 'room:garden'
  update(key,{profile:room})
  const source = captureOrigin(room)!
  let calls = 0
  call = async method => {
    if (method === 'sendGroup') { calls++; return {accepted:true} }
    return new Promise(()=>{})
  }
  const sent = resend(key,{...payload,profile:room})
  receive({kind:'connection',profile:room,state:'reconnecting'},source)
  await sent
  assert.equal(calls,1)
  assert.equal(thread().submitting,false)
  assert.equal(thread().rows[0].delivery,undefined)
  assert.equal(sendPayload(id),undefined)
})

test('outbox refreshes the handed-off head after socket loss and sends the successor once',async () => {
  project(a,true)
  const disk = ['first','second'].map((id,time)=>({id,time,key,profile,requested:sid,text:id,files:[],paused:false}))
  const sent:string[] = [], pauses:string[] = []
  call = async (method,q:{action:string,id:string}) => {
    if (method === 'open') return new Promise(()=>{})
    if (method === 'outbox') {
      if (q.action === 'pause') pauses.push(key)
      return disk.slice()
    }
    if (method === 'outboxDraft') return {...payload,id:q.id,text:q.id,outbox:true}
    if (method !== 'send') return
    sent.push(q.id)
    disk.shift()
    if (sent.length === 1) receive({kind:'connection',profile,state:'reconnecting'},captureOrigin(profile))
    return {sid,status:'accepted',run:q.id,generation:3}
  }
  const stop = watchOutbox()
  try {
    await tick()
    assert.deepEqual(sent,['first'])
    receive({kind:'connection',profile,state:'online'},captureOrigin(profile))
    await tick()
    assert.deepEqual(sent,['first','second'])
    assert.deepEqual(pauses,[])
    assert.equal(thread().submitting,false)
    assert.deepEqual(useOutbox.getState().items,[])
  } finally { stop(); useOutbox.setState({items:[]}) }
})
test('one renderer: equal Bot, session and submission; wrong-owner page, upload, receipt and replay stay inert',async () => {
  project(a,true)
  const left = captureOrigin(profile)!
  const pending = new Map<string,(result:unknown)=>void>()
  const calls:string[] = []
  call = async method => {
    calls.push(method)
    if (method === 'history' || method === 'send')
      return new Promise(resolve => pending.set(method+get().chatOwner![0],resolve))
  }
  const pageA = earlier(key), sendA = resend(key,payload)
  receive({kind:'chat',type:'message.delta',profile,sid,payload:{text:'Left only'}},left)
  project(b,true)
  const right = captureOrigin(profile)!
  const sendB = resend(key,{...payload,text:'Right'})
  assert.equal(sendPayload(id)?.text,'Right')
  update(key,{rows:thread().rows.map(r=>({...r,files:[{id:'one',name:'one',bytes:1,mime:'text/plain',upload:'waiting'}]}))})
  const progress = {kind:'upload',message:id,file:'one',state:'uploading',percent:25} as const
  const before = thread()
  receive(progress)
  receive(progress,left)
  receive({kind:'sendSaved',profile,id},left)
  receive({kind:'chat',type:'message.delta',profile,sid,payload:{text:'Wrong'}},left)
  pending.get('historyleft')!({rows:[{id:'old',role:'assistant',text:'Wrong',time:1}]})
  pending.get('sendleft')!({sid,status:'accepted',run:'same',generation:3})
  await Promise.all([pageA,sendA])
  assert.equal(thread(),before)
  assert.equal(sendPayload(id)?.text,'Right')
  receive(progress,right)
  assert.equal(thread().rows[0].files?.[0].uploadPercent,25)
  pending.get('sendright')!({sid,status:'accepted',run:'same',generation:3})
  await sendB
  assert.equal(sendPayload(id),undefined)
  assert.equal(thread().rows[0].run,'same')
  assert.equal(thread().rows.length,1)
  assert.equal(calls.filter(c=>c==='send').length,2)
  assert.equal(calls.filter(c=>['connect','subscribe','read','open'].includes(c)).length,0)
  assert.notEqual(drafts(a),drafts(b))
  assert.equal(currentOrigin(left,profile),false)
  project(a)
  assert.equal(sendPayload(id),undefined)
  assert.equal(thread().submitting,false)
  assert.equal(thread().rows[0].run,'same')
  assert.equal(thread().rows[0].delivery,undefined)
  assert.equal(get().books?.[JSON.stringify(b)][key].rows[0].text,'Right')
})

test('only the exact local upload can keep pre-submit proof through a dropped socket', async () => {
  for (const change of ['socket','account','attempt','accepted']) {
    project(a,true)
    const source = captureOrigin(profile)!
    let release!: (p:unknown)=>void
    call = async method => method === 'send' ? new Promise(done=>{release=done}) : undefined
    const pending = resend(key,{...payload,files:[{id:'one',name:'one',bytes:1,mime:'text/plain'}]})
    assert.ok(thread().rows[0].uploadAttempt)
    receive({kind:'connection',profile,state:'reconnecting'},source)
    if (change === 'account') receive({kind:'usageChanged',profile,accounts:true})
    if (change === 'attempt') update(key,{rows:thread().rows.map(r=>({...r,uploadAttempt:'replacement'}))})
    const before = thread()
    release(change === 'accepted' ? {sid,status:'accepted',run:'stale'} :
      {sid,status:'unknown',failure:{stage:'unsent',retry:true,token:'next',attempt:1}})
    await pending
    if (change === 'attempt') {
      assert.equal(thread(),before)
      assert.notEqual(sendPayload(id)?.retryToken,'next')
      continue
    }
    assert.equal(thread().submitting,false)
    if (change === 'accepted') {
      assert.equal(thread().rows[0].run,'stale')
      assert.equal(thread().rows[0].delivery,undefined)
      assert.equal(sendPayload(id),undefined)
    } else {
      assert.equal(thread().rows[0].delivery,'failed')
      assert.equal(thread().rows[0].failure?.stage,'unsent')
      assert.equal(sendPayload(id)?.retryToken,'next')
    }
  }
})

test('delayed history and uncorrelated uploads cannot cross reconnect, account or generation',async () => {
  project(b,true)
  for (const change of ['generation','reconnecting','account']) {
    const old = captureOrigin(profile)!
    let release!: (p:unknown)=>void
    call = async method => method === 'history' ? new Promise(done=>{release=done}) : undefined
    const pending = earlier(key)
    if (change === 'generation') update(key,{generation:4})
    if (change === 'reconnecting') receive({kind:'connection',profile,state:'reconnecting'},old)
    if (change === 'account') receive({kind:'usageChanged',profile,accounts:true},old)
    const before = thread()
    release({rows:[{id:'wrong',role:'assistant',text:'Wrong',time:1}]})
    await pending
    assert.equal(thread(),before)
    if (change !== 'generation') {
      assert.notEqual(captureOrigin(profile),old)
      receive({kind:'chat',profile,sid,type:'message.delta',payload:{text:'old'}},old)
      assert.equal(thread(),before)
    }
  }
})


test('no admitted owner: a press explains the wait without losing the text', async () => {
  project(a,true)
  update(key,{draft:'Keep me'})
  useHQ.setState({chatOwner:undefined,host:undefined,notice:undefined})
  call = async () => assert.fail('no call without admission')
  await send()
  assert.match(get().notice ?? '',/Wait for this chat/)
  assert.equal(thread().draft,'Keep me')
})

test('a rejected duplicate press cannot steal the live receipt', async () => {
  project(a,true)
  let submits = 0
  call = async method => { if (method === 'send') { submits++; return {sid,status:'accepted',run:'first'} } }
  const first = resend(key,payload)
  await Promise.all([first,resend(key,payload)])
  assert.equal(submits,1)
  assert.equal(thread().submitting,false)
  assert.equal(thread().rows[0].run,'first')
  assert.equal(sendPayload(id),undefined)
})

test('a late receipt keeps a newer draft and does not roll back an already newer generation', async () => {
  project(a,true)
  call = async method => method === 'send' ? {sid,status:'accepted',generation:2,run:'old'} : undefined
  setDraft('First',key)
  const pending = send()
  receive({kind:'connection',profile,state:'reconnecting'},captureOrigin(profile))
  setDraft('Second',key)
  await pending
  assert.equal(thread().generation,3)
  assert.equal(thread().running,false)
  assert.equal(thread().draft,'Second')
  assert.equal(JSON.parse(drafts(a).getItem('hq.draft:'+key)!), 'Second')
})


const room = 'room:garden'
for (const change of ['drop','back','provider','account','login','away','return']) {
  for (const outcome of ['accepted','refused','lost']) {
    test(`group: ${outcome} after ${change}`, async () => {
      project(a,true)
      update(key,{profile:room})
      const source = captureOrigin(room)!
      let release!: (p:unknown)=>void, fail!: (e:Error)=>void, calls = 0
      call = async method => {
        if (method !== 'sendGroup') return method === 'outbox' ? [] : new Promise(()=>{})
        calls++
        return new Promise((done,reject)=>{release=done;fail=reject})
      }
      const pending = resend(key,{...payload,profile:room})
      assert.equal(thread().submitting,true)
      if (change === 'drop' || change === 'back') receive({kind:'connection',profile:room,state:'reconnecting'},source)
      if (change === 'back') receive({kind:'connection',profile:room,state:'online'},captureOrigin(room))
      if (change === 'provider') receive({kind:'usageChanged',profile:room,accounts:true},source)
      if (change === 'account') useHQ.setState({host:{...get().host!,account:{provider:'fictional',user:'second'}} as never})
      if (change === 'login') project(replacement,true)
      if (change === 'away' || change === 'return') project(b,true)
      if (change === 'return') project(a)
      const before = thread()
      if (outcome === 'lost') fail(Error('socket closed'))
      else release({accepted:outcome === 'accepted'})
      await pending
      if (get().chatOwner !== a) {
        assert.equal(thread(),before)
        project(a)
      }
      assert.equal(calls,1)
      assert.equal(thread().submitting,false)
      assert.equal(thread().rows.length,1)
      assert.equal(thread().rows[0].delivery,{accepted:undefined,refused:'failed',lost:'unknown'}[outcome])
      assert.equal(!!sendPayload(id),outcome !== 'accepted')
    })
  }
}

test('an uncertain receipt leaves the only durable copy until the journal has it', async () => {
  for (const saved of [false,true]) {
    project(a,true)
    const source = captureOrigin(profile)!
    let release!: (p:unknown)=>void, sent = ''
    call = async (method,q:{id:string}) => {
      if (method !== 'send') return new Promise(()=>{})
      sent = q.id
      return new Promise(done=>{release=done})
    }
    setDraft('Only copy',key)
    const pending = send()
    if (saved) receive({kind:'sendSaved',profile,id:sent},source)
    release({sid,status:'unknown',run:'',failure:{stage:'unanswered',retry:false}})
    await pending
    assert.equal(thread().submitting,false)
    assert.equal(thread().rows[0].delivery,'unknown')
    assert.equal(thread().draft,'')
    assert.equal(JSON.parse(drafts(a).getItem('hq.draft:'+key)!),saved ? '' : 'Only copy')
    drafts(a).setItem('hq.draft:'+key,JSON.stringify(''))
  }
})

for (const review of ['confirmed','restored']) test(`a journal review of the same session under another key (${review}) cannot strand the call`, async () => {
  project(a,true)
  const id = 'mirrored-'+review, mine = {...payload,id}
  const other = 'otto::mirror'
  useHQ.setState(s => ({threads:{...s.threads,[other]:make()}}))
  let release!: (p:unknown)=>void, submits = 0
  call = async method => {
    if (method === 'send') { submits++; return new Promise(done=>{release=done}) }
    if (method === 'open') return {sid,rows:[],epoch:'one',generation:3,running:false,prompts:[],queued:[]}
    if (method === 'recoveryReview') return review === 'confirmed' ? {accepted:[id],waiting:[]}
      : {accepted:[],waiting:[{payload:{...mine},time:1}]}
  }
  const pending = resend(key,mine)
  await loadChat(other,true)
  assert.equal(get().threads[other].rows.some(r=>r.id===id),review === 'restored')
  release({sid,status:'accepted',run:'exact',generation:3})
  await pending
  assert.equal(submits,1)
  assert.equal(thread().submitting,false)
  assert.equal(thread().rows.find(r=>r.id===id)?.delivery,undefined)
  assert.equal(sendPayload(id),undefined)
})

test('an uncertain head holds its successor across a socket loss; nothing is submitted twice',async () => {
  project(a,true)
  const disk = ['first','second'].map((id,time)=>({id,time,key,profile,requested:sid,text:id,files:[],paused:false}))
  const sent:string[] = []
  call = async (method,q:{action:string,id:string}) => {
    if (method === 'open') return new Promise(()=>{})
    if (method === 'outbox') {
      if (q.action === 'pause') for (const row of disk) row.paused = true
      return disk.map(row=>({...row}))
    }
    if (method === 'outboxDraft') return {...payload,id:q.id,text:q.id,outbox:true}
    if (method === 'recoveryCheck') return 'uncertain'
    if (method !== 'send') return
    sent.push(q.id)
    disk.shift()
    receive({kind:'connection',profile,state:'reconnecting'},captureOrigin(profile))
    return {sid,status:'unknown',run:'',failure:{stage:'unanswered',retry:false}}
  }
  const stop = watchOutbox()
  try {
    await tick()
    receive({kind:'connection',profile,state:'online'},captureOrigin(profile))
    await tick(); await tick()
    assert.deepEqual(sent,['first'])
    assert.equal(thread().submitting,false)
    assert.equal(thread().rows.find(r=>r.id==='first')?.delivery,'unknown')
    assert.deepEqual(useOutbox.getState().items.map(i=>i.id),['second'])
  } finally { stop(); useOutbox.setState({items:[]}) }
})

test('a refusal that lands while another owner is shown still holds the messages behind it', async () => {
  project(a,true)
  let release!: (p:unknown)=>void
  const pauses:unknown[] = []
  call = async (method,q:{action?:string}) => {
    if (method === 'send') return new Promise(done=>{release=done})
    if (method === 'outbox') { if (q.action === 'pause') pauses.push(q); return [] }
    return new Promise(()=>{})
  }
  setDraft('Refused words',key)
  const pending = send()
  project(b,true)
  release({sid,status:'refused',run:'',failure:{stage:'refused',retry:false,reason:'Not accepted'}})
  await pending
  assert.equal(pauses.length,1)
  assert.equal((pauses[0] as {profile:string}).profile,profile)
  project(a)
  assert.equal(thread().submitting,false)
  assert.equal(thread().rows[0].delivery,'failed')
})


for (const [first,second] of [[a,b],[b,a]]) test(`two live ports: ${first[0]} hands off while ${second[0]} sends`, async () => {
  alias.close()
  const { attachChatSource } = await import('../src/store')
  const { ChatViews } = await import('../src/viewing')
  const visits = new ChatViews()
  const makePort = (owner: typeof a) => {
    const channel = owner.join('-')
    const calls: string[] = []
    let release!: (value:unknown)=>void, history!: (value:unknown)=>void
    let deliver!: (event:unknown)=>void, attempt: string | undefined
    const port = {
      listen(f: typeof deliver) { calls.push('subscribe'); deliver = f; return () => { calls.push('detach') } },
      async call(method:string,q:any) {
        switch (method) {
          case 'host': calls.push('connect'); return {...host(owner[0]),pluginAccountScope:owner[1],chatChannel:channel}
          case 'history': calls.push('history'); return new Promise(done=>{ history = done })
          case 'gatewayViewing': calls.push(q.length ? 'read' : 'withdraw'); return
          case 'send':
            calls.push(`prompt.submit:${q.text}`)
            assert.equal(q.profile,profile); assert.equal(q.sid,sid); assert.equal(q.id,id)
            attempt = q.uploadAttempt
            return new Promise(done=>{ release = done })
          case 'draftFiles': return
          default: throw Error('Unexpected '+method)
        }
      },
    }
    return { calls, port, stamp:()=>({channel,profile,cycle:0,attempt}),
      event:(ev:object,stamp?:object)=>deliver({...ev,chatStamp:stamp ?? {channel,profile,cycle:0,attempt}}),
      page:()=>history({rows:[{id:'forbidden',role:'assistant',text:'Old page',time:1}]}),
      receipt:()=>release({sid,status:'started',run:id,generation:3}) }
  }
  const left = makePort(first), right = makePort(second)
  const one = await attachChatSource(left.port as never), two = await attachChatSource(right.port as never)
  const file = {id:'one',name:'one',bytes:1,mime:'text/plain'}
  const progress = {kind:'upload',message:id,file:'one',state:'uploading',percent:25}
  const focus = (owner:typeof a) => visits.report(owner,[{profile,session:sid}])
  project(first,true); focus(first)
  const past = earlier(key), firstSend = resend(key,{...payload,text:'Amber',files:[file]})
  project(second,true); focus(second)
  const secondSend = resend(key,{...payload,text:'Quartz',files:[file]})
  const before = thread(), inactive = () => get().books![JSON.stringify(first)][key]
  left.event(progress,{...left.stamp(),channel:'not-admitted'})
  left.event(progress,{...left.stamp(),attempt:'wrong'})
  assert.equal(inactive().rows[0].files?.[0].uploadPercent,undefined)
  left.event(progress)
  assert.equal(inactive().rows[0].files?.[0].uploadPercent,25)
  left.event({kind:'sendSaved',profile,id})
  left.event({kind:'chat',profile,sid,type:'message.delta',payload:{text:'A only'}})
  left.event({kind:'connection',profile,state:'reconnecting'})
  left.event({kind:'connection',profile,state:'online'},{...left.stamp(),cycle:1})
  left.event({...progress,percent:50})
  assert.equal(inactive().rows[0].files?.[0].uploadPercent,25)
  one.close()
  const other = bindChats({...host(first[0]),pluginAccountScope:'new'})
  const next = makePort(other), replacement = await attachChatSource(next.port as never)
  left.event({...progress,percent:75})
  left.page(); left.receipt()
  await Promise.all([past,firstSend])
  assert.equal(thread(),before)
  assert.equal(sendPayload(id)?.text,'Quartz')
  assert.equal(inactive().submitting,false)
  assert.equal(inactive().rows.length,1)
  assert.equal(inactive().rows[0].run,id)
  right.event(progress)
  assert.equal(thread().rows[0].files?.[0].uploadPercent,25)
  right.receipt(); await secondSend
  two.close(); visits.clear(); visits.clear(); replacement.close()
  project(first)
  assert.equal(thread().rows[0].text,'Amber')
  assert.equal(sendPayload(id),undefined)
  assert.deepEqual(left.calls,['connect','subscribe','read','history','prompt.submit:Amber','withdraw','detach'])
  assert.deepEqual(right.calls,['connect','subscribe','read','prompt.submit:Quartz','withdraw','detach'])
  assert.deepEqual(next.calls,['connect','subscribe','detach'])
})


const livePort = (owner: typeof a) => {
  const channel = owner.join('-'), calls:string[] = []
  let deliver!: (event:unknown)=>void, release!: (value:unknown)=>void, attempt: string | undefined
  const port = {
    listen(f: typeof deliver) { deliver = f; return () => {} },
    async call(method:string,q:any) {
      calls.push(method)
      if (method === 'host') return {...host(owner[0]),pluginAccountScope:owner[1],chatChannel:channel}
      if (method === 'send') { attempt = q.uploadAttempt; return new Promise(done=>{ release = done }) }
      if (method === 'open') return new Promise(()=>{})
    },
  }
  return { port, calls, receipt:(value:unknown)=>release(value),
    event:(ev:object,stamp?:object)=>deliver({...ev,chatStamp:{channel,profile,cycle:0,attempt,...stamp}}) }
}
const oneFile = {id:'one',name:'one',bytes:1,mime:'text/plain'}

test('inactive journal replays exactly once on the submitting gateway without projecting it', async t => {
  const { attachChatSource } = await import('../src/store')
  const { watchSettlement } = await import('../src/settlement')
  const { receiptBackoff } = await import('../src/shared/settlingSend')
  const { transmit } = await import('../electron/transmit')
  const { Recovery } = await import('../electron/recovery')
  const { Authority } = await import('./support/authority')
  const { mkdtempSync, rmSync } = await import('node:fs')
  const { tmpdir } = await import('node:os')
  const { join } = await import('node:path')
  const root = mkdtempSync(join(tmpdir(), 'book-replay-'))
  t.after(() => rmSync(root, { recursive:true, force:true }))
  const owner = bindChats(host('amber')), other = bindChats(host('quartz'))
  const cipher = { isEncryptionAvailable: () => true, encryptString: (s:string) => Buffer.from(s).reverse(),
    decryptString: (b:Buffer) => Buffer.from(b).reverse().toString() }
  const journal = new Recovery(root, cipher, () => 'bot-home', undefined, undefined,
    { gateway:owner[0], account:owner[1], adopt:false })
  const api = new Authority(), checks:unknown[] = [], foreign:string[] = []
  const params = {input_id:id, session_id:sid, text:'Amber only', api_text:'Frozen context'}
  let release!: () => void
  const held = new Promise<void>(resolve => { release = resolve })
  const original = call
  call = async (method, q:{action?:string}) => {
    // Switching hosts also inventories local voice memos, unrelated to chat.
    if (method === 'memoTakes' && q?.action === 'list') return []
    foreign.push('window:' + method)
  }
  t.after(() => { call = original })
  const attach = (target: typeof a) => attachChatSource({
    listen: () => () => {},
    async call(method:string,q:any) {
      if (method === 'host') return {...host(target[0]), chatChannel:target[0]}
      if (target !== owner) return foreign.push(method)
      if (method === 'send') return transmit(journal,q,async assign => {
        assign(sid,q.text,params)
        api.admit(params, owner[0], profile)
        await held
        return {sid,run:'',status:'unknown'}
      }, () => assert.fail('save'))
      if (method === 'recoveryCheck') {
        checks.push(q)
        return journal.replay(q.profile,q.sid,q.id,{
          current:() => true, submit:async p => api.admit(p,owner[0],profile),
        },q.last)
      }
      foreign.push('unexpected:' + method)
    },
  } as never)
  const left = await attach(owner), right = await attach(other)
  t.after(() => { left.close(); right.close() })
  t.mock.timers.enable({apis:['Date','setTimeout'], now:Date.now()})
  project(owner,true)
  const stop = watchSettlement()
  t.after(stop)
  const sending = resend(key,{...payload,text:params.text})
  await tick()
  assert.deepEqual(api.calls,[params])
  project(other,true)
  setDraft('Quartz only',key)
  const untouched = thread(), hidden = () => get().books![JSON.stringify(owner)][key]
  release()
  await sending
  await tick()
  assert.equal(hidden().rows[0].delivery,'unknown')
  assert.equal(hidden().submitting,false)
  assert.equal(journal.list().length,1)
  for (const delay of receiptBackoff) { t.mock.timers.tick(delay + 1); await tick() }
  assert.deepEqual(checks,[{profile,id,sid,last:false}])
  assert.deepEqual(api.calls,[params,params])
  assert.equal(api.executions,1)
  assert.equal(api.stored.size,1)
  assert.deepEqual(journal.list(),[])
  assert.equal(get().chatOwner,other)
  assert.equal(thread(),untouched)
  assert.equal(thread().draft,'Quartz only')
  assert.deepEqual(foreign,[])
  assert.deepEqual(hidden().rows,[])
  project(owner)
  await tick()
  assert.equal(sendPayload(id),undefined)
  assert.equal(api.calls.length,2)
})

test('a host reread with another provider account keeps the admitted home source live', async () => {
  const { attachChatSource } = await import('../src/store')
  const owner = bindChats(host('third')), live = livePort(owner)
  const attached = await attachChatSource(live.port as never)
  try {
    project(owner,true)
    const pending = resend(key,{...payload,files:[oneFile]})
    useHQ.setState({host:{...get().host!,account:{provider:'fictional',user:'second'}} as never})
    live.event({kind:'upload',message:id,file:'one',state:'uploading',percent:25})
    assert.equal(thread().rows[0].files?.[0].uploadPercent,25)
    live.receipt({sid,status:'started',run:'exact',generation:3})
    await pending
    assert.equal(thread().submitting,false)
    assert.equal(thread().rows[0].delivery,undefined)
    assert.equal(sendPayload(id),undefined)
    live.event({kind:'connection',profile,state:'reconnecting'})
    assert.equal(thread().loading,true)
    assert.equal(live.calls.filter(c=>c==='send').length,1)
  } finally { attached.close() }
})

test('the reply may overtake the last upload event: only the exact attempt marks the failed file', async () => {
  const { attachChatSource } = await import('../src/store')
  const owner = bindChats(host('fourth')), live = livePort(owner)
  const attached = await attachChatSource(live.port as never)
  try {
    project(owner,true)
    const pending = resend(key,{...payload,files:[oneFile]})
    live.receipt({sid,status:'unsent',run:'',failure:{stage:'unsent',retry:false,reason:'Upload interrupted'}})
    await pending
    assert.equal(thread().submitting,false)
    assert.equal(thread().rows[0].delivery,'failed')
    const failed = {kind:'upload',message:id,file:'one',state:'failed'}
    live.event(failed,{attempt:'another'})
    live.event(failed,{channel:'not-admitted'})
    assert.equal(thread().rows[0].files?.[0].upload,undefined)
    live.event(failed)
    assert.equal(thread().rows[0].files?.[0].upload,'failed')
    assert.equal(live.calls.filter(c=>c==='send').length,1)
  } finally { attached.close() }
})


test('the journal notice of the very call clears the composer copy after the socket is gone; nothing else may', async () => {
  const { attachChatSource } = await import('../src/store')
  const owner = bindChats(host('fifth')), live = livePort(owner)
  const attached = await attachChatSource(live.port as never)
  try {
    project(owner,true)
    const disk = () => JSON.parse(drafts(owner).getItem('hq.draft:'+key) ?? '""')
    setDraft('Journal has it',key)
    const pending = send()
    const sent = thread().rows[0].id
    live.event({kind:'connection',profile,state:'reconnecting'},{socket:2})
    live.event({kind:'sendSaved',profile,id:sent},{channel:'not-admitted'})
    live.event({kind:'sendSaved',profile,id:sent},{attempt:'another'})
    live.event({kind:'sendSaved',profile,id:'another'})
    assert.equal(disk(),'Journal has it')
    live.event({kind:'sendSaved',profile,id:sent},{socket:1})
    assert.equal(disk(),'')
    live.receipt({sid,status:'unknown',run:'',failure:{stage:'unanswered',retry:false}})
    await pending
    assert.equal(thread().submitting,false)
    assert.equal(thread().rows[0].delivery,'unknown')
    assert.equal(thread().draft,'')
    assert.equal(disk(),'')
    assert.equal(live.calls.filter(c=>c==='send').length,1)
  } finally { attached.close() }
})


test('a late opening preview cannot put the old draft back after stored-session verification', async () => {
  const { LinkedBook } = await import('../src/chatSources')
  let notify!:(ev:any)=>void
  const peer = new LinkedBook({
    listen(f:any) { notify=f; return () => {} },
    async call() { return {stream:'live',running:false,rows:[]} },
  } as never)
  const seen:string[]=[]
  const stop=peer.listen(({view})=>seen.push(view.openingDraft ?? (view.ready?'ready':'update')))
  const token='only', frame=(view:object)=>notify({kind:'linkedChat',token,view:{running:false,rows:[],...view}})
  const open=peer.request({action:'open',token,id:'other',profile})
  frame({opening:[],openingDraft:'retained'})
  await open
  // IPC invoke may resolve before the already posted second preview arrives.
  frame({opening:[],openingDraft:'retained'})
  frame({stream:'live',opening:[],openingDraft:'retained'})
  frame({stream:'live'})
  frame({ready:true})
  stop()
  assert.deepEqual(seen,['retained','update','ready'])
})

test('linked source binds updates to the admitted stream, not a recycled token', async () => {
  const { LinkedBook } = await import('../src/chatSources')
  const actions:string[] = [], views:string[] = []
  let notify!:(ev:any)=>void
  const peer = new LinkedBook({
    listen(f:any) { notify=f; return () => actions.push('detach') },
    async call(op:string,q:any) {
      assert.equal(op,'linkedChat')
      actions.push(q.action)
      return {stream:'original',running:false,rows:[]}
    },
  } as never)
  const stop = peer.listen(ev=>views.push(ev.view.stream!))
  const token='one', frame = (stream:string)=>({kind:'linkedChat',token,view:{stream,running:false,rows:[]}})
  notify(frame('original'))
  await peer.request({action:'open',token,id:'other',profile})
  notify(frame('wrong')); notify(frame('original'))
  await peer.request({action:'close',token})
  notify(frame('original'))
  stop()
  assert.deepEqual(views,['original'])
  assert.deepEqual(actions,['open','close','detach'])
})

for (const mode of ['one','two','parallel','away','roster','host','default','recreated','active','paused','locked','asleep','superseded','failed','ready-first','new-chat','no-head']) {
  test(`queue fence: ${mode}`, async t => {
    const bridge=admitPort(window.hq,{...host('left'),chatChannel:'queue-'+mode} as never,()=>{})
    t.after(()=>bridge.close())
    project(a,true)
    t.mock.timers.enable({apis:['Date','setTimeout'],now:100000})
    const key = mode==='new-chat' ? 'otto::draft-new' : 'otto::same'
    const other = 'wren::other'
    const bots = [...get().bots,{id:'wren',name:'Wren'} as never]
    useHQ.setState({bots,key:other,...withThreads(get().books!,a,{
      [key]:{...make(),sid:mode==='new-chat'?undefined:sid,requested:mode==='new-chat'?undefined:sid,locked:mode==='locked'?'Locked':undefined},
      [other]:{...make(),profile:'wren',sid:'other',requested:'other'},
    })})
    const row = (id:string,k=key,p=profile,session=sid) => ({id,time:1,key:k,profile:p,requested:session,text:id,files:[],paused:mode==='paused'})
    const disk = [row('alpha')]
    if (mode==='no-head') disk.length=0
    if (mode==='new-chat') Object.assign(disk[0],{requested:undefined,fresh:true})
    if (mode==='two') disk.push(row('beta'))
    if (mode==='parallel') disk.push(row('wren',other,'wren','other'))
    const sent:string[] = [], opens:string[] = [], drafts:string[] = []
    let release: (() => void) | undefined
    let snapshot: string | undefined
    call = async (method,q:{action:string,id:string,profile:string,connect?:string}) => {
      if (method==='outbox') return disk.map(r=>({...r,socket:snapshot}))
      if (method==='open') {
        opens.push(`${q.profile}:${q.connect ?? 'read'}`)
        if (mode==='failed') throw Error('Connection lost')
        await new Promise<void>(resolve=>{release=resolve})
        return {sid,rows:[],epoch:'one',generation:3,running:false,prompts:[],queued:[]}
      }
      if (method==='outboxDraft') {
        drafts.push(q.id)
        const r=disk.find(r=>r.id===q.id)!
        if (mode==='new-chat') assert.equal(get().threads[key].sid,undefined)
        return {...payload,...r,sid:r.requested,outbox:true}
      }
      if (method==='send') {
        sent.push(q.id)
        const [r]=disk.splice(disk.findIndex(r=>r.id===q.id),1)
        return {sid:r.requested ?? 'created',status:'accepted',run:q.id,generation:3}
      }
    }
    const event = (state:'reconnecting'|'offline'|'online') => receive({kind:'connection',profile,state},captureOrigin(profile))
    const advance = async (ms:number) => { await tick(); t.mock.timers.tick(ms); await tick() }
    const stop=watchOutbox()
    try {
      const active = ['active','host','roster','default','recreated'].includes(mode)
      if (['one','two','away','ready-first'].includes(mode)) {
        update(key,{submitting:true})
        await tick()
        assert.equal(useOutbox.getState().items[0].id,'alpha')
        event('offline') // terminal exit while a preceding handoff is returning
        update(key,{submitting:false})
      } else event(active?'reconnecting':'offline') // before the asynchronous list reaches this renderer
      if (mode==='asleep') useHQ.setState({status:'offline'})
      await advance(100)
      const prior = mode==='parallel'?['wren']:[]
      assert.deepEqual(sent,prior)
      assert.deepEqual([...opens],[])
      if (mode==='away') { project(replacement,true); await advance(60000); assert.deepEqual([...opens],[]); project(a); useHQ.setState({key:other}) }
      if (mode==='superseded') event('reconnecting')
      if (mode==='active' || mode==='superseded') {
        await advance(60000); assert.deepEqual([...opens],[]); assert.deepEqual(sent,[])
        event('online')
      }
      if (mode==='host' || mode==='roster' || mode==='default' || mode==='recreated') {
        snapshot = mode==='default'?'absent':'online'
        if (mode==='host') useHQ.setState({host:{...get().host!}})
        if (mode==='roster') useHQ.setState({bots:[...bots]})
        if (mode==='default') { useHQ.setState({status:'offline'});await tick();useHQ.setState({status:'online'}) }
        if (mode==='recreated') { useHQ.setState({bots:[]});await tick();useHQ.setState({bots}) }
      }
      await advance(5000)
      assert.deepEqual(drafts,prior)
      if (['asleep','locked','paused','no-head'].includes(mode)) { assert.deepEqual([...opens],[]); return }
      assert.deepEqual([...opens],[profile+':read'])
      if (mode==='failed') { assert.deepEqual(sent,[]); return }
      if (mode==='ready-first') { event('online'); await tick(); assert.deepEqual(drafts,[]) }
      release!(); await advance(60000)
      assert.deepEqual(sent,[...prior,'alpha',...(mode==='two'?['beta']:[])])
      assert.deepEqual(drafts,sent)
      assert.equal(disk.length,0)
      assert.ok(!get().threads[key]?.submitting)
    } finally { stop(); useOutbox.setState({items:[]}); project(a,true); update(key,{sid:undefined}); event('online'); release?.(); await tick() }
  })
}

// Exercise the actual on-disk queue behind the renderer, not an array of rows
// that already have a paused bit set by the test.
async function isolatedJournal(t: import('node:test').TestContext) {
  const { mkdtempSync, rmSync } = await import('node:fs')
  const { tmpdir } = await import('node:os')
  const { join } = await import('node:path')
  const root = mkdtempSync(join(tmpdir(), 'owner-queue-'))
  t.after(() => rmSync(root, { recursive:true, force:true }))
  const cipher = { isEncryptionAvailable: () => true, encryptString: (s:string) => Buffer.from(s).reverse(),
    decryptString: (b:Buffer) => Buffer.from(b).reverse().toString() }
  return {root,cipher}
}
for (const mode of ['restart','pause','draft lost','socket lost','not verified','briefly locked','changing Bot','after handoff'])
  test(`joined queue: ${['restart','pause'].includes(mode) ? 'restart under a Bot fence, inactive pause='+(mode==='pause') : mode}`,async t=>{
  const pause = mode==='pause', drop = mode!=='restart' && !pause
  const {root,cipher}=await isolatedJournal(t)
  const {Outbox}=await import('../electron/outbox')
  const {holdQueue}=await import('../src/outbox')
  const {attachChatSource}=await import('../src/store')
  t.mock.timers.enable({apis:['Date','setTimeout'],now:Date.now()})
  const owner=bindChats(host('river')), other=bindChats(host('hill'))
  const reopen=()=>new Outbox(root,cipher,()=>'/fictional/otto',{} as never,undefined,
    {gateway:owner[0],account:owner[1],adopt:false})
  const writer=reopen()
  writer.perform({action:'add',profile,id,key,requested:sid,session:sid,text:'First note',files:[]})
  if(drop) writer.perform({action:'add',profile,id:'second',key,requested:sid,session:sid,text:'Second note',files:[]})
  let lost=false
  const quota:string[]=[]
  t.after(()=>{assert.deepEqual(quota,[])})
  const disk=reopen(), sent:string[]=[], reads:string[]=[], holds:string[]=[], foreign:string[]=[]
  assert.equal(disk.list()[0].paused,true)
  const attach=(target:typeof owner)=>attachChatSource({listen:()=>()=>{},async call(method:string,q:any){
    if(['combinedUsage','model.options','session.stats','usage.bars','session.account_usage'].includes(q?.method ?? method))
      quota.push(q?.method ?? method)
    if(method==='host') return {...host(target[0]),chatChannel:target[0]}
    if(target!==owner) {
      if(method==='outbox' && q.action==='list') return []
      foreign.push(method); return []
    }
    if(method==='outbox') {
      if(q.action==='pause') holds.push(q.key)
      return disk.perform(q)
    }
    if(method==='open') {reads.push(q.sid);return {sid,storedId:sid,rows:[],epoch:'one',generation:3,running:false,prompts:[],queued:[]}}
    if(method==='outboxDraft') {
      if(mode==='draft lost' && !lost) {lost=true;throw Error('Connection closed.')}
      return disk.draft(q)
    }
    if(method==='send') {
      disk.expect(q)
      if(drop && !lost) {
        lost=true
        if(mode==='not verified') throw Error('Reopen the original conversation first.')
        if(mode==='briefly locked') throw Error("Error invoking remote method 'hq:call': Error: Read-only gateway. Open Gateways to allow changes.")
        if(mode==='changing Bot') throw Error('Wait for the Bot change to finish.')
        if(mode==='after handoff') {disk.handoff(q);sent.push(q.id)}
        receive({kind:'connection',profile,state:'reconnecting'},captureOrigin(profile))
        throw Error('Socket closed.')
      }
      disk.handoff(q);sent.push(q.id)
      return {sid,status:'started',run:'admitted'}
    }
  }} as never)
  const first=await attach(owner), second=await attach(other)
  project(owner,true); update(key,{requested:sid})
  const notices:string[]=[]
  const off=useHQ.subscribe((s,old)=>{if(s.notice && old.notice!==s.notice) notices.push(s.notice)})
  const stop=watchOutbox()
  try {
    if(drop) {
      await tick();assert.ok(lost)
      if(mode==='after handoff') {
        assert.equal(thread().rows.find(row=>row.id===id)?.delivery,'unknown')
        assert.deepEqual(sent,[id]);return
      }
      assert.deepEqual({notices,holds,sent},{notices:[],holds:[],sent:[]})
      assert.equal(thread().rows.some(row=>row.id===id),false)
      assert.equal(sendPayload(id),undefined)
      assert.ok(!thread().submitting)
      assert.deepEqual(disk.list().map(r=>[r.id,r.paused]),[[id,false],['second',false]])
      if(mode==='socket lost') {
        t.mock.timers.tick(60000);await tick();assert.deepEqual(sent,[])
        receive({kind:'connection',profile,state:'online'},captureOrigin(profile));await tick()
      }
      for(let i=0;i<3;i++){t.mock.timers.tick(6000);await tick()}
      assert.deepEqual(sent,[id,'second']);assert.deepEqual(holds,[]);assert.deepEqual(notices,[])
      assert.deepEqual(reopen().list(),[]);return
    }
    receive({kind:'connection',profile,state:'reconnecting'},captureOrigin(profile))
    await tick();t.mock.timers.tick(60000);await tick()
    assert.deepEqual(disk.list().map(r=>[r.session,r.paused]),[[sid,false]])
    assert.deepEqual([reads,sent],[[],[]])
    if(pause) {
      project(other,true);await tick()
      holdQueue(profile,key,owner);await tick()
      assert.deepEqual(holds,[key]);assert.deepEqual(foreign,[])
      project(owner);await tick()
    }
    receive({kind:'connection',profile,state:'online'},captureOrigin(profile));await tick()
    t.mock.timers.tick(60000);await tick()
    assert.deepEqual(sent,pause?[]:[id])
    const after=reopen();after.note([profile])
    assert.deepEqual(after.list().map(r=>[r.id,r.paused]),pause?[[id,true]]:[])
  } finally {off();stop();first.close();second.close();useOutbox.setState({items:[]})}
})

// Two consumers of the same sealed file. Keep the winner in flight while
// the other tries to claim it, then advance beyond every scheduled check.
for (const mode of ['waiting','watcher-first','restore-first']) test(`joined peer: ${mode}, no peer view`,async t=>{
  const {root,cipher}=await isolatedJournal(t)
  const {Recovery}=await import('../electron/recovery')
  const {LinkedChats}=await import('../electron/linkedChat')
  const {transmit}=await import('../electron/transmit')
  const {Authority}=await import('./support/authority')
  const {attachChatSource}=await import('../src/store')
  const {watchSettlement}=await import('../src/settlement')
  t.mock.timers.enable({apis:['Date','setTimeout'],now:Date.now()})
  const owner=bindChats(host('river')), other=bindChats(host('hill')), api=new Authority()
  const scope={gateway:owner[0],account:owner[1],adopt:false}
  const book=()=>new Recovery(root,cipher,()=>'/fictional/otto',undefined,undefined,scope,'window')
  const journal=book(), params={input_id:id,session_id:sid,text:'One note'}
  const sent:string[]=[], checks:string[]=[], confirms:string[]=[], views:string[]=[], calls:string[]=[]
  let release!:()=>void
  const held=new Promise<void>(resolve=>{release=resolve})
  const submit=async (where:string,p:typeof params)=>{sent.push(where);await held;return api.admit(p,owner[0],profile)}
  if(mode==='waiting') journal.park(profile,sid,id,params.text,[])
  else await transmit(journal,{...payload,text:params.text},async assign=>{
    assign(sid,params.text,params);api.admit(params,owner[0],profile);return {sid,status:'unknown',run:''}
  },()=>assert.fail('save'))
  const linked=new LinkedChats('window',{read:()=>[{id:owner[0],name:'River',all:false,bots:[{profile,name:'Otto',individual:true}]}],save(){}},
    async()=>[{id:owner[0],name:'River',state:'online' as const,bots:[{profile,name:'Otto',unread:0,working:false}]}],
    source=>({owner:{account:owner[1],generation:'lease'},hermes:true,
      delivery:{journal:book(),port:(_p:string,_s:string,current:()=>boolean)=>({current,submit:(p:typeof params)=>submit('restore',p)})},
      roster:async()=>[{id:profile,name:'Otto'}],mainSession:async()=>sid,
      open:async()=>({...make(),storedId:sid}),confirm:async()=>{confirms.push(source);return false},
      send:async(q:any,assign:any,upload:any)=>{
        upload.commit();assign(q.sid,q.text,params);await submit('waiting',{input_id:q.id,session_id:q.sid,text:q.text})
        return {sid,status:'started',run:'one'}
      },close(){},
    } as never),()=>false,token=>views.push(token))
  linked.source=()=>({ready:true});await linked.list({})
  const discover=()=>Recovery.linkedTargets(root,cipher,'window',owner[1])
  const target=discover()[0];assert.equal(target.id,id)
  const restore=()=>linked.restoreLinked(owner[0],target,()=>true,discover)
  const source=await attachChatSource({listen:()=>()=>{},async call(method:string,q:any){
    if(method==='host')return {...host(owner[0]),chatChannel:'river'}
    calls.push(method);assert.equal(method,'recoveryCheck');checks.push(q.id)
    return journal.replay(q.profile,q.sid,q.id,{current:()=>true,submit:p=>submit('watcher',p as typeof params)},q.last)
  }} as never)
  project(owner,true)
  update(key,{rows:[{role:'user',text:params.text,id,time:1,delivery:'unknown',failure:{stage:'unanswered',retry:false}}]})
  project(other,true);setDraft('Hill only',key)
  const step=async(ms:number)=>{t.mock.timers.tick(ms);await tick()}
  if(mode==='restore-first') {restore();await step(1600)}
  const stop=watchSettlement()
  try {
    await tick();await step(1600)
    if(mode!=='restore-first') {restore();await step(1600)}
    assert.deepEqual(checks,[id])
    assert.deepEqual(sent,[mode==='waiting'?'waiting':mode==='restore-first'?'restore':'watcher'])
    if(mode!=='waiting') assert.deepEqual(confirms,[owner[0]])
    release();await tick()
    for(let i=0;i<6;i++)await step(61000)
    assert.deepEqual([...new Set(calls)],['recoveryCheck'])
    assert.equal(sent.length,1);assert.deepEqual(discover(),[])
    assert.deepEqual(api.calls,mode==='waiting'?[params]:[params,params]);assert.equal(api.executions,1)
    assert.equal(api.stored.size,1);assert.deepEqual(views,[]);assert.equal(thread().draft,'Hill only')
  } finally {release();stop();source.close();linked.close()}
})


test('a lost transcript racing ready cannot strand a sealed message', async t => {
  const {watchSettlement} = await import('../src/settlement')
  t.mock.timers.enable({apis:['Date','setTimeout'], now:Date.now()})
  project(a,true)
  const bridge=admitPort(window.hq,{...host('left'),chatChannel:'lost-transcript'} as never,()=>{})
  t.after(()=>bridge.close())
  const sent:string[] = [], checks:string[] = []
  let reject!: (e:Error)=>void, opens=0
  call = async (method,q:{id:string}) => {
    if(method==='send') {
      sent.push(q.id)
      receive({kind:'connection',profile,state:'reconnecting'},captureOrigin(profile))
      return {sid,status:'unknown',failure:{stage:'unanswered',retry:false}}
    }
    if(method==='open') {
      if(++opens===1) return new Promise((_,no)=>{reject=no})
      return {sid,rows:[],epoch:'one',generation:3,running:false,prompts:[],queued:[]}
    }
    if(method==='recoveryCheck') {checks.push(q.id);return 'accepted'}
  }
  const stop=watchSettlement()
  try {
    setDraft('Check this drawing',key)
    await send();await tick()
    assert.equal(opens,1)
    receive({kind:'connection',profile,state:'online'},captureOrigin(profile))
    reject(Error('gateway not connected: session.transcript'))
    await tick()
    for(let i=0;i<5;i++){t.mock.timers.tick(10000);await tick()}
    assert.equal(sent.length,1);assert.deepEqual(checks,sent)
    assert.equal(thread().error,undefined);assert.equal(thread().rows.some(m=>m.delivery),false)
  } finally {stop()}
})
