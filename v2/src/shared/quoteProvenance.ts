import {sha256} from '@noble/hashes/sha2.js'
import {bytesToHex} from '@noble/hashes/utils.js'
import {quoteCandidates} from './selectionQuotes'
import {splitLinks} from './draftLinks'

export type QuoteRange = {start:number; end:number; source?:import('./quoteTarget').QuoteSource}
const prefix='hq-q1-'
const uuid='[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}'
const format=new RegExp('^'+prefix+'('+uuid+')\\.([0-9a-z]{1,2})\\.([0-9a-f]{1,16})\\.([0-9a-f]{16})$')
// Only quote candidates enter this display checksum. Attachment/link projection can
// change surrounding text, but cannot authorize a different or additional quote.
const candidates=(text:string)=>quoteCandidates(splitLinks(text).text)
const digest=(quotes:ReturnType<typeof candidates>)=>bytesToHex(sha256(new TextEncoder().encode(JSON.stringify(quotes.map(q=>q.raw))))).slice(0,16)

/** An opaque, bounded input ID: the existing gateway persists it with the turn.
 * No reply_to (which adds model guidance), api_text or new RPC parameter is used.
 * Even zero quotes is explicit provenance, preventing legacy word matching. */
export function quoteSubmission(id:string,text:string,ranges:readonly QuoteRange[]=[]) {
  const quotes=quoteCandidates(text)
  let mask=0n
  // Fail closed on unusually large quote sets. Still mark this as a new send.
  if(quotes.length<=64) quotes.forEach((q,i)=>{
    // Ranges refer to the unlifted outgoing text.
    if(ranges.some(r=>q.start>=r.start && q.end<=r.end))mask|=1n<<BigInt(i)
  })
  return prefix+id+'.'+Math.min(quotes.length,65).toString(36)+'.'+mask.toString(16)+'.'+digest(quotes)
}

export function quoteOrigin(row:Record<string,unknown>,meta:Record<string,unknown>) {
  const ids=[meta.submission_id,row.submission_id,meta.input_id,row.input_id]
  // Merged inputs no longer identify individual text boundaries. Do not guess.
  if(Array.isArray(meta.submission_ids) && meta.submission_ids.length>1)return prefix+'merged'
  const origin=ids.find((id):id is string=>typeof id==='string' && id.startsWith('hq-q'))
  if(origin)return origin.length<=128?origin:prefix+'invalid'
  // Corrections have no input-ID field. Never apply the legacy heuristic to
  // their unmarked text, even when it happens to repeat an earlier sentence.
  if(row.display_kind==='steer')return prefix+'unmarked-steer'
}

type QuoteMessage={id?:string; text:string; role?:string; quoteSubmission?:string}
export function compactQuoteIndices(message:QuoteMessage,earlier:readonly QuoteMessage[]=[]) {
  const quotes=candidates(message.text)
  if(!quotes.length || quotes.length>64)return []
  const origin=message.quoteSubmission??(message.id?.startsWith('hq-q')?message.id:undefined)
  if(origin!==undefined){
    const match=format.exec(origin)
    if(!match || quotes.length>64 || parseInt(match[2],36)!==quotes.length || match[4]!==digest(quotes))return []
    const mask=BigInt('0x'+match[3])
    if(mask>>BigInt(quotes.length))return []
    return quotes.flatMap((_,i)=>mask&(1n<<BigInt(i))?[i]:[])
  }
  // Legacy text has no identity. Match only earlier public user/assistant words
  // in this loaded transcript; this never grants an author or any permission.
  // A click on such a quote may scroll to matching words, nothing more.
  const normal=(text:string)=>text.replace(/\s+/g,' ').trim()
  const sources=earlier.filter(row=>row.role==='user'||row.role==='assistant').map(row=>normal(row.text))
  return quotes.flatMap((q,i)=>{
    const text=normal(q.text)
    return text && sources.some(source=>source.includes(text) ||
      (text.endsWith('…') && text.length===1000 && source.startsWith(text.slice(0,-1))))?[i]:[]
  })
}

/** Preserve only untouched generated spans. Overlapping edits lose provenance;
 * native undo/redo never turns a newly typed lookalike into an app quote. */
export function editQuoteRanges(before:string,after:string,ranges:readonly QuoteRange[]=[]) {
  if(before===after)return [...ranges]
  let start=0,tail=0
  while(start<before.length && start<after.length && before[start]===after[start])start++
  while(tail<before.length-start && tail<after.length-start && before[before.length-1-tail]===after[after.length-1-tail])tail++
  const end=before.length-tail, shift=after.length-before.length
  return ranges.flatMap(r=>r.end<=start?[r]:r.start>=end?[{...r,start:r.start+shift,end:r.end+shift}]:[])
}
