import {useRef,type ComponentProps} from 'react'
import {useHQ,set,get,earlier} from '../store'
import {CompactQuote} from './CompactQuote'
import {jumpToQuote} from '../quoteJump'
import {threadQuoteChat} from '../threadQuoteChat'

export function ReplyQuote({chatKey,context,row,side}:{chatKey:string;context:{id?:string;text:string};row:string;side:boolean}) {
  const root=useRef<HTMLDivElement>(null)
  const rows=useHQ(s=>s.threads[chatKey]?.rows)
  const older=useHQ(s=>!!s.threads[chatKey]?.next)
  const matches=context.id?rows?.filter(row=>row.id==='row:'+context.id || row.sourceId===context.id):undefined
  const target=matches?.length===1?matches[0]:undefined
  // The saved reply names its source. When it is not loaded, only an older page can hold it.
  const jump:ComponentProps<typeof CompactQuote>['jump']=target||(context.id&&!matches?.length&&older)?(element,status)=>
    void jumpToQuote({quote:element,row,text:context.text,status,
      source:{id:target?target.id:'row:'+context.id,print:'',later:0},
      chat:threadQuoteChat(chatKey,side,{get,set,earlier})}):undefined
  return <div ref={root} className="quoted-context"><CompactQuote text={context.text} jump={jump} author={target?.author}/></div>
}
