import test from 'node:test'
import assert from 'node:assert/strict'
import {tabOrder,selectTabs,rememberTabs,visitTab,dismissTab,type ChatTab} from '../src/shared/chatTabs'
import {readChatTabOrder,savedChatTabOrder} from '../src/chatTabState'
const row=(id:string,fields:Partial<ChatTab>={}):ChatTab=>({id,title:id,working:false,needs:false,unread:false,pinned:false,at:1,...fields})
test('a tab that appeared on its own stays after another device clears unread, until it is closed',()=>{
 const state=tabOrder(),unread=row('automatic',{unread:true})
 rememberTabs(state,selectTabs([unread],undefined,state))
 assert.equal(state.kept.has('automatic'),true)
 const read={...unread,unread:false}
 assert.equal(selectTabs([read],undefined,state).tabs[0].id,'automatic')
 assert.equal(selectTabs([read],undefined,readChatTabOrder(savedChatTabOrder(state))).tabs[0].id,'automatic','also after a restart')
 dismissTab(state,unread.id,unread)
 assert.deepEqual(selectTabs([unread],undefined,state).tabs,[],'an unchanged unread flag does not bring it back')
 visitTab(state,'opened',2)
 const opened=row('opened',{unread:true})
 rememberTabs(state,selectTabs([opened],undefined,state))
 assert.equal(selectTabs([{...opened,unread:false}],undefined,state).tabs[0].id,'opened')
})
test('the hard cap ranks current, needs me, work, unread, pins, then recency',()=>{
 const state=tabOrder();visitTab(state,'recent',1000)
 const rows=[row('recent',{at:1000}),row('pin',{pinned:true,at:100}),row('unread',{unread:true,at:90}),row('working',{working:true}),row('needs',{needs:true}),row('current'),row('pin-two',{pinned:true,at:50}),row('unread-two',{unread:true,at:20})]
 const selected=selectTabs(rows,'current',state)
 assert.deepEqual(selected.tabs.map(r=>r.id),['current','needs','working','unread','unread-two','pin','pin-two'])
 assert.equal(selected.tabs.length,7)
})
test('All reports hidden needs or unread, including a deliberately closed unread chip',()=>{
 const state=tabOrder(),rows=Array.from({length:9},(_,i)=>row('unread-'+i,{unread:true,at:i}))
 assert.equal((selectTabs(rows,undefined,state) as {overflow?:string}).overflow,'unread')
 const needs=rows.map(r=>({...r,needs:true}))
 assert.equal((selectTabs(needs,undefined,state) as {overflow?:string}).overflow,'needs')
 const read=rows.map(r=>({...r,unread:false}))
 assert.equal((selectTabs(read,undefined,state) as {overflow?:string}).overflow,undefined)
 const closed=row('closed',{unread:true});dismissTab(state,closed.id,closed)
 assert.equal(selectTabs([closed],undefined,state).tabs.length,0)
 assert.equal((selectTabs([closed],undefined,state) as {overflow?:string}).overflow,'unread')
})
