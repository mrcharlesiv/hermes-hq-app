import {record,string} from './identity'
export type SidebarChat={sid:string;task?:boolean;name:string;time:number;attention:boolean;running:boolean;unread:boolean;pinned:boolean}
export const placements:[string,string][]=[
 ['pinned','Pinned only'],['active','Active chats'],...[1,2,3,5].map(n=>['recent:'+n,'Pinned + '+n+' recent'] as [string,string])
]
// Pinned chats are listed under every choice. A stored 'off' reads as Pinned only.
export function placement(mode:unknown){
 return placements.find(([key])=>key===mode)?.[0]??'pinned'
}
export function shortcuts(raw:unknown){
 const seen=new Set<string>()
 return Array.isArray(raw)?raw.flatMap(value=>{
   const {profile,id}=record(value),key=JSON.stringify([profile,id])
   if(!string(profile)||!string(id)||string(id).length>200||seen.has(key))return []
   seen.add(key);return [{profile:string(profile),id:string(id)}]
 }):[]
}
export function underBot(rows:SidebarChat[],choice:string,saved:string[]){
 const mode=placement(choice)
 const all=new Map(rows.map(r=>[r.sid,r]))
 const chosen:SidebarChat[]=[]
 for(const sid of saved){
   const row=all.get(sid)
   if(row){chosen.push(row);all.delete(sid)}
 }
 const rest=[...all.values()].sort((a,b)=>b.time-a.time)
 chosen.push(...rest.filter(s=>s.pinned))
 const others=rest.filter(s=>!s.pinned)
 if(mode==='active'){
   const rank=(r:SidebarChat)=>r.attention?0:r.running?1:2
   chosen.push(...others.filter(s=>s.attention||s.running||s.unread).sort((a,b)=>rank(a)-rank(b)).slice(0,5))
 }else if(mode.startsWith('recent:'))chosen.push(...others.slice(0,Number(mode.slice(7))))
 return {shown:chosen,more:rows.length-chosen.length}
}
