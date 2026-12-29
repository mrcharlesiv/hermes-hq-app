// Authenticated title events and explicit user names are scoped display
// metadata. Learning a name must never open or resume its transcript.
import {namedTitle} from './sessionPresentation'
const titles=new Map<string,string>()
const listed=new Map<string,string>()
const manual=new Map<string,string>()
const key=(scope:string,id:string)=>JSON.stringify([scope,id])
let restored=false
const storageKey='hq.session-names.v1'
function restore(){
 if(restored)return
 restored=true
 try{
  const rows=JSON.parse(localStorage.getItem(storageKey)||'[]')
  if(Array.isArray(rows))for(const item of rows.slice(-512))
   if(Array.isArray(item)&&typeof item[0]==='string'&&item[0].length<=4096&&typeof item[1]==='string'&&namedTitle(item[1]))manual.set(item[0],item[1].slice(0,512))
 }catch{}
}
export function noteSessionTitle(scope:string,id:string,title:string,explicit=false){
 const value=namedTitle(title)
 if(!id||!value)return
 restore()
 const ref=key(scope,id)
 titles.delete(ref);titles.set(ref,value)
 while(titles.size>512)titles.delete(titles.keys().next().value!)
 if(explicit){
  manual.delete(ref);manual.set(ref,value.slice(0,512))
  while(manual.size>512)manual.delete(manual.keys().next().value!)
  try{localStorage.setItem(storageKey,JSON.stringify([...manual]))}catch{}
 }
}
export function noteListedSessionTitle(scope:string,id:string,row:{title?:string|null;root_title?:string|null}){
 const title=namedTitle(row.title)||namedTitle(row.root_title),ref=key(scope,id)
 if(!id||!title||listed.get(ref)===title)return false
 listed.delete(ref);listed.set(ref,title)
 while(listed.size>512)listed.delete(listed.keys().next().value!)
 return true
}
export function sessionTitleHint(scope:string,id:string){restore();const ref=key(scope,id);return manual.get(ref)??titles.get(ref)??listed.get(ref)}
