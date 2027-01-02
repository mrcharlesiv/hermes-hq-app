import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { transformSync } from 'esbuild'
import * as gateways from '../src/shared/gateways'

// Exercise the actual owner-side dispatch after a cold-window roster wait,
// without instantiating the rest of the sidebar and the Electron store.
for (const change of ['session','account','offline']) test('deferred readAll checks each '+change+' at execution', () => {
  const file = readFileSync('src/components/Sidebar.tsx','utf8')
  const body = file.match(/export function runBotCommand\([\s\S]*?\n\}/)![0]
  const {code} = transformSync(body,{loader:'ts',format:'cjs'})
  const marked: string[] = []
  const state = {status:change==='offline'?'offline':'online', host:{pluginAccountScope:change==='account'?'new':'old'},
    bots:[{id:'a',session:'one'},{id:'b',session:change==='session'?'three':'two'}]}
  const scope = {...gateways, get:()=>state, markSeen:(id:string)=>marked.push(id), isOpenClaw:()=>false}
  const mod = {exports:{} as { runBotCommand: (bot:unknown, command:unknown)=>void }}
  new Function('module', ...Object.keys(scope), code)(mod,...Object.values(scope))
  mod.exports.runBotCommand(state.bots[0],{kind:'readAll',profiles:['a','b'],rows:['r1','r2'],members:[
    {profile:'a',account:'old',session:'one'},{profile:'b',account:'old',session:'two'}]})
  assert.deepEqual(marked,change==='session'?['a']:[])
})
