import test from 'node:test'
import assert from 'node:assert/strict'
import { GatewaySourceBroker, type GatewaySource } from '../electron/gatewaySourceBroker'
import { GatewayPortraits, portraitBytes, portraitLimits } from '../electron/gatewayPortraits'

// Fictional one-pixel raster. Decoder validation is exercised in Electron.
const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg=='
function fixture() {
  let generation = 'account-a:connection-1', version = '1', online = true, offered = true, reads = 0
  let release: (() => void) | undefined
  const sources = (): GatewaySource[] => [{id:'A', name:'Studio', generation, permissions:'read',
    presence: () => ({state:online ? 'online' : 'offline', bots:offered ? [{profile:'jasper', name:'Jasper', unread:0, working:false}] : []}),
    portrait: profile => profile === 'jasper' ? {version, read:async () => {reads++; if (release) await new Promise<void>(r => {release = r}); return png}} : undefined,
    read:async () => ({state:'online', bots:[]}), close() {}}]
  const broker = new GatewaySourceBroker(sources)
  const row = () => broker.start(1,'view',()=>{}).find(s=>s.id==='A')!.bots[0].row
  const images = new GatewayPortraits((id,profile)=>broker.portraitSource(id,profile), bytes=>new Uint8Array(bytes))
  return {broker,images,row, reads:()=>reads, generation:(v:string)=>{generation=v}, version:(v:string)=>{version=v}, offline:()=>{online=false}, remove:()=>{offered=false}}
}

test('broker revokes on picture, transport, offline and removed offers, not unchanged publication', () => {
  const f=fixture(), revoked:string[]=[]
  f.broker.onPortraitChange=id=>revoked.push(id || '')
  f.row();revoked.length=0
  f.broker.changed('A');assert.deepEqual(revoked,[])
  f.version('2');f.broker.changed('A');assert.deepEqual(revoked,['A'])
  revoked.length=0;f.generation('other-account');f.broker.changed('A');assert.deepEqual(revoked,['A'])
  revoked.length=0;f.remove();f.broker.changed('A');assert.deepEqual(revoked,['A'])
  revoked.length=0;f.offline();f.broker.changed('A');assert.deepEqual(revoked,[]) // already unavailable after removal
})

test('byte cache also caps entry count for tiny images and rechecks authorization on hits', async () => {
  let reads=0, allowed=true
  const cache=new GatewayPortraits(()=>({stamp:'owner',portrait:{version:'1',read:async()=>{reads++;return png}}}),()=>new Uint8Array([7]))
  for(let i=0;i<portraitLimits.entries+1;i++) await cache.read('A',String(i),()=>allowed)
  await cache.read('A','0',()=>allowed)
  assert.equal(reads,portraitLimits.entries+2)
  allowed=false;await assert.rejects(cache.read('A','0',()=>allowed))
  assert.equal(reads,portraitLimits.entries+2)
})

test('revoked queued reads do not call the old source', async () => {
  const release:(()=>void)[]=[], calls:string[]=[]
  let generation='old'
  const cache=new GatewayPortraits((_id,profile)=>({stamp:generation,portrait:{version:'1',read:async()=>{
    calls.push(profile);await new Promise<void>(r=>release.push(r));return png
  }}}),b=>b)
  const jobs=['1','2','3'].map(profile=>cache.read('A',profile,()=>true))
  const settled=Promise.allSettled(jobs)
  generation='new';release.splice(0).forEach(r=>r())
  assert.deepEqual((await settled).map(r=>r.status),['rejected','rejected','rejected'])
  assert.deepEqual(calls,['1','2'])
})

test('OpenClaw and unsupported portrait providers keep the drawing without an asset read', async () => {
  let reads=0
  const source:GatewaySource={id:'A',name:'Studio',generation:'1',permissions:'read',engine:'openclaw',
    presence:()=>({state:'online',bots:[{profile:'jasper',name:'Jasper',unread:0,working:false}]}),
    read:async()=>({state:'online',bots:[]}),close(){},portrait:()=>({version:'1',read:async()=>{reads++;return png}})}
  const broker=new GatewaySourceBroker(()=>[source]);broker.start(1,'view',()=>{})
  assert.equal(broker.portraitSource('A','jasper'),undefined)
  delete source.engine;delete source.portrait
  assert.equal(broker.portraitSource('A','jasper'),undefined)
  assert.equal(reads,0)
})

test('source diagnostics cannot leak a path, endpoint or token through a failed portrait', async () => {
  const secret='https://studio.example.invalid/private?token=fictional /Users/me/private/avatar.png'
  const images=new GatewayPortraits(()=>({stamp:'owner',portrait:{version:'1',read:async()=>{throw Error(secret)}}}),b=>b)
  await assert.rejects(images.read('A','jasper',()=>true), error=>{
    assert.equal((error as Error).message,'This gateway picture is unavailable.')
    assert.equal(String(error).includes(secret),false)
    return true
  })
})

test('portrait source is narrow: wrong source/profile and not offered never read', async () => {
  const f=fixture();f.row()
  await assert.rejects(f.images.read('B','jasper',()=>true))
  await assert.rejects(f.images.read('A','other',()=>true))
  await assert.rejects(f.images.read('A','jasper',()=>false))
  f.remove();await assert.rejects(f.images.read('A','jasper',()=>true))
  assert.equal(f.reads(),0)
})
test('offered authorization remains window, source, profile and generation bound', async () => {
  const f=fixture(), row=f.row()
  assert.throws(()=>f.broker.resolve(2,'view',row,'open'))
  const before=f.broker.resolve(1,'view',row,'open')
  assert.deepEqual(before,{id:'A',profile:'jasper'})
  f.generation('account-a:connection-2')
  assert.throws(()=>f.broker.resolve(1,'view',row,'open'))
})
test('cache revocation, picture change, offline and account replacement', async () => {
  const f=fixture();f.row()
  const read=()=>f.images.read('A','jasper',()=>true)
  assert.ok(await read());assert.ok(await read());assert.equal(f.reads(),1)
  f.version('2');assert.ok(await read());assert.equal(f.reads(),2)
  f.generation('account-b:connection-1');assert.ok(await read());assert.equal(f.reads(),3)
  f.images.revoke('A');assert.ok(await read());assert.equal(f.reads(),4)
  f.offline();await assert.rejects(read())
})
test('type, SVG, oversized bytes and pixel dimensions are rejected before decoding', () => {
  assert.ok(portraitBytes(png))
  for(const value of ['https://example.invalid/avatar', 'data:image/svg+xml;base64,PHN2Zy8+', 'data:image/png;base64,PHN2Zy8+',png.replace('image/png','image/jpeg'), 'data:image/png;base64,'+'A'.repeat(3_000_000)]) assert.throws(()=>portraitBytes(value))
  const huge=portraitBytes(png);huge.writeUInt32BE(5000,16)
  assert.throws(()=>portraitBytes('data:image/png;base64,'+huge.toString('base64')))
})
test('stale await never caches or returns bytes: account, connection, picture, revocation, membership', async () => {
  for(const reason of ['account','connection','picture','revoke','membership']) {
    let stamp='a:1', version='1', allowed=true, release!:()=>void
    const images=new GatewayPortraits(()=>({stamp,portrait:{version,read:async()=>{await new Promise<void>(r=>release=r);return png}}}),b=>b)
    const flight=images.read('A','jasper',()=>allowed)
    if(reason==='account')stamp='b:1'
    if(reason==='connection')stamp='a:2'
    if(reason==='picture')version='2'
    if(reason==='revoke')images.revoke('A')
    if(reason==='membership')allowed=false
    release();await assert.rejects(flight)
  }
})
test('bounded LRU cache and shared-flight authorization', async () => {
  let reads=0
  const images=new GatewayPortraits(()=>({stamp:'a',portrait:{version:'1',read:async()=>{reads++;return png}}}),()=>new Uint8Array(portraitLimits.output))
  for(let i=0;i<100;i++)await images.read('A',String(i),()=>true)
  await images.read('A','0',()=>true)
  assert.equal(reads,101)
  const one=await images.read('A','0',()=>true);one![0]=99
  assert.equal((await images.read('A','0',()=>true))![0],0)
})
test('at most two active and 24 queued, no fanout from cache or unsupported sources', async () => {
  let active=0, peak=0; const releases:(()=>void)[]=[]
  const images=new GatewayPortraits(()=>({stamp:'a',portrait:{version:'1',read:async()=>{
    active++;peak=Math.max(peak,active);await new Promise<void>(r=>releases.push(r));active--;return png
  }}}),b=>b)
  const flights=Array.from({length:40},(_,i)=>images.read('A',String(i),()=>true))
  assert.equal(releases.length,2)
  while(releases.length || active) {releases.splice(0).forEach(r=>r());await new Promise(r=>setImmediate(r))}
  const result=await Promise.all(flights)
  assert.equal(peak,2);assert.equal(result.filter(Boolean).length,26)
})

test('portrait transport fencing does not change a conversation lease or swallow its disconnect', async () => {
  let connection='socket-1', connected=true, release!:()=>void
  const source:GatewaySource={id:'A',name:'Studio',generation:'account-1',permissions:'read',
    presence:()=>({state:'online',bots:[{profile:'jasper',name:'Jasper',working:false,unread:0}]}),
    portrait:()=>connected?{version:connection,read:async()=>{await new Promise<void>(r=>release=r);return png}}:undefined,
    read:async()=>({state:'online',bots:[]}),close(){}}
  const broker=new GatewaySourceBroker(()=>[source])
  const images=new GatewayPortraits((id,profile)=>broker.portraitSource(id,profile),b=>b)
  const changes:string[]=[]
  broker.onPortraitChange=(id,notify)=>{images.revoke(id,notify);if(notify!==false)changes.push(id!)}
  broker.start(1,'view',()=>{});changes.length=0
  const lease=broker.conversation('A',(_id,check)=>(event:string)=>{check();return event})
  const pending=images.read('A','jasper',()=>true)
  connected=false;broker.portraitsChanged()
  assert.equal(lease.client('connection-offline'),'connection-offline')
  assert.deepEqual(changes,['A'])
  connected=true;connection='socket-2';broker.portraitsChanged()
  // The account and profile are unchanged and available again when the old
  // response lands. It must not satisfy the replacement socket's request.
  const releaseOld=release
  const replacement=images.read('A','jasper',()=>true)
  assert.notEqual(release,releaseOld)
  releaseOld();await assert.rejects(pending)
  release();assert.ok(await replacement)
  assert.equal(lease.client('connection-online'),'connection-online')
  assert.deepEqual(changes,['A','A'])
  source.generation='account-2';assert.throws(()=>lease.check())
  lease.close()
})

test('unavailable sources settle and last-reader retirement does not broadcast renewal triggers', async () => {
  let state:'offline'|'connecting'|'closed'='offline', sleeping=false, removed=false
  const source:GatewaySource={id:'A',name:'Studio',generation:'account-1',permissions:'read',
    read:async()=>({state,bots:[]}),close(){}}
  const broker=new GatewaySourceBroker(()=>removed?[]:[{...source,sleeping}])
  const notifications:{id?:string;notify?:boolean}[]=[]
  broker.onPortraitChange=(id,notify)=>notifications.push({id,notify})
  for(const next of ['offline','connecting','closed','sleeping','removed']) {
    if(next==='sleeping')sleeping=true
    else if(next==='removed')removed=true
    else state=next as typeof state
    await broker.read('A')
    broker.changed('A')
    const before=notifications.filter(n=>n.notify!==false).length
    for(let i=0;i<20;i++) {
      if(state==='offline' && !sleeping && !removed)broker.offline('A')
      else broker.changed('A')
    }
    assert.equal(notifications.filter(n=>n.notify!==false).length,before,next+' must settle while idle')
  }
  assert.ok(notifications.some(n=>n.notify===false),'retirement still fences bytes silently')
})

test('retiring a pictured directory does not create a renewal edge on later publications', async () => {
  const source:GatewaySource={id:'A',name:'Studio',generation:'account-1',permissions:'read',
    read:async()=>({state:'online',bots:[{profile:'jasper',name:'Jasper',working:false,unread:0}]}),
    portrait:()=>({version:'picture-1',read:async()=>png}),close(){}}
  const broker=new GatewaySourceBroker(()=>[source])
  let events=0, retired=0
  broker.onPortraitChange=(_id,notify)=>{if(notify===false)retired++;else events++}
  await broker.read('A')
  assert.equal(events,1);assert.equal(retired,1)
  for(let i=0;i<20;i++)broker.changed('A')
  assert.equal(events,1,'retirement plus unrelated publications must not ask a renderer to reacquire')
})

test('silent retirement clears cached bytes and fences pending reads without notifying renderers', async () => {
  let reads=0, events=0, release!:()=>void, gated=false
  const images=new GatewayPortraits(()=>({stamp:'same-account',portrait:{version:'same-picture',read:async()=>{
    reads++;if(gated)await new Promise<void>(r=>release=r);return png
  }}}),b=>b,()=>{events++})
  await images.read('A','jasper',()=>true)
  images.revoke('A',false)
  await images.read('A','jasper',()=>true)
  assert.equal(reads,2);assert.equal(events,0)
  gated=true
  const pending=images.read('A','other',()=>true)
  images.revoke('A',false);release()
  await assert.rejects(pending)
  assert.equal(events,0)
})
