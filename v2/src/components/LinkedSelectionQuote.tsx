import { useEffect, useRef, useState, type ClipboardEvent, type DragEvent, type RefObject } from 'react'
import { uiText } from '../shared/localization'
import type { LinkedView } from '../shared/linkedBots'
import { appendSelectionQuote, quoteCandidates, userQuoteBlocks } from '../shared/selectionQuotes'
import type {QuoteRange} from '../shared/quoteProvenance'
import { SelectionQuoteBar, type SelectedQuote } from './SelectionQuoteBar'

type Props = {
  input: RefObject<HTMLTextAreaElement | null>
  scope: string
  view: LinkedView
  commandSend: boolean
  blocked: boolean
  attachBlocked: boolean
  notice: (message: string) => void
  text: () => string
  write: (text: string) => void
  recover: (selection: SelectedQuote, reply: string) => void
  send: (text: string, ranges: QuoteRange[]) => Promise<boolean | undefined>
  mark: (ranges: QuoteRange[]) => void
  source: (message: string) => QuoteRange['source']
  attach: (files: File[]) => void
}

// Only adapt the existing embedded draft/send/file paths. The bar owns all selection UI.
export function LinkedSelectionQuote(props: Props) {
  function quote(selection: SelectedQuote, reply: string) {
    const input=props.input.current
    if(!input || input.disabled || !props.view.owner || !props.view.writable || props.view.blocked)return false
    const before=props.text(), value=appendSelectionQuote(before,selection.text,reply)
    input.focus({preventScroll:true})
    input.setSelectionRange(input.value.length,input.value.length)
    if(!document.execCommand('insertText',false,value.slice(before.length)) || props.text()!==value)props.write(value)
    props.mark(quoteCandidates(appendSelectionQuote(before,selection.text)).filter(q=>q.start>=before.length).map(({start,end})=>({start,end,source:props.source(selection.message)})))
    input.setSelectionRange(value.length,value.length)
    input.scrollTop=input.scrollHeight
    return true
  }
  function handoff(selection: SelectedQuote, reply: string, event: ClipboardEvent<HTMLTextAreaElement> | DragEvent<HTMLDivElement>) {
    const files=Array.from(('clipboardData' in event ? event.clipboardData : event.dataTransfer).files)
    if(!files.length)return false
    event.preventDefault();event.stopPropagation()
    if(props.attachBlocked) {props.notice(props.view.blocked || uiText('Wait for this reply to finish.'));return false}
    if(!quote(selection,reply))return false
    props.attach(files)
    return true
  }
  return <SelectionQuoteBar scope={props.scope}
    surface={()=>props.input.current?.closest<HTMLElement>('.chat')??null}
    commandSend={props.commandSend} blocked={props.blocked} readOnly={!props.view.writable}
    sendLabel={props.view.running?uiText('Queue message'):uiText('Send reply')}
    quote={quote} handoff={handoff} recover={props.recover}
    send={async(selection,reply)=>{
      const input=props.input.current
      const text=appendSelectionQuote('',selection.text,reply)
      const ranges=quoteCandidates(appendSelectionQuote('',selection.text)).map(({start,end})=>({start,end,source:props.source(selection.message)}))
      const sent=!!await props.send(text,ranges)
      // Do not steal focus after navigation or a deliberate move to another control.
      // The owner-bound send returns false when its conversation was replaced.
      if(sent && input?.isConnected && input===props.input.current &&
        document.activeElement?.closest('.selection-quote-bar'))input.focus({preventScroll:true})
      return sent
    }}/>
}

// Only the selected row's DOM is held; incoming owner state and other rows remain live.
export function LinkedQuoteBody({text,streaming,children}:{text:string;streaming?:boolean;children:(text:string,streaming?:boolean)=>import('react').ReactNode}) {
  const root=useRef<HTMLSpanElement>(null)
  const saved=useRef({text,streaming}), newest=useRef({text,streaming})
  newest.current={text,streaming}
  const [,refresh]=useState(0)
  if(!root.current?.closest('.message')?.hasAttribute('data-selection-held'))saved.current=newest.current
  useEffect(()=>{
    const release=()=>{if(saved.current.text!==newest.current.text || saved.current.streaming!==newest.current.streaming)refresh(n=>n+1)}
    document.addEventListener('hq-selection-release',release)
    return ()=>document.removeEventListener('hq-selection-release',release)
  },[])
  // Beside the words, not around them: Find looks for them directly inside the bubble.
  return <>{children(saved.current.text,saved.current.streaming)}<span ref={root} hidden /></>
}
export function LinkedUserQuotes({text}:{text:string}) {
  return <>{userQuoteBlocks(text).map((block,i)=>block.quote?<blockquote key={i}>{block.text}</blockquote>:<span key={i}>{block.text}</span>)}</>
}
