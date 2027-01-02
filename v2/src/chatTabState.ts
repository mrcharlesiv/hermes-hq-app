import {tabOrder,visitTab,type TabOrder,type ClosedTab} from './shared/chatTabs'
export const chatTabStorageKey='hq.chat-tabs.v1'
export type TabStorage=Pick<Storage,'getItem'|'setItem'>
const id=(value:unknown):value is string=>typeof value==='string'&&value.length>0&&value.length<=512
const number=(value:unknown):value is number=>typeof value==='number'&&Number.isFinite(value)&&value>=0
const record=(value:unknown):Record<string,unknown>=>value!==null&&typeof value==='object'&&!Array.isArray(value)?value as Record<string,unknown>:{}
const ids=(value:unknown)=>Array.isArray(value)?[...new Set(value.filter(id))].slice(-256):[]
export function readChatTabOrder(value:unknown):TabOrder{
 const raw=record(value),state=tabOrder()
 state.order=ids(raw.order).slice(0,7)
 state.kept=new Set(ids(raw.opened))
 state.initialized=raw.initialized===true
 for(const item of Array.isArray(raw.closed)?raw.closed.slice(-256):[]){
  if(!Array.isArray(item)||!id(item[0]))continue
  const r=record(item[1])
  if(!number(r.at)||typeof r.working!=='boolean'||typeof r.needs!=='boolean')continue
  const token:ClosedTab={at:r.at,working:r.working,needs:r.needs,
   ...(number(r.count)?{count:r.count}:{}),...(number(r.reply)?{reply:r.reply}:{}),...(typeof r.attention==='string'&&r.attention.length<=2048?{attention:r.attention}:{})}
  state.closed.set(item[0],token);state.removed.add(item[0]);state.kept.delete(item[0])
 }
 for(const item of Array.isArray(raw.used)?raw.used.slice(-256):[])
  if(Array.isArray(item)&&id(item[0])&&number(item[1]))state.used.set(item[0],item[1])
 // Earlier WIP books conflated automatic attention with opened chats. Only a
 // real visit wrote a recency marker, so migrate that distinction without text.
 for(const opened of state.kept)if(!state.used.has(opened))state.kept.delete(opened)
 return state
}
export function savedChatTabOrder(state:TabOrder){
 // Deliberately whitelist IDs and numeric activity markers, not rows, names,
 // previews, message text, attachments, drafts or credentials.
 return {order:state.order.slice(0,7),opened:[...state.kept].slice(-256),
  closed:[...state.closed].slice(-256).map(([id,r])=>[id,{at:r.at,count:r.count,reply:r.reply,working:r.working,needs:r.needs,attention:r.attention}]),
  used:[...state.used].slice(-256),initialized:state.initialized}
}
export class ChatTabBooks{
 private entries=new Map<string,TabOrder>()
 constructor(private storage?:TabStorage){
  try{
   const raw=record(JSON.parse(storage?.getItem(chatTabStorageKey)||'null'))
   if(raw.version===1&&Array.isArray(raw.scopes))for(const item of raw.scopes.slice(-32)){
    const entry=record(item)
    if(typeof entry.scope==='string'&&entry.scope.length<=4096)this.entries.set(entry.scope,readChatTabOrder(entry.value))
   }
  }catch{ /* Corrupt or unavailable local storage does not erase a conversation. */ }
 }
 book(scope:string){
  const state=this.entries.get(scope)??tabOrder()
  this.entries.delete(scope);this.entries.set(scope,state)
  while(this.entries.size>32)this.entries.delete(this.entries.keys().next().value!)
  return state
 }
 save(scope:string,state:TabOrder){
  this.entries.set(scope,state)
  while(this.entries.size>32)this.entries.delete(this.entries.keys().next().value!)
  while(state.kept.size>256)state.kept.delete(state.kept.values().next().value!)
  while(state.closed.size>256){const key=state.closed.keys().next().value!;state.closed.delete(key);state.removed.delete(key)}
  while(state.used.size>256)state.used.delete(state.used.keys().next().value!)
  try{
   if(!this.storage)return false
   this.storage.setItem(chatTabStorageKey,JSON.stringify({version:1,scopes:[...this.entries].map(([scope,value])=>({scope,value:savedChatTabOrder(value)}))}))
   return true
  }catch{return false}
 }
}
const replies=new Map<string,number>()
export function chatTabReply(scope:string,id:string){return replies.get(JSON.stringify([scope,id]))??0}
export function noteChatTabReply(scope:string,id:string){
 const key=JSON.stringify([scope,id]),next=Math.max(Date.now(),(replies.get(key)??0)+1)
 replies.delete(key);replies.set(key,next)
 while(replies.size>512)replies.delete(replies.keys().next().value!)
}
let books:ChatTabBooks|undefined
export function chatTabBooks(){
 if(!books){let storage:TabStorage|undefined;try{storage=localStorage}catch{};books=new ChatTabBooks(storage)}
 return books
}
export function openChatTab(scope:string,id:string){
 if(!id)return
 const book=chatTabBooks().book(scope)
 visitTab(book,id)
 chatTabBooks().save(scope,book)
}
