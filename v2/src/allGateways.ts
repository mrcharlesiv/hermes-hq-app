import { thisComputer } from './shared/computer'
import { useEffect } from 'react'
import { initialAllGatewayList, type AllGatewayList } from './shared/allGatewayList'
import { uiText } from './shared/localization'
import type { LinkedDestination } from './shared/linkedBots'
import { get, guardBotInfo, guardWorkspace, selectBot, startDraft, set, toast, useHQ } from './store'
import { receiveGatewayTabs } from './windowTabSync'
import type { BrowseSection, GatewayBot } from './shared/gateways'
import { offVisibilityChange, onVisibilityChange, windowHidden } from './windowVisibility'
import { cancelLinkedDictation } from './linkedDictationLifetime'

export function allGatewayListPrefs(): AllGatewayList {
  const state=get()
  if(state.allGatewayList)return state.allGatewayList
  let saved:unknown
  try {saved=JSON.parse(localStorage.getItem('hq.allGatewayList:'+JSON.stringify(state.gatewayTabs?.id ?? '')) || 'null')} catch { /* Use the current single-view defaults once. */ }
  return initialAllGatewayList(state.prefs,saved)
}
export function changeAllGatewayList(patch: Partial<AllGatewayList>) {
  const value={...allGatewayListPrefs(),...patch}
  set({allGatewayList:value})
  const {kind:_kind,activity:_activity,...kept}=value
  try {localStorage.setItem('hq.allGatewayList:'+JSON.stringify(get().gatewayTabs?.id ?? ''),JSON.stringify(kept))} catch { /* Keep this window's in-memory preference. */ }
}

export function setAllGateways(value: boolean) {
  guardWorkspace(() => guardBotInfo(() => {
    if (get().recording && !cancelLinkedDictation()) return toast(uiText('Finish recording before switching chats.'))
    void (async () => {
      receiveGatewayTabs(await window.hq.call('gatewayTabs',{presentation:value}))
      set({allGatewayTarget:undefined,sidebarOpen:false})
    })().catch(toast)
  }))
}

function withdrawGateway(id:string) {
  const {allGatewayTarget:selected,allGatewayDrafts:drafts}=get()
  if(selectingGateway===id)cancelAllGatewayOpen()
  const prefix='['+JSON.stringify(id)+','
  set({
    ...(selected?.target.id===id && {allGatewayTarget:undefined,noChat:true,windowJump:undefined}),
    ...(drafts && {allGatewayDrafts:Object.fromEntries(Object.entries(drafts).filter(([key])=>!key.startsWith(prefix)))}),
  })
}

// Presentation uses the existing opt-in and shared tab book. Only its retained
// directory and selected conversation belong to this window.
export function useAllGateways() {
  const enabled=useHQ(s=>!!s.gatewayTabs?.presentation)
  useEffect(()=>{
    const off=window.hq.listen(event=>{
      if(event.kind==='gatewayWithdrawn')withdrawGateway(event.source)
    })
    const unsubscribe=useHQ.subscribe((next,prev)=>{
      if(next.gatewayTabs && prev.gatewayTabs && next.gatewayTabs!==prev.gatewayTabs){
        const live=new Set(next.gatewayTabs.gateways.map(g=>g.id))
        for(const {id} of prev.gatewayTabs.gateways)if(!live.has(id))withdrawGateway(id)
      }
    })
    return ()=>{unsubscribe();off()}
  },[])
  useEffect(()=>{
    if (!enabled) {set({allGatewayTarget:undefined});return}
    changeAllGatewayList({})
    let view=''
    const stop=()=>{
      const token=view;view=''
      set({allGatewayView:undefined,allGatewaySections:undefined})
      if(token)void window.hq.call('gatewayBrowse',{action:'stop',view:token}).catch(()=>{})
    }
    const visit=()=>{
      if(windowHidden())return stop()
      if(view)return
      view=crypto.randomUUID();const token=view
      set({allGatewayView:token})
      const decorate=(sections:BrowseSection[])=>sections.map(s=>({...s,name:s.id===''?uiText(thisComputer(get().host?.platform)):get().gatewayTabs?.gateways.find(g=>g.id===s.id)?.name || s.name}))
      void window.hq.call('gatewayBrowse',{action:'start',view:token}).then(result=>{
        if(view===token&&result.sections)set({allGatewaySections:decorate(result.sections)})
      }).catch(toast)
    }
    const off=window.hq.listen(event=>{
      if(event.kind==='gatewayDirectoryChanged'&&event.view===view)set({allGatewaySections:event.sections.map(s=>({...s,name:s.id===''?uiText(thisComputer(get().host?.platform)):get().gatewayTabs?.gateways.find(g=>g.id===s.id)?.name || s.name}))})
    })
    const focus=()=>{if(!windowHidden())view?retryAllGateways():visit()}
    onVisibilityChange(visit);window.addEventListener('focus',focus);visit()
    return()=>{stop();off();offVisibilityChange(visit);window.removeEventListener('focus',focus)}
  },[enabled])
}
export const allGatewaysRetry='hq.allgateways.retry'
export function retryAllGateways(){
  window.dispatchEvent(new Event(allGatewaysRetry))
  const view=get().allGatewayView
  if(view)void window.hq.call('gatewayBrowse',{action:'refresh',view}).catch(toast)
}
let revision=0, selectingGateway:string|undefined
export function cancelAllGatewayOpen(){revision++;selectingGateway=undefined}
export function openAllGatewayBot(source:BrowseSection,bot:GatewayBot&{row:string},historyIndex?:number,session?:string,after?:()=>void,fresh=false,menu?:'newChat'|'history'){
  const s=get(),intent=++revision
  selectingGateway=source.id
  if(!s.gatewayTabs?.presentation||!s.allGatewayView||source.state!=='online'||source.sleeping)return
  if(s.recording&&!cancelLinkedDictation())return toast(uiText('Finish recording before switching chats.'))
  guardWorkspace(()=>guardBotInfo(()=>{
    if(source.id===s.gatewayTabs!.id){
      if(fresh && get().host?.readOnly)return toast(uiText('Read-only gateway.'))
      if(fresh && menu!=='newChat' && get().modal!=='newChatWith')return
      if(fresh && !get().allGatewaySections?.some(item=>item.id===source.id&&item.state==='online'&&item.bots.some(b=>b.row===bot.row&&b.profile===bot.profile)))return
      set({allGatewayTarget:undefined,...(historyIndex!==undefined?{windowJump:{profile:bot.profile,sid:session,historyIndex}}:{})})
      if(fresh){startDraft(bot.profile);after?.()}
      else void selectBot(bot.profile,session).then(after).catch(toast);return
    }
    void window.hq.call('gatewayBrowse',{action:'conversation',view:s.allGatewayView!,row:bot.row,session}).then(result=>{
      if(intent!==revision||!get().gatewayTabs?.presentation||get().allGatewayView!==s.allGatewayView||fresh&&menu!=='newChat'&&get().modal!=='newChatWith')return
      if(!result.conversation)throw Error(uiText('Choose an available conversation.'))
      set({allGatewayTarget:{target:{...result.conversation,...(menu==='history'?{directory:true}:{})},bot:{profile:bot.profile,name:bot.name,individual:false,face:bot.face},gateway:source.name,row:bot.row,session,...(fresh?{fresh:crypto.randomUUID()}:{})},
        workspace:undefined,sessionPanel:undefined,noChat:false,manage:false,modal:undefined,sidebarOpen:false,browserOpen:false,
        reply:undefined,floatInfo:false,...(historyIndex!==undefined?{windowJump:{profile:bot.profile,sid:session,historyIndex}}:{})})
      after?.()
    }).catch(toast)
  }))
}
export function openAllGatewayRoute(gateway:string,profile:string,session?:string,historyIndex?:number,after?:()=>void){
  const source=get().allGatewaySections?.find(s=>s.id===gateway&&s.state==='online')
  const bot=source?.bots.find(b=>b.profile===profile)
  if(!source||!bot)return toast(uiText('This conversation is unavailable.'))
  openAllGatewayBot(source,bot,historyIndex,session,after)
}

/** A new offer for the chat already on screen, through the same checks as
 * choosing that Bot again. Fails closed when it is no longer listed. */
export async function renewAllGatewayOffer(target: LinkedDestination): Promise<LinkedDestination> {
  const s=get(), view=s.allGatewayView
  const bot=s.allGatewaySections?.find(item=>item.id===target.id&&item.state==='online')?.bots.find(item=>item.profile===target.profile)
  if(!view||!bot||s.allGatewayTarget?.target!==target)throw Error('This link changed. Reopen the Bot from the list.')
  const result=await window.hq.call('gatewayBrowse',{action:'conversation',view,row:bot.row})
  if(!result.conversation || get().allGatewayTarget?.target!==target || get().allGatewayView!==view)throw Error('This link changed. Reopen the Bot from the list.')
  set({allGatewayTarget:{...get().allGatewayTarget!,row:bot.row}})
  return result.conversation
}

/** Opening an owner window from a menu ends the chat's offer. The chat now
 * resumes by itself, so there is nothing to replace here. */
export function reattachAllGatewayChat(_target: LinkedDestination) {}
