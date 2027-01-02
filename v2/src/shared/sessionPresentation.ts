import {short} from './messages'
import {cleanPreviewText} from '../hq/bot-preview'
import type {Thread} from './types'

type Named={title?:string|null;root_title?:string|null;preview?:string|null;last_reply?:string|null}
const text=(value:string|null|undefined)=>value?.trim()||''
export const namedTitle=(value:string|null|undefined)=>{const title=text(value);return ['New chat','Untitled chat'].includes(title)?'':title}
export function sessionName(row:Named,localTitle?:string){
 // A default label on an opened draft is not a newer server title.
 return namedTitle(localTitle)||namedTitle(row.title)||namedTitle(row.root_title)||
  short(cleanPreviewText(row.preview||row.last_reply))||'Untitled chat'
}
// Missing counts are unknown, not zero. Filter only at presentation: the full
// index still supplies pagination, run provenance, aliases and mutations.
export function showSession(row:{message_count?:number|null;running?:boolean;pinned?:boolean|null},
 local?:Partial<Pick<Thread,'rows'|'draft'|'draftTitle'|'files'|'links'|'quoted'|'queued'|'running'|'submitting'|'prompts'>>,
 keep:{selected?:boolean;draft?:boolean;waiting?:boolean;working?:boolean;pinned?:boolean}={}){
 return row.message_count!==0||!!(keep.selected||keep.draft||keep.waiting||keep.working||keep.pinned||row.pinned||row.running||
  local?.rows?.length||local?.draft||local?.draftTitle||local?.files?.length||local?.links?.length||local?.quoted||
  local?.queued?.length||local?.running||local?.submitting||local?.prompts?.length)
}
