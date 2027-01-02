import test from 'node:test'
import assert from 'node:assert/strict'
import {shortcuts,underBot,placement,placements,type SidebarChat} from '../src/shared/chatPlacement'
import {projectKey,treeChats} from '../src/shared/projectChats'
const chat=(sid:string,time:number,opts:Partial<SidebarChat>={}):SidebarChat=>({sid,name:sid,time,attention:false,running:false,unread:false,pinned:false,...opts})
test('saved chats come first, then every pinned chat, then what the setting adds',()=>{
 const rows=[chat('a',1,{attention:true}),chat('b',3,{running:true}),chat('c',4,{unread:true}),chat('d',2,{pinned:true})]
 const ids=(mode:string,saved:string[]=[])=>underBot(rows,mode,saved).shown.map(r=>r.sid)
 assert.equal(placement('recent:999'),'pinned')
 assert.equal(placement('recent:2'),'recent:2')
 assert.deepEqual(shortcuts([{profile:'x',id:'c'},false,{profile:'x',id:'c'},{profile:'y',id:'c'}]),[{profile:'x',id:'c'},{profile:'y',id:'c'}])
 assert.deepEqual(ids('pinned',['c','c','missing']),['c','d'])
 assert.deepEqual(ids('active'),['d','a','b','c'])
 assert.deepEqual(ids('pinned',['a']),['a','d'])
 assert.deepEqual(ids('recent:1'),['d','c'])
 assert.deepEqual(ids('recent:1',['c']),['c','d','b'])
})
test('a pinned chat is listed for every stored choice, with no limit',()=>{
 const rows=Array.from({length:7},(_,i)=>chat('s'+i,i,{pinned:true}))
 for(const mode of ['off','pinned','active','recent:1','recent:5','',undefined as unknown as string])
  assert.deepEqual({mode,...underBot(rows,mode,[]),shown:underBot(rows,mode,[]).shown.length},{mode,shown:7,more:0})
})
test('Off and Pinned only are one choice',()=>{
 assert.equal(placement('off'),'pinned')
 assert.deepEqual(placements.map(([,label])=>label),['Pinned only','Active chats','Pinned + 1 recent','Pinned + 2 recent','Pinned + 3 recent','Pinned + 5 recent'])
})
test('HQ projects share only exact roots and deduplicate tree, shelf and preview references',()=>{
 const project={id:'1',slug:'book',name:'Book',created_at:1}
 assert.equal(projectKey({...project,primary_path:'/studio/book///'},'j'),'/studio/book')
 assert.equal(projectKey({...project,primary_path:'/'},'k'),'/')
 assert.notEqual(projectKey(project,'j'),projectKey(project,'k'))
 assert.deepEqual(treeChats({id:'test',label:'Sample',previewSessions:[{id:'a'}],shelfSessions:[{id:'a'},{id:'b'}]}),[{id:'a'},{id:'b'}])
})
