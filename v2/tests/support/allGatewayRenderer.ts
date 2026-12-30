import { rendererUnit } from './rendererUnit'
import * as linked from '../../src/shared/linkedBots'
import * as list from '../../src/shared/allGatewayList'
import * as tabs from '../../src/shared/windowTabs'

export function browserWindow() {
  const selected:string[]=[], messages:string[]=[], calls:string[]=[]
  const state:any={gatewayTabs:{id:'home',presentation:true,gateways:[],tabs:[]},status:'online',
    allGatewayView:'view',bots:[],allGatewaySections:[],allGatewayDrafts:{},prefs:{},allGatewayList:{}}
  const listeners=new Set<(next:any,prev:any)=>void>()
  const set=(patch:object)=>{
    const prev={...state};Object.assign(state,patch);for(const l of [...listeners])l(state,prev)
  }
  const handlers=new Set<(event:unknown)=>void>()
  const listen=(event:unknown)=>{for(const handler of handlers)handler(event)}
  let hidden=false,visibility=()=>{}
  const useHQ=Object.assign((f:Function)=>f(state),{
    subscribe:(listener:(next:any,prev:any)=>void)=>{listeners.add(listener);return ()=>listeners.delete(listener)}
  })
  const run=(action:Function)=>action()
  const window=Object.assign(new EventTarget(),{hq:{listen:(f:typeof listen)=>{handlers.add(f);return ()=>handlers.delete(f)},
    call:async(_:string,q:any)=>{calls.push(q.action);return {conversation:{id:'peer',profile:'ivy'}}}}})
  const deps={
    react:{useEffect:run,useRef:()=>({current:false})},'./shared/computer':{thisComputer:()=>''},'./shared/localization':{uiText:(s:string)=>s},
    './shared/windowTabs':tabs,'./shared/allGatewayList':list,'./shared/linkedBots':linked,
    './windowVisibility':{windowHidden:()=>hidden,onVisibilityChange:(f:()=>void)=>{visibility=f}},'./windowTabSync':{},
    './linkedDictationLifetime':{cancelLinkedDictation:()=>false},'./store':{get:()=>state,set,useHQ,
      toast:(s:string)=>messages.push(s),guardWorkspace:run,guardBotInfo:run,
      selectBot:async(id:string)=>{selected.push(id)}},
  }
  const roster=rendererUnit('src/useGatewayRoster.ts',deps,window)
  const api=rendererUnit<typeof import('../../src/allGateways')>('src/allGateways.ts',{...deps,'./useGatewayRoster':roster},window)
  return {api,state,set,calls,selected,messages,withdraw:(source:string)=>listen({kind:'gatewayWithdrawn',source}),hide:(away:boolean)=>{hidden=away;visibility();set({})},
    publish:(sections:unknown[])=>listen({kind:'gatewayDirectoryChanged',view:state.allGatewayView,sections})}
}
