import assert from 'node:assert/strict'
import { test } from 'node:test'
import { allGatewayGroups, initialAllGatewayList } from '../src/shared/allGatewayList'
import { DirectoryReader } from '../electron/gatewayDirectory'
import type { GatewayClient } from '../vendor/hermes/node/gateway-client'
import { safePresence, type BrowseSection } from '../src/shared/gateways'

const source: BrowseSection = {id:'studio',name:'Studio',row:'source',state:'online',bots:[
  {profile:'jasper',name:'Jasper',row:'b1',unread:0,working:false,section:'Work',lastActive:10,order:0},
  {profile:'tulip',name:'Tulip',row:'b2',unread:0,working:false,section:'Home',lastActive:30,order:1},
  {profile:'atlas',name:'Atlas',row:'b3',unread:0,working:false,section:'Work',lastActive:20,order:2},
]}
test('sorting and grouping are inside the source, retain offers and never mutate its roster',()=>{
  const original=JSON.stringify(source)
  const manual={sort:'manual' as const,flat:false}
  assert.deepEqual(allGatewayGroups(source,manual).map(g=>[g.name,g.bots.map(b=>b.row)]),[['Work',['b1','b3']],['Home',['b2']]])
  assert.deepEqual(allGatewayGroups(source,{sort:'recent',flat:true}).flatMap(g=>g.bots.map(b=>b.profile)),['tulip','atlas','jasper'])
  assert.equal(JSON.stringify(source),original)
  assert.deepEqual(allGatewayGroups({...source,state:'offline'},{sort:'recent',flat:true}),[])
})
test('Sections keep user sections in saved order and put Unassigned last in every gateway',()=>{
  const make=(id:string): BrowseSection=>({...source,id,sections:['Unassigned','Home','Work'],bots:[
    {...source.bots[0],section:'Unassigned',lastActive:50},
    {...source.bots[1],section:'Home',lastActive:30},
    {...source.bots[2],section:'Work',lastActive:10},
    {...source.bots[0],row:'b4',profile:'wren',section:'Work',lastActive:40,order:3},
  ]})
  const first=make('studio'),other=make('workshop'),unchanged=JSON.stringify(other)
  for(const sort of ['recent','manual'] as const){
    const groups=allGatewayGroups(first,{sort,flat:false})
    assert.deepEqual(groups.map(g=>g.name),['Home','Work','Unassigned'])
    assert.deepEqual(groups[1].bots.map(b=>b.row),sort==='recent'?['b4','b3']:['b3','b4'])
    assert.deepEqual(allGatewayGroups(other,{sort,flat:false}).map(g=>g.name),['Home','Work','Unassigned'])
    assert.equal(JSON.stringify(other),unchanged)
  }
  assert.deepEqual(allGatewayGroups(first,{sort:'recent',flat:true})[0].bots.map(b=>b.row),['b1','b4','b2','b3'])
  assert.deepEqual(allGatewayGroups(first,{sort:'manual',flat:true})[0].bots.map(b=>b.row),['b1','b2','b3','b4'])
  assert.deepEqual(allGatewayGroups({...first,state:'offline'},{sort:'recent',flat:false}),[])
  const empty=allGatewayGroups({...first,sections:['Unassigned','Empty','Work','Home']},{sort:'recent',flat:false},undefined,true)
  assert.deepEqual(empty.map(g=>g.name),['Empty','Work','Home','Unassigned'])
})

test('pins remain first and identical profile/name on another source is independent',()=>{
  const pinned={...source,bots:source.bots.map(b=>({...b,pinned:b.profile==='jasper'}))}
  assert.equal(allGatewayGroups(pinned,{sort:'recent',flat:true})[0].bots[0].profile,'jasper')
  assert.deepEqual(allGatewayGroups(pinned,{sort:'recent',flat:false})[0].bots.map(b=>b.profile),['jasper'])
  const twoPins={...source,bots:source.bots.map(b=>({...b,pinned:b.profile!=='atlas'}))}
  assert.deepEqual(allGatewayGroups(twoPins,{sort:'recent',flat:true})[0].bots.slice(0,2).map(b=>b.profile),['jasper','tulip'])
  const other={...source,id:'other',bots:source.bots.map(b=>({...b,row:'other-'+b.row,lastActive:100-b.lastActive!}))}
  assert.deepEqual(allGatewayGroups(other,{sort:'recent',flat:true})[0].bots.map(b=>b.row),['other-b1','other-b3','other-b2'])
  assert.equal(source.bots[0].row,'b1')
})
test('initial preferences copy values once, validate persisted values and do not share the single view object',()=>{
  const single={botSort:'manual' as const,rowOrder:['jasper'],flatBots:false}
  const value=initialAllGatewayList(single)
  value.flat=true
  assert.equal(single.flatBots,false)
  const rest={kind:'all',activity:'all',visibility:'all',hidden:true}
  assert.deepEqual(initialAllGatewayList(single,{sort:'recent',flat:true}),{...rest,sort:'recent',flat:true})
  assert.deepEqual(initialAllGatewayList(single,{sort:'forged',flat:'false',kind:'x',activity:1,visibility:'some',hidden:'no'}),{...rest,sort:'manual',flat:false})
  // Bots in sidebar and Show hidden Bots are copied once; the saved copy then wins.
  const chosen={...single,botVisibility:'pins' as const,showHiddenBots:false}
  assert.deepEqual(initialAllGatewayList(chosen),{...rest,sort:'manual',flat:false,visibility:'pins',hidden:false})
  const saved={sort:'recent',flat:true,kind:'groups',activity:'older',visibility:'none',hidden:true}
  // Show and Activity never outlive the window, as in the single view.
  assert.deepEqual(initialAllGatewayList(chosen,saved),{...saved,kind:'all',activity:'all'})
})
test('directory list metadata is bounded presentation only; offline strips it with all bots',()=>{
  const clean=safePresence({state:'online',bots:[{...source.bots[0],section:'x'.repeat(300),lastActive:Infinity,order:-1,pinned:true,host:'private'} as never]},true)
  assert.equal(clean.bots[0].section?.length,160)
  assert.equal(clean.bots[0].lastActive,undefined)
  assert.equal(clean.bots[0].order,undefined)
  assert.equal(clean.bots[0].pinned,true)
  assert.equal('host' in clean.bots[0],false)
  assert.deepEqual(safePresence({...source,state:'offline'},true),{state:'offline',bots:[]})
})
test('closed-window roster reads carry the same bounded list fields without new reads',async()=>{
  let requests=0
  const reader=new DirectoryReader(()=>({start(){},drain(){},kill(){},async request(){
    requests++
    return {profiles:[{name:'jasper',canonical_session:{id:'jasper-main',last_active:123},
      ui_meta:{'hermes-bots':{sectionName:'Workshop',pinned:true}}}]}
  }}) as unknown as GatewayClient)
  try{
    const roster=await reader.read(true)
    assert.equal(requests,1)
    assert.equal(roster.bots[0].section,'Workshop')
    assert.equal(roster.bots[0].pinned,true)
    assert.equal(roster.bots[0].order,0)
    assert.ok(roster.bots[0].lastActive!>0)
  }finally{reader.close()}
})
