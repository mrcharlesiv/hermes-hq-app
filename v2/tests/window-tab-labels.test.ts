import test from 'node:test'
import assert from 'node:assert/strict'
import {relabelSessionTabs,readWindowTabs,rememberWindowTab,type WindowTab} from '../src/shared/windowTabs'
import {sessionName} from '../src/shared/sessionPresentation'
import {noteSessionTitle,sessionTitleHint,noteListedSessionTitle} from '../src/shared/sessionTitles'
test('list names replace several restored placeholders without moving or touching another gateway',()=>{
 const tabs:WindowTab[]=[{profile:'jasper',sid:'same',gateway:'one',title:'New chat',used:1,pinned:true},{profile:'jasper',sid:'other',gateway:'one',title:'Untitled chat',used:2},{profile:'jasper',sid:'same',gateway:'two',title:'Other gateway',used:3}]
 const next=relabelSessionTabs(tabs,'jasper','one',[{id:'same',root_title:'Paper root'},{id:'other',title:'New chat',preview:'**Linen** review'}])
 assert.deepEqual(next.map(t=>t.title),['Paper root','Linen review','Other gateway'])
 assert.deepEqual(next.map(({title,...rest})=>rest),tabs.map(({title,...rest})=>rest))
 assert.equal(next[2],tabs[2])
 assert.equal(relabelSessionTabs(next,'jasper','one',[{id:'same',title:''}])[0].title,'Paper root')
})
test('placeholders never replace real names or survive as saved side titles',()=>{
 assert.equal(readWindowTabs([{profile:'jasper',sid:'one',title:'New chat'}])[0].title,undefined)
 assert.equal(rememberWindowTab([{profile:'jasper',sid:'one',title:'Real title'}],{profile:'jasper',sid:'one',title:'Untitled chat'})[0].title,'Real title')
 assert.equal(sessionName({title:'New chat',root_title:'Stored root'}),'Stored root')
 assert.equal(sessionName({title:'Untitled chat',preview:'**Paper** samples'}),'Paper samples')
})
test('existing list reads share meaningful names without erasing events or issuing repeated label changes',()=>{
 const scope='list-owner'
 assert.equal(noteListedSessionTitle(scope,'one',{title:'New chat',root_title:'Paper root'}),true)
 assert.equal(sessionTitleHint(scope,'one'),'Paper root')
 assert.equal(noteListedSessionTitle(scope,'one',{title:'',root_title:'Paper root'}),false)
 assert.equal(noteListedSessionTitle(scope,'one',{title:''}),false)
 noteSessionTitle(scope,'one','Fresh event title')
 noteListedSessionTitle(scope,'one',{title:'An older list title'})
 assert.equal(sessionTitleHint(scope,'one'),'Fresh event title')
})
test('a manually saved name wins over generated titles, sparse lists and another account',()=>{
 const scope='manual-gateway/account/bot'
 noteSessionTitle(scope,'one','Chosen by the user',true)
 noteSessionTitle(scope,'one','Automatically generated')
 noteSessionTitle(scope,'one','')
 assert.equal(sessionTitleHint(scope,'one'),'Chosen by the user')
 assert.equal(sessionTitleHint('other-account','one'),undefined)
 const tabs=[{profile:'jasper',sid:'one',title:'New chat'}]
 assert.equal(relabelSessionTabs(tabs,'jasper',undefined,[{id:'one',title:'Server title'}],id=>sessionTitleHint(scope,id))[0].title,'Chosen by the user')
})
