import { randomUUID,createHash } from 'node:crypto'
import { inspect, fill, verify, remove } from '../vendor/hermes/vault-login.generated'
import type { VaultItem,VaultPreviewFillResult } from '../vendor/hermes/gateway-contract.generated'
import type { ServerRequest } from '../vendor/hermes/json-rpc-channel'
import type {GatewayClient} from '../vendor/hermes/node/gateway-client'
import { record } from '../src/shared/identity'

type Binding={
  profile:string
  valid:()=>boolean
  execute:(code:string)=>Promise<unknown>
}
// Prior reviewed Hermes v1.1.0/v1.1.1 inspection template (064c0c9d) so older gateways
// keep working alongside v1.1.3 without ever evaluating unreviewed source.
const inspectV111 = "(() => {\n  const nonce = \"@NONCE@\";\n  // Shadow-piercing collect: many logins (Home Assistant, custom-element SPAs) render their\n  // form inside a shadow root, where document.querySelectorAll never sees it. Walk every\n  // element (shadow hosts can be anything, not just inputs) and recurse into open shadow roots.\n  // Forms are collected in the same walk: document.forms misses a <form> inside a shadow root, which\n  // would leave its controls ungrouped (formIndex null) and merge split OTP boxes across forms.\n  const elements = [];\n  const forms = [];\n  (function walk(root) {\n    for (const e of root.querySelectorAll(\"*\")) {\n      if (e.tagName === \"INPUT\" || e.tagName === \"SELECT\") elements.push(e);\n      else if (e.tagName === \"FORM\") forms.push(e);\n      if (e.shadowRoot) walk(e.shadowRoot);\n    }\n  })(document);\n  elements.forEach((element, index) => element.setAttribute(\"data-hermes-vault-slot-\" + nonce, String(index)));\n  const out = elements.flatMap((element, index) => {\n    if (element.disabled || element.readOnly) return [];\n    if ([\"hidden\", \"submit\", \"button\", \"reset\", \"file\", \"image\", \"checkbox\", \"radio\"].includes(element.type)) return [];\n    const style = getComputedStyle(element);\n    if (style.display === \"none\" || style.visibility === \"hidden\" || element.getClientRects().length === 0) return [];\n    const labels = element.labels ? Array.from(element.labels, (l) => l.textContent || \"\") : [];\n    const ariaText = (element.getAttribute(\"aria-labelledby\") || \"\")\n      .split(/\\s+/).filter(Boolean)\n      .map((id) => { const r = element.getRootNode(); const n = (r.getElementById ? r.getElementById(id) : null) || document.getElementById(id); return n ? (n.textContent || \"\") : \"\"; })\n      .join(\" \");\n    const resolvedFormIndex = element.form ? forms.indexOf(element.form) : -1;\n    return [{\n      // The attribute, not the property: Chromium reports \"\" for a token list it rejects\n      // (\"off one-time-code\"), which would hide the token the exclusions look for.\n      autocomplete: element.getAttribute(\"autocomplete\") || \"\",\n      formIndex: resolvedFormIndex >= 0 ? resolvedFormIndex : null,\n      index,\n      maxLength: element.maxLength > 0 ? element.maxLength : null,\n      label: [\n        ...labels,\n        element.getAttribute(\"aria-label\") || \"\",\n        ariaText,\n        element.getAttribute(\"placeholder\") || \"\",\n        element.getAttribute(\"title\") || \"\",\n      ].join(\" \"),\n      name: [element.name, element.id].join(\" \"),\n      type: element.tagName === \"SELECT\" ? \"select\" : (element.type || \"\"),\n    }];\n  });\n  return JSON.stringify(out);\n})()"
const inspectTemplates = [inspect, inspectV111]

const stale='The page changed. Choose the login again.'
const unavailable='Couldn’t fill this login. Check the site and unlock the source in Vault.'
const bracket=(code:string)=>'(() => { try { return ('+code+'); } catch (_) { return { __proto__: null, hermes_vault_eval_failed: true }; } })()'
const stamp=(template:string,nonce:string,origin:string)=>template.replaceAll('@NONCE@',nonce).replaceAll('@ORIGIN@',origin)
const digest=(s:string)=>createHash('sha256').update(s).digest('hex')

export function loginMatches(item:VaultItem,origin:string){
  return item.kind==='login'&&!!item.id&&(item.origin===origin||Array.isArray(item.allowed_origins)&&item.allowed_origins.includes(origin))
}

// Hermes transports these requests as expressions. Match the complete known
// wire format, decode just the typed slots, and build our own isolated script.
// Never pass source from a remote socket to executeJavaScript.
export function loginProgram(expression:string,kind:'fill'|'verify',nonce:string,origin:string){
  if(!/^[a-f0-9]{16}$/.test(nonce)||expression.length>65536)return
  const url=new URL(origin)
  if(url.origin!==origin||url.protocol!=='https:')return
  const template=stamp(kind==='fill'?fill:verify,nonce,origin)
  const [prefix,suffix]=bracket(template).split('@FIELDS@')
  if(!expression.startsWith(prefix)||!expression.endsWith(suffix))return
  try{
    const rows:unknown=JSON.parse(expression.slice(prefix.length,-suffix.length))
    if(!Array.isArray(rows)||!rows.length||rows.length>2)return
    const seen=new Set<number>()
    const fields=[]
    for(const row of rows){
      const {index,token,value}=record(row)
      if(typeof index!=='number'||!Number.isSafeInteger(index)||index<0||seen.has(index)||
        typeof token!=='string'||!['current-password','username','tel','email'].includes(token)||
        typeof value!=='string'||!value.length||value.length>8000)return
      seen.add(index)
      fields.push({index,token,value})
    }
    if(fields.length===2&&fields.filter(f=>f.token==='current-password').length!==1)return
    const data=JSON.stringify(fields)
    return {script:bracket(template.replace('@FIELDS@',()=>data)),signature:digest(data)}
  }catch{return}
}

class LoginSession{
  private nonce?:string
  private wrote?:string
  private checked=false
  private complete=false
  private running=false
  private until=Date.now()+60_000
  constructor(readonly origin:string,readonly binding:Binding){}
  valid(){return this.binding.valid()&&Date.now()<this.until}
  async operation(command:Record<string,unknown>){
    if(this.running||!this.valid())return
    if(command.operation==='close'){
      this.complete=true
      return {success:true}
    }
    const exp=command.expression
    if(this.complete||command.operation!=='evaluate'||typeof exp!=='string'||exp.length>65536)return
    if(exp==='window.location.href'&&!this.nonce){
      this.checked=true
      return {success:true,result:this.origin+'/'}
    }
    if(!this.checked)return
    this.running=true
    try{
      let code:string|undefined
      if(!this.nonce){
        const nonce=exp.match(/const nonce = "([a-f0-9]{16})";/)?.[1]
        const matched=nonce?inspectTemplates.find(tpl=>exp===stamp(tpl,nonce,this.origin)):undefined
        if(!nonce||!matched)return
        this.nonce=nonce
        code=stamp(matched,nonce,this.origin)
      }else if(exp===stamp(remove,this.nonce,this.origin)){
        code=stamp(remove,this.nonce,this.origin)
        this.complete=true
      }else{
        const prepared=loginProgram(exp,this.wrote?'verify':'fill',this.nonce,this.origin)
        if(!prepared||this.wrote&&prepared.signature!==this.wrote)return
        this.wrote=prepared.signature
        code=prepared.script
      }
      const result=await this.binding.execute(code)
      if(!this.valid()||result==null)return
      return {success:true,result}
    }finally{this.running=false}
  }
}

export class BrowserLogins{
  private pending=new Map<string,LoginSession>()
  revoke(profile?:string){
    for(const [key,item] of this.pending)if(!profile||item.binding.profile===profile)this.pending.delete(key)
  }
  async handle(profile:string,frame:ServerRequest){
    const request=record(frame.params.vault)
    const target=typeof request.target==='string'?request.target:''
    const session=this.pending.get(target)
    let result
    if(session&&session.binding.profile===profile&&!frame.params.session_id&&!frame.replayed){
      try{result=await session.operation(request)}catch{/* IPC errors can include the expression. */}
    }
    frame.respond({value:JSON.stringify(result??{success:false,error:stale})})
  }
  async fill(client:GatewayClient,binding:Binding,origin:string,handle:string){
    if(!binding.valid())throw Error(stale)
    const target=randomUUID()
    const request=new LoginSession(origin,binding)
    const current=()=>this.pending.get(target)===request&&request.valid()
    this.pending.set(target,request)
    try{
      const items=await client.request<{items?:VaultItem[]}>('vault.list',{profile:binding.profile})
      if(!current()||!items.items?.some(i=>i.id===handle&&loginMatches(i,origin)))throw Error()
      const reply=await client.request<VaultPreviewFillResult>('vault.preview.fill',{target,handle,profile:binding.profile},60000)
      if(!current()||!reply.success||reply.origin&&reply.origin!==origin||![1,2].includes(reply.filled_fields??0))throw Error()
      return reply.filled_fields!
    }catch{throw Error(current()?unavailable:stale)}
    finally{this.pending.delete(target)}
  }
}

