// Filter both retained and in-flight directory rows after a local removal.
// The shared Bot directory owns all reads, including retries.
const removed=new Map<string,{scope:string;ids:Set<string>}>()
export function hiddenChatTabRows(profile:string,scope:string){
 const entry=removed.get(profile)
 return entry?.scope===scope?entry.ids:[]
}
export function restoreChatTabRow(profile:string,scope:string,id:string){
 const entry=removed.get(profile)
 if(entry?.scope===scope)entry.ids.delete(id)
}
export function forgetChatTabRow(profile:string,scope:string,id:string){
 let entry=removed.get(profile)
 if(entry?.scope!==scope){
  removed.delete(profile)
  removed.set(profile,entry={scope,ids:new Set<string>()})
  while(removed.size>128)removed.delete(removed.keys().next().value!)
 }
 entry!.ids.add(id)
 while(entry!.ids.size>512)entry!.ids.delete(entry!.ids.values().next().value!)
}
