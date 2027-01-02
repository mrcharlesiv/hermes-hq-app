import test from 'node:test'
import assert from 'node:assert/strict'
import {sessionPage} from '../src/sessionPage'
test('an empty-only page continues to content and retains empty rows for local draft exceptions',async()=>{
 const root=globalThis as unknown as {window?:unknown},prior=root.window
 const calls:string[]=[]
 root.window={hq:{call:async(_method:string,q:{cursor?:string})=>{
  calls.push(q.cursor||'first')
  return q.cursor?{sessions:[{id:'populated',message_count:2}],next_cursor:null}:
   {sessions:[{id:'abandoned',source:'gui',message_count:0}],next_cursor:'next'}
 }}}
 try{
  const page=await sessionPage({profile:'jasper'})
  assert.deepEqual(calls,['first','next'])
  assert.deepEqual(page.sessions.map(row=>row.id),['populated','abandoned'])
  assert.equal(page.next_cursor,null)
 }finally{if(prior===undefined)delete root.window;else root.window=prior}
})
