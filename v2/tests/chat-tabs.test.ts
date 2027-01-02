import test from 'node:test'
import {strict as assert} from 'node:assert'
import {selectTabs,tabOrder,rememberTabs,dismissTab,visitTab,tabUnread,type ChatTab} from '../src/shared/chatTabs'
import {ChatTabBooks,chatTabStorageKey,savedChatTabOrder,readChatTabOrder,noteChatTabReply,chatTabReply} from '../src/chatTabState'
const row=(id:string,at:number,fields:Partial<ChatTab>={}):ChatTab=>({id,title:id,at,count:1,needs:false,working:false,unread:false,pinned:false,...fields})
const ids=(rows:ChatTab[])=>rows.map(r=>r.id)
test('nine idle chats do not fill the row; explicit opens and attention do',()=>{
 const state=tabOrder(),idle=Array.from({length:9},(_,i)=>row('idle'+i,i))
 assert.deepEqual(selectTabs(idle,undefined,state).tabs,[])
 const rows=[...idle,row('selected',1),row('wait',5,{needs:true}),row('work',3,{working:true}),row('unread',2,{unread:true}),row('pin',4,{pinned:true})]
 const first=selectTabs(rows,'selected',state)
 assert.deepEqual(ids(first.tabs),['selected','wait','work','unread','pin'])
 rememberTabs(state,first)
 const next=selectTabs(rows.map(r=>({...r,working:false,unread:false})),'pin',state)
 assert.deepEqual(ids(next.tabs),['selected','wait','work','unread','pin'],'finished and read tabs stay; positions do not reorder')
})
test('a close suppresses an old unread flag, pin and title changes, including after restart',()=>{
 const state=tabOrder(),chat=row('same-id',10,{unread:true,pinned:true})
 dismissTab(state,chat.id,chat)
 assert.deepEqual(selectTabs([chat],undefined,state).tabs,[])
 assert.deepEqual(selectTabs([{...chat,title:'Renamed',at:20}],undefined,state).tabs,[])
 const data=new Map<string,string>(),storage={getItem:(key:string)=>data.get(key)??null,setItem:(key:string,value:string)=>{data.set(key,value)}}
 const book=new ChatTabBooks(storage);book.save('owner',state)
 const restored=new ChatTabBooks(storage).book('owner')
 assert.deepEqual(selectTabs([chat],undefined,restored).tabs,[])
 assert.equal(selectTabs([{...chat,count:2,at:21}],undefined,restored).tabs.length,1)
 visitTab(restored,chat.id,30)
 assert.equal(selectTabs([{...chat,unread:false,pinned:false}],undefined,restored).tabs.length,1)
})
test('unknown counts do not confuse title timestamps with reply events, including replies during work',()=>{
 const state=tabOrder(),scope='reply-owner',chat=row('unknown',10,{count:undefined,unread:true,working:true,reply:0})
 dismissTab(state,chat.id,chat)
 const renamed={...chat,title:'Renamed only',at:100}
 assert.equal(selectTabs([renamed],undefined,state).tabs.length,0)
 noteChatTabReply(scope,chat.id)
 assert.equal(chatTabReply('another-owner',chat.id),0)
 assert.equal(selectTabs([{...renamed,reply:chatTabReply(scope,chat.id)}],undefined,state).tabs.length,1)
})
test('closing working or waiting chats does not immediately reopen them; a new work/request transition does',()=>{
 for(const field of ['working','needs'] as const){
  const state=tabOrder(),chat=row(field,1,{[field]:true})
  dismissTab(state,chat.id,chat)
  assert.deepEqual(selectTabs([chat],undefined,state).tabs,[])
  const idle={...chat,working:false,needs:false}
  rememberTabs(state,selectTabs([idle],undefined,state))
  assert.equal(selectTabs([chat],undefined,state).tabs.length,1)
 }
 const state=tabOrder(),wait=row('wait',1,{needs:true,attention:'request-1'})
 dismissTab(state,wait.id,wait)
 assert.equal(selectTabs([{...wait,attention:'request-2'}],undefined,state).tabs.length,1)
})
test('capacity retires the idle LRU, protects current/work/pins, preserves positions and never refills an empty slot',()=>{
 const state=tabOrder(),rows=Array.from({length:8},(_,i)=>row('open'+i,i+1))
 for(let i=0;i<7;i++)visitTab(state,rows[i].id,i+1)
 rememberTabs(state,selectTabs(rows,'open6',state))
 visitTab(state,'open7',100)
 const selected=selectTabs(rows,'open7',state)
 assert.equal(selected.tabs.length,7)
 assert.ok(!ids(selected.tabs).includes('open0'))
 rememberTabs(state,selected)
 assert.ok(state.closed.has('open0'))
 const pin={...rows[1],pinned:true},work={...rows[2],working:true}
 assert.ok(ids(selectTabs([pin,work,...rows.filter(r=>!['open1','open2'].includes(r.id))],'open7',state).tabs).includes('open1'))
 dismissTab(state,'open7',rows[7]);assert.equal(selectTabs(rows,undefined,state).tabs.length,6)
})
test('a fresh cleared unread overrides stale local badges; WIP books migrate automatic entries',()=>{
 assert.equal(tabUnread(false,true,true,true),false)
 assert.equal(tabUnread(undefined,undefined,true),true)
 assert.equal(tabUnread(true,undefined,false),true)
 const migrated=readChatTabOrder({opened:['automatic','explicit'],used:[['explicit',1]],order:['automatic','explicit'],initialized:true})
 assert.deepEqual([...migrated.kept],['explicit'])
 const state=tabOrder();for(let i=0;i<300;i++)visitTab(state,'chat-'+i,i)
 visitTab(state,'chat-0',999)
 const saved=readChatTabOrder(savedChatTabOrder(state))
 assert.equal(saved.kept.has('chat-0'),true,'a renewed visit survives bounded persistence')
})
test('a list read before the latest reply cannot clear its unread mark, a later one can',()=>{
 // Replied at 2000. The list that says read began at 1000, then at 3000.
 assert.equal(tabUnread(false,true,true,undefined,{reply:2000,began:1000}),true)
 assert.equal(tabUnread(false,undefined,true,undefined,{reply:2000,began:1000}),true)
 assert.equal(tabUnread(false,true,true,undefined,{reply:2000,began:3000}),false)
 // Without a mark on this Mac an older list still means read.
 assert.equal(tabUnread(false,false,false,true,{reply:2000,began:1000}),false)
 // No reply seen since launch: read on another device clears the saved mark.
 assert.equal(tabUnread(false,true,true,undefined,{reply:0,began:1000}),false)
})
test('books are scoped to gateway/account/Bot, bounded, and contain no message text or draft contents',()=>{
 const data=new Map<string,string>(),storage={getItem:(key:string)=>data.get(key)??null,setItem:(key:string,value:string)=>{data.set(key,value)}}
 const books=new ChatTabBooks(storage),scopes=['gateway-a/account-a/bot','gateway-b/account-a/bot','gateway-a/account-b/bot','gateway-a/account-a/other']
 const left=books.book(scopes[0]);visitTab(left,'shared-id',1);dismissTab(left,'shared-id',row('shared-id',1,{title:'DO NOT STORE TITLE',detail:'DO NOT STORE PREVIEW'}));books.save(scopes[0],left)
 for(const scope of scopes.slice(1))assert.equal(books.book(scope).closed.size,0)
 assert.ok(new ChatTabBooks(storage).book(scopes[0]).closed.has('shared-id'))
 assert.ok(!data.get(chatTabStorageKey)!.includes('DO NOT STORE'))
 for(let i=0;i<300;i++)visitTab(left,'bounded'+i,i)
 books.save(scopes[0],left)
 assert.ok(savedChatTabOrder(left).opened.length<=256)
 for(let i=0;i<40;i++)books.save('owner'+i,tabOrder())
 assert.ok(JSON.parse(data.get(chatTabStorageKey)!).scopes.length<=32)
 const broken=new ChatTabBooks({getItem:()=>'{broken',setItem:()=>{throw Error('quota')}})
 assert.equal(broken.book('owner').kept.size,0)
 assert.equal(broken.save('owner',tabOrder()),false)
})
test('tabs shown on their own are retired only by the seven-tab limit, least recently used idle first',()=>{
 const state=tabOrder(),first=Array.from({length:7},(_,i)=>row('auto'+i,i+1,{unread:true}))
 rememberTabs(state,selectTabs(first,undefined,state))
 const read=first.map(r=>({...r,unread:false}))
 const next=selectTabs([...read,row('new',100,{working:true})],undefined,state)
 assert.deepEqual(ids(next.tabs).toSorted(),['auto1','auto2','auto3','auto4','auto5','auto6','new'])
 rememberTabs(state,next)
 assert.ok(state.closed.has('auto0'))
 assert.equal(selectTabs(read,undefined,state).tabs.length,6,'a free slot is not refilled by the retired tab')
})
