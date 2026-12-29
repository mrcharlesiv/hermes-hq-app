import test from 'node:test'
import assert from 'node:assert/strict'
import {sessionName,showSession} from '../src/shared/sessionPresentation'
import {noteSessionTitle,sessionTitleHint} from '../src/shared/sessionTitles'
test('title-only hints survive delayed directory reads and stay within owner and Bot scope',()=>{
 const a='gateway-a/account-a/bot',b='gateway-b/account-a/bot',c='gateway-a/account-b/bot',d='gateway-a/account-a/other'
 noteSessionTitle(a,'same-id','Generated title')
 assert.equal(sessionName({title:'Old'},sessionTitleHint(a,'same-id')),'Generated title')
 for(const scope of [b,c,d])assert.equal(sessionTitleHint(scope,'same-id'),undefined)
 noteSessionTitle(a,'same-id','Later real title')
 assert.equal(sessionTitleHint(a,'same-id'),'Later real title')
})
test('names use root titles and clean previews and a later real title replaces the fallback',()=>{
 assert.equal(sessionName({root_title:'Studio notes'}),'Studio notes')
 assert.equal(sessionName({preview:'**Compare** the paper samples'}),'Compare the paper samples')
 assert.equal(sessionName({}),'Untitled chat')
 assert.equal(sessionName({title:'Paper stock',root_title:'Old',preview:'Preview'},'New chat'),'Paper stock')
 assert.equal(sessionName({title:'Paper stock'},''),'Paper stock')
 assert.equal(sessionName({title:'Generated name',preview:'Earlier fallback'}),'Generated name')
})
test('known empty sessions hide, unknown counts remain, and every protected empty chat remains',()=>{
 assert.equal(showSession({message_count:0}),false)
 for(const row of [{},{message_count:null},{message_count:1}])assert.equal(showSession(row),true)
 for(const keep of [{selected:true},{draft:true},{waiting:true},{working:true},{pinned:true}])assert.equal(showSession({message_count:0},undefined,keep),true)
 for(const local of [{draft:'Unsent'},{draftTitle:'Named draft'},{files:[{}]},{queued:[{}]},{running:true},{submitting:true},{prompts:[{}]},{rows:[{}]}])
  assert.equal(showSession({message_count:0},local as never),true)
 for(const row of [{running:true},{pinned:true}])assert.equal(showSession({message_count:0,...row}),true)
 assert.equal(showSession({message_count:1}),true,'first message makes it eligible immediately')
})
