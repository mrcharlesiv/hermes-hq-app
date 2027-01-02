import { millis, storedId } from './identity'
import { ordinaryChat } from './sessionVisibility'
export interface ChatTab {
 id:string
 title:string
 working:boolean
 needs:boolean
 unread:boolean
 pinned:boolean
 at:number
 count?:number
 reply?:number
 attention?:string
 detail?:string
}
export type ClosedTab=Pick<ChatTab,'at'|'count'|'reply'|'working'|'needs'|'attention'>
export interface TabOrder {
 order:string[]
 kept:Set<string>
 removed:Set<string>
 closed:Map<string,ClosedTab>
 used:Map<string,number>
 initialized:boolean
 selected?:string
}
export function tabOrder():TabOrder {
 return {order:[],kept:new Set(),removed:new Set(),closed:new Map(),used:new Map(),initialized:false}
}
export function visitTab(state:TabOrder,id:string,now=Date.now()){
 state.kept.delete(id);state.kept.add(id)
 state.removed.delete(id)
 state.closed.delete(id)
 state.used.delete(id);state.used.set(id,now)
}
export function tabUnread(listed:boolean|undefined,local:boolean|undefined,cached:boolean,marked?:boolean,seen?:{reply:number;began:number}){
 // An explicit false clears this Mac's badge copy, for example after reading on
 // another device, unless a reply arrived after that list was requested.
 if(listed===false)return !!seen&&seen.reply>seen.began&&(cached||!!local)
 return cached||!!(local??listed??marked)
}
function changed(row:ChatTab,old:ClosedTab){
 return row.working&&!old.working||row.needs&&(!old.needs||!!old.attention&&!!row.attention&&row.attention!==old.attention)||
  row.unread&&((row.reply??0)>(old.reply??0)||!row.working&&old.count!==undefined&&row.count!==undefined&&row.count>old.count)
}
// Visits, pins and attention are the only admission paths. A tab then stays
// until it is closed, or capacity
// retires the idle LRU entry. Vacancies are never filled from recent history.
export function selectTabs(chats:ChatTab[],selected:string|undefined,state:TabOrder){
 const active=(r:ChatTab)=>r.working||r.needs
 const observed:[string,ClosedTab][]=[]
 const eligible=chats.filter(r=>{
  const old=state.closed.get(r.id)
  if(r.id!==selected&&old&&!changed(r,old)){
   observed.push([r.id,{at:Math.max(old.at,r.at),count:r.count??old.count,reply:Math.max(r.reply??0,old.reply??0),working:r.working,needs:r.needs,attention:r.attention??old.attention}])
   return false
  }
  return r.id===selected||active(r)||r.pinned||r.unread||state.kept.has(r.id)
 })
 const rank=(r:ChatTab)=>r.id===selected?0:r.needs?1:r.working?2:r.unread?3:r.pinned?4:5
 const chosen=eligible.toSorted((a,b)=>rank(a)-rank(b)||
  (state.used.get(b.id)??b.at)-(state.used.get(a.id)??a.at)).slice(0,7)
 const live=new Map(chosen.map(r=>[r.id,r]))
 const previous=state.order.flatMap(id=>live.has(id)?[live.get(id)!]:[])
 const incoming=chosen.filter(r=>!state.order.includes(r.id))
 const evicted=eligible.filter(r=>state.kept.has(r.id)&&!live.has(r.id)&&r.id!==selected&&!active(r)&&!r.unread&&!r.pinned)
 const hidden=chats.filter(r=>!live.has(r.id))
 const overflow=hidden.some(r=>r.needs)?'needs':hidden.some(r=>r.unread)?'unread':undefined
 return {tabs:[...previous,...incoming],evicted,selected,observed,overflow}
}
export function rememberTabs(state:TabOrder,selection:ReturnType<typeof selectTabs>){
 for(const [id,token] of selection.observed)if(state.closed.has(id))state.closed.set(id,token)
 for(const row of selection.evicted)dismissTab(state,row.id,row)
 if(selection.selected&&selection.selected!==state.selected)visitTab(state,selection.selected)
 state.selected=selection.selected
 state.order=selection.tabs.map(r=>r.id)
 // A shown tab is kept, however it got there: reading or finishing its chat
 // must not take it away. Activity counts as use when capacity retires one.
 for(const row of selection.tabs){
  state.removed.delete(row.id);state.closed.delete(row.id);state.kept.add(row.id)
  if(!state.used.has(row.id)||row.unread||row.needs||row.working)state.used.set(row.id,Math.max(state.used.get(row.id)??0,row.at))
 }
 // Bound even long-lived renderers; persistence applies the same limits.
 for(const [id] of state.used)if(!state.kept.has(id)&&!state.closed.has(id))state.used.delete(id)
 while(state.closed.size>256){const id=state.closed.keys().next().value!;state.closed.delete(id);state.removed.delete(id);state.used.delete(id)}
}
export function dismissTab(state:TabOrder,id:string,row?:ChatTab){
 state.order=state.order.filter(s=>s!==id)
 state.kept.delete(id)
 state.removed.add(id)
 state.closed.delete(id)
 state.closed.set(id,row?{at:row.at,count:row.count,reply:row.reply,working:row.working,needs:row.needs,attention:row.attention}:
  {at:0,working:false,needs:false})
}

type Listed = Parameters<typeof storedId>[0] & Parameters<typeof ordinaryChat>[0]
const MAX_CARRIED = 12
const rowTime = (row: Listed) => millis(row.last_active_at ?? row.started_at)
// Scheduled runs share the stored page with chats, so a chat can slip off the
// first page while nothing about it changed. Keep those rows. A chat missing
// from inside the page's own range was archived or deleted.
export function carryRows<T extends Listed>(before: T[], next: { rows: T[]; more: boolean }): T[] {
  if (!next.more || !next.rows.length) return next.rows
  const ids = new Set(next.rows.map(storedId))
  const times = next.rows.filter(row => !row.pinned).map(rowTime).filter(Boolean)
  if (!times.length) return next.rows
  const oldest = Math.min(...times)
  const carried = before.filter(row => !ids.has(storedId(row)) && ordinaryChat(row) && rowTime(row) > 0 && rowTime(row) < oldest)
    .sort((a, b) => rowTime(b) - rowTime(a)).slice(0, MAX_CARRIED)
  return carried.length ? [...next.rows, ...carried] : next.rows
}
