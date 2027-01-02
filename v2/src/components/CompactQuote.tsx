import {createContext,useContext,useId,useLayoutEffect,useRef,useState} from 'react'
import {flushSync} from 'react-dom'
import {uiText} from '../shared/localization'
import {quotePreview,userQuoteBlocks} from '../shared/selectionQuotes'
import type {QuoteStatus} from '../quoteJump'
import {hasMarkup} from '../shared/userMarkdown'
import {UserMarkdown} from './UserMarkdown'

type Report=(status:QuoteStatus)=>void
export type QuoteJump=(quote:{element:HTMLElement;index:number;text:string;status:Report})=>void
// Only a sent message in its own transcript provides a jump. Drafts and
// placeholders do not, so their quotes only expand.
export const QuoteJumpContext=createContext<QuoteJump|undefined>(undefined)

export function QuoteText({text,compact=[]}:{text:string;compact?:readonly number[]}) {
  const blocks=userQuoteBlocks(text,compact)
  const jump=useContext(QuoteJumpContext)
  let quotes=0
  return <>{blocks.map((block,i)=>{
    if(block.quote){
      const index=compact?[...compact].sort((a,b)=>a-b)[quotes++]:quotes++
      return <CompactQuote key={i} text={block.text}
        jump={jump&&((element,status)=>jump({element,index,text:block.text,status}))}/>
    }
    const after=blocks[i-1]?.quote, before=blocks[i+1]?.quote
    // The parser preserves Markdown separators for Copy. Layout supplies their gap.
    let words=after?block.text.replace(/^\n{1,2}/,''):block.text
    if(before)words=words.replace(/\n{1,2}$/,'')
    const Words=hasMarkup(words)?'div':'span'
    return <Words key={i} className={after||before?'quote-answer':undefined}><UserMarkdown text={words}/></Words>
  })}</>
}

// No author inference: Markdown has neither identity nor a reliable original-message ID.
// A jump only scrolls within the transcript that drew the quote.
export function CompactQuote({text,jump,author}:{text:string;jump?:(element:HTMLElement,status:Report)=>void;author?:string}) {
  const [expanded,expand]=useState(false)
  const [status,report]=useState<QuoteStatus>()
  const [clipped,clip]=useState(false)
  const id=useId(), root=useRef<HTMLQuoteElement>(null), words=useRef<HTMLSpanElement>(null)
  const preview=quotePreview(text)
  // Line breaks or hidden Markdown mean the full quote shows more than this.
  const changed=preview.replace(/\s+/g,' ')!==text.replace(/\s+/g,' ').trim() || (preview!==text && /\n/.test(text.trim()))
  useLayoutEffect(()=>{
    const node=words.current
    if(!jump||expanded||!node)return
    const measure=()=>clip(node.scrollHeight>node.clientHeight+1)
    measure()
    const observer=new ResizeObserver(measure)
    observer.observe(node)
    return ()=>observer.disconnect()
  },[!!jump,expanded,preview])
  useLayoutEffect(()=>{
    if(!status||status==='loading')return
    const timer=setTimeout(()=>report(undefined),6000)
    return ()=>clearTimeout(timer)
  },[status])
  function go() {
    // Dragging over the words selects them; it is not a click on the quote.
    const selection=window.getSelection()
    if(selection&&!selection.isCollapsed&&words.current&&selection.containsNode(words.current,true))return
    jump!(root.current!,report)
  }
  function toggle() {
    const pane=root.current?.closest<HTMLElement>('.transcript,.thread-log')
    // Let the owning history controller retain its reading anchor. A second
    // independent scrollTop correction races its ResizeObserver measurements.
    pane?.dispatchEvent(new Event('hq-quote-will-toggle'))
    flushSync(()=>expand(value=>!value))
    pane?.dispatchEvent(new Event('hq-quote-did-toggle'))
  }
  return <blockquote ref={root} className="compact-quote" data-expanded={expanded} data-keep-history={status==='loading'||undefined}>
    <button type="button" className="compact-quote-main" aria-label={jump?uiText('Go to quoted message'):expanded?uiText('Collapse quote'):uiText('Expand quote')}
      aria-describedby={author?`${id}-author ${id}`:id} aria-expanded={jump?undefined:expanded} aria-controls={jump?undefined:id} onClick={jump?go:toggle}>
      {author && <strong id={`${id}-author`} className="compact-quote-author">{author}</strong>}
      <span ref={words} id={id} className="compact-quote-text">{expanded?text:preview}</span>
    </button>
    {jump && (expanded||clipped||changed) && <button type="button" className="compact-quote-toggle" aria-label={expanded?uiText('Collapse quote'):uiText('Expand quote')}
      aria-expanded={expanded} aria-controls={id} onClick={toggle}>{expanded?'−':'+'}</button>}
    {jump && <span className="compact-quote-status" role="status">{status==='loading'?uiText('Looking for the quoted message…')
      :status==='missing'?uiText('Can’t find the quoted message.')
      :status==='further'?uiText('Not found yet. Select the quote again to look further back.')
      :status==='failed'?uiText('Couldn’t load earlier messages.'):''}</span>}
  </blockquote>
}
