import {test} from 'node:test'
import assert from 'node:assert/strict'
import {BrowserLogins,loginMatches,loginProgram} from '../electron/browserLogin'
import {fill,inspect,verify} from '../vendor/hermes/vault-login.generated'
import type { GatewayClient } from '../vendor/hermes/node/gateway-client'

const origin='https://studio.test',nonce='0123456789abcdef'
const item={kind:'login',origin,id:'studio',label:'Demo',backend:'fictional'}
function program(code:string,fields:unknown){
  return '(() => { try { return ('+code.replaceAll('@ORIGIN@',origin).replaceAll('@NONCE@',nonce).replace('@FIELDS@',()=>JSON.stringify(fields))+'); } catch (_) { return { __proto__: null, hermes_vault_eval_failed: true }; } })()'
}
test('the chooser honors exact origins and explicitly associated sites only',()=>{
  assert.ok(loginMatches(item,origin))
  assert.ok(loginMatches({...item,origin:'https://other.test',allowed_origins:[origin]},origin))
  for(const other of ['http://studio.test','https://sub.studio.test','https://studio.test:4000','https://studio.test.invalid'])
    assert.ok(!loginMatches(item,other))
  assert.ok(!loginMatches({...item,kind:'payment'},origin))
})
test('only pinned login programs run and only typed JSON can populate their slots',()=>{
  const sample=[{token:'current-password',index:2,value:'demo "$& ) ( \n @FIELDS@'}]
  const valid=program(fill,sample)
  assert.ok(loginProgram(valid,'fill',nonce,origin))
  assert.ok(loginProgram(program(verify,sample),'verify',nonce,origin))
  assert.equal(loginProgram(valid,'verify',nonce,origin),undefined)
  for(const invalid of [valid+'1',valid.replace('use strict','anything'),valid.replace(nonce,'f'.repeat(16)),valid.replace(origin,origin+'.test'),
    program(fill,[...sample,...sample]),program(fill,[{index:1,token:'cc-number',value:'fictional'}]),program(fill,null)])
    assert.equal(loginProgram(invalid,'fill',nonce,origin),undefined)
})
test('login inspection accepts both v1.1.3 and legacy v1.1.1 inspect templates and rejects tampered scripts',async()=>{
  const inspectV111=inspect
    .replace('    const labelTexts = [\n      ...labels,\n      element.getAttribute("aria-label") || "",\n      ariaText,\n      element.getAttribute("placeholder") || "",\n      element.getAttribute("title") || "",\n    ];\n','')
    .replace('      label: labelTexts.join(" "),','      label: [\n        ...labels,\n        element.getAttribute("aria-label") || "",\n        ariaText,\n        element.getAttribute("placeholder") || "",\n        element.getAttribute("title") || "",\n      ].join(" "),')
    .replace('      // Each attribute on its own: the last word of one must not qualify the first word of the next.\n      texts: [element.name, element.id, ...labelTexts].filter((t) => typeof t === "string" && t),\n','')
  assert.notEqual(inspectV111,inspect)
  for(const [template,expectOk] of [[inspect,true],[inspectV111,true],[inspect+'/*tampered*/',false]] as const){
    const manager=new BrowserLogins()
    const ran:string[]=[]
    const client={request:async(method:string,q:Record<string,string>)=>{
      if(method==='vault.list')return {items:[item]}
      let hrefReply:Record<string,unknown>={}
      await manager.handle('jasper',{method:'preview.act',id:'1',params:{action:'vault',vault:{target:q.target,operation:'evaluate',expression:'window.location.href'}},
        respond:r=>{hrefReply=r},fail:()=>assert.fail()})
      assert.equal(JSON.parse(String(hrefReply.value)).success,true)
      let inspectReply:Record<string,unknown>={}
      const expr=template.replaceAll('@NONCE@',nonce)
      await manager.handle('jasper',{method:'preview.act',id:'2',params:{action:'vault',vault:{target:q.target,operation:'evaluate',expression:expr}},
        respond:r=>{inspectReply=r},fail:()=>assert.fail()})
      assert.equal(JSON.parse(String(inspectReply.value)).success,expectOk)
      return {success:true,origin,filled_fields:1}
    }} as unknown as GatewayClient
    await manager.fill(client,{valid:()=>true,profile:'jasper',execute:async code=>{ran.push(code);return '[]'}},origin,item.id)
    assert.equal(ran.length,expectOk?1:0)
  }
})
test('revoking the document before verification blocks late requests and drops backend diagnostics',async()=>{
  const manager=new BrowserLogins()
  const calls:string[]=[]
  const client={request:async(method:string,q:Record<string,string>)=>{
    if(method==='vault.list')return {items:[item]}
    manager.revoke()
    await manager.handle('jasper',{method:'preview.act',id:'1',params:{action:'vault',vault:{target:q.target,operation:'evaluate',expression:'window.location.href'}},
      respond:reply=>{assert.equal(JSON.parse(String(reply.value)).success,false)},fail:()=>assert.fail()})
    throw Error('fixture-only')
  }} as unknown as GatewayClient
  await assert.rejects(manager.fill(client,{valid:()=>true,profile:'jasper',execute:async code=>calls.push(code)},origin,item.id),/page changed/)
  assert.deepEqual(calls,[])
})
