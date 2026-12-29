import test from 'node:test'
import assert from 'node:assert/strict'
import {relabelSessionTabs,type WindowTab} from '../src/shared/windowTabs'
test('the empty local gateway ID is an owner, not an unqualified local tab',()=>{
 const tabs:WindowTab[]=[{gateway:'',profile:'jasper',sid:'same',title:'Local paper',used:1,pinned:true},{gateway:'studio',profile:'jasper',sid:'same',title:'Remote linen',used:2}]
 const next=relabelSessionTabs(tabs,'jasper','studio',[{id:'same',title:'Remote generated'}])
 assert.equal(next[0],tabs[0]);assert.equal(next[0].title,'Local paper');assert.equal(next[1].title,'Remote generated')
 const local=relabelSessionTabs(next,'jasper','',[{id:'same',title:'Local generated'}])
 assert.equal(local[0].title,'Local generated');assert.equal(local[1],next[1])
 assert.deepEqual(local.map(({title,...rest})=>rest),tabs.map(({title,...rest})=>rest))
})
