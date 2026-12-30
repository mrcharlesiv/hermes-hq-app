import { createHash } from 'node:crypto'
import { GatewayTransportError } from '../vendor/hermes/gateway-failure'
import type { CanonicalPendingAdmission, GroupsLogResult, GroupsStateResult, PromptReceiptResult, StoredTranscriptRow } from '../vendor/hermes/gateway-contract.generated'
import { readTranscriptPage } from './transcriptPage'
import { millis,record,string } from '../src/shared/identity'
import type { DeliveryReview } from '../src/shared/types'
import type { AppGroups } from './appGroups'
import type { Hermes } from './gateway'
import { type Recovery, type SendEvidence, sendDigest } from './recovery'

function sameAdmission(entry:SendEvidence,receipt:PromptReceiptResult){
  return !!entry.admission && receipt?.admission_id===entry.admission &&
    receipt.ref?.session_id===entry.sid && (!receipt.ref.profile_id || receipt.ref.profile_id===entry.profile)
}
function uncertainSteer(receipt: PromptReceiptResult) {
  return receipt.status === 'terminal' && receipt.outcome === 'interrupted' &&
    receipt.steer_evidence != null && receipt.steer_evidence !== 'consumed'
}
/** A cancelled request is not evidence that the Bot processed the message. */
export function acknowledged(entry:SendEvidence,receipt:PromptReceiptResult){
  return sameAdmission(entry,receipt) && !uncertainSteer(receipt) &&
    (receipt.status==='queued'||receipt.status==='started'||(receipt.status==='terminal' &&
      !['cancelled','canceled','rejected','expired','superseded','replaced'].includes(receipt.outcome??'')))
}

// The same short message may occur many times. Ignore copied rows from
// compaction and never retire two recovery entries based on a single echo.
export function delivered(entries:SendEvidence[],rows:StoredTranscriptRow[],doubtful=new Set<string>()){
  const accepted=new Set<string>()
  for(const row of rows){
    const n=row.row_id
    if(row.role!=='user'||row.display_kind==='hidden'||row.display_kind==='internal'||
      row.row_kind==='compaction'||row.truncated||row.archived||record(row.display_metadata).model_only||
      !Number.isSafeInteger(n)||n==null||n<=0)continue
    // The gateway may store a send's ID on the row or in its display metadata,
    // and one row holds several IDs when it joined queued sends into one turn.
    const meta=record(row.display_metadata)
    const inputs=[row.input_id,row.submission_id,meta.submission_id,meta.input_id,
      ...(Array.isArray(meta.submission_ids)?meta.submission_ids:[])].map(string).filter(Boolean)
    const admission=string(row.admission_id)
    const body=string(row.text)||string(row.content)
    const digest=body&&sendDigest(body)
    for(const entry of entries){
      if(inputs.length||admission){
        if (inputs.length && !inputs.includes(entry.id)) continue
        if (admission && entry.admission && admission !== entry.admission) continue
        if (inputs.length || admission === entry.admission) accepted.add(entry.id)
        continue
      }
      // Equal words are never proof, including journals written before stage evidence.
      if(digest === (entry.submitted ?? sendDigest(entry.text))) doubtful.add(entry.id)
    }
  }
  return accepted
}

class IncompleteHistory extends Error {}

export class Delivery{
  constructor(private journal:Recovery,private hermes:Pick<Hermes,'client'>,private rooms:Pick<AppGroups,'rpc'>,private current = () => true){}
  private requireOwner() { if (!this.current()) throw Error('Reopen the original gateway. The account changed.') }
  // Reuse the snapshot already obtained by open. prompt.receipt requires
  // an admission, not a submission ID. Do not start a second subscription.
  private pending = new Map<string, { client: ReturnType<Hermes['client']>; ids: Map<string, string> }>()
  cancel(profile:string, sid:string, admission:unknown) {
    const snapshot = this.pending.get(JSON.stringify([profile,sid]))
    const input = snapshot && [...snapshot.ids].find(([,id])=>id === admission)?.[0]
    if (input) this.journal.revoke(profile,sid,input)
  }
  observe(profile: string, sid: string, rows: CanonicalPendingAdmission[]) {
    const key = JSON.stringify([profile, sid])
    this.pending.delete(key)
    const ids = new Map<string, string>()
    for (const row of rows) {
      if (row.input_id && row.admission_id && row.ref?.session_id === sid &&
          (!row.ref.profile_id || row.ref.profile_id === profile) && !row.steering)
        ids.set(row.input_id, row.admission_id)
    }
    if (ids.size) this.pending.set(key, { client: this.hermes.client(profile), ids })
    if (this.pending.size > 64) this.pending.delete(this.pending.keys().next().value!)
  }
  private async matches(profile:string,sid:string,entries:SendEvidence[],only?:string){
    const manual = !!only
    const result=new Set<string>()
    if(profile.startsWith('room:')){
      if(profile!=='room:'+sid)throw Error('Choose the original group.')
      const owner = this.hermes.client('default')
      const checkOwner = () => { this.requireOwner(); if (this.hermes.client('default') !== owner) throw Error('The group connection changed.') }
      const state=await this.rooms.rpc('default','groups.state',{room_id:sid}) as GroupsStateResult
      checkOwner()
      if(state.room?.room_id!==sid||state.room.disbanded_at)throw Error('This group is no longer available.')
      let until=state.room.latest_seq??0
      for(let i=0;i<(manual?25:1);i++){
        const since_seq=Math.max(0,until-180)
        const log=await this.rooms.rpc('default','groups.log',{room_id:sid,since_seq,limit:180}) as GroupsLogResult
        checkOwner()
        for(const e of log.events){
          if((!e.room_id||e.room_id===sid)&&e.actor?.kind==='user'&&['message.user','message'].includes(e.kind)) {
            // Hosted rooms namespace the retry key; app-run rooms retain it verbatim.
            // This is the core's user_event_id, not a match on message text.
            for (const entry of entries) if (e.event_id === entry.id ||
              e.event_id === 'user:' + createHash('sha256').update(entry.id).digest('hex')) result.add(entry.id)
          }
        }
        if(!since_seq||result.size===entries.length||only&&result.has(only))return result
        until=since_seq
      }
      if (manual) throw new IncompleteHistory()
      return result
    }
    const client=this.hermes.client(profile)
    const snap = this.pending.get(JSON.stringify([profile, sid]))
    if (snap?.client === client) entries = entries.map(e => e.admission || !e.failure
      ? e : { ...e, admission: snap.ids.get(e.id) })
    return Delivery.confirm(this.hermes, profile, sid, entries, only, this.current)
  }
  static async confirm(hermes: Pick<Hermes,'client'>, profile:string, sid:string, entries:SendEvidence[], only?:string, current = () => true) {
    if (!current()) throw Error('Reopen the original gateway. The account changed.')
    const client=hermes.client(profile), result=new Set<string>()
    const check = () => {
      if (!current() || hermes.client(profile) !== client) throw Error('The connection changed. We couldn’t tell whether your message arrived.')
    }
    const uncertain = new Set<string>()
    for(const item of entries){
      check()
      if(!item.admission)continue
      try{
        const ack=await client.request<PromptReceiptResult>('prompt.receipt',{session_id:sid,admission_id:item.admission})
        if(acknowledged(item,ack))result.add(item.id)
        else if(sameAdmission(item,ack) && uncertainSteer(ack))uncertain.add(item.id)
      }catch(error){
        if(error instanceof GatewayTransportError)throw error
        // An expired receipt can still have a stored turn.
      }
    }
    check()
    // A stored input can precede an interrupted steer. Its echo cannot prove consumption.
    if(only && uncertain.has(only))throw new IncompleteHistory()
    if(uncertain.size)entries=entries.filter(item=>!uncertain.has(item.id))
    if(result.size===entries.length||only&&result.has(only))return result
    const cursors=new Set<string>()
    let cursor:string|undefined
    let complete = false
    const doubtful = new Set<string>()
    // A long reply can push the original prompt off the first page before
    // reconnect. Walk up to 25 pages, stopping early at rows already visible
    // or once every timestamped row on a page is safely older than every entry.
    const DELIVERY_TIME_GRACE_MS = 5 * 60_000
    const AFTER_AT_GRACE_MS = 5_000
    const pages = entries.every(e => e.failure) ? 2 : 25
    for(let i=0;i<pages;i++){
      check()
      const history=await readTranscriptPage(client,sid,120,cursor)
      check()
      if(history.session_id!==sid)throw Error('The chat changed. We couldn’t tell whether your message arrived.')
      if(history.reset||history.available===false)break
      for(const id of delivered(entries,history.rows,doubtful))result.add(id)
      const oldest = history.rows.reduce((min, { row_id }) =>
        row_id != null && row_id > 0 ? Math.min(min, row_id) : min, Infinity)
      const newestTime = history.rows.reduce((max, { row_id, timestamp }) => {
        if (row_id == null || row_id <= 0) return max
        const at = millis(timestamp)
        return at > 0 ? Math.max(max, at) : max
      }, 0)
      complete = !history.next_cursor || entries.every(e =>
        (only && e.id !== only) ||
        result.has(e.id) ||
        (e.after !== undefined && oldest <= e.after) ||
        (newestTime > 0 && (
          e.afterAt !== undefined
            ? newestTime < e.afterAt - AFTER_AT_GRACE_MS
            : !only && e.time > 0 && newestTime < e.time - DELIVERY_TIME_GRACE_MS
        )))
      if (complete || !history.next_cursor || cursors.has(history.next_cursor)) break
      cursor=history.next_cursor
      cursors.add(cursor)
    }
    check()
    if (only && (!complete || (doubtful.has(only) && !result.has(only)))) throw new IncompleteHistory()
    return result
  }
  async review(profile:string,sid:string,only?:string):Promise<DeliveryReview>{
    this.requireOwner()
    const review:DeliveryReview={accepted:[],waiting:[]}
    if(!sid)return review
    const entries=this.journal.evidence(profile,sid)
    if(!entries.length)return review
    const possible = entries.filter(e => !e.failure || e.failure.stage === 'unanswered')
    // Never use a different pending message to justify a history read.
    if (only && !possible.some(e => e.id === only)) return review
    const matched = !possible.length ? new Set<string>() : await this.matches(profile,sid,possible,only).catch((error)=>{
      if(only)throw error
      return new Set<string>()
    })
    this.requireOwner()
    const now=this.journal.evidence(profile,sid)
    for(const entry of entries){
      const {id,time,admission,cardSource}=entry
      if(only&&id!==only)continue
      if(!now.some(item=>item.id===id&&item.profile===entry.profile&&item.sid===entry.sid&&item.time===time&&item.admission===admission&&item.submitted===entry.submitted))continue
      if(matched.has(id)){
        this.journal.dismiss(id,profile)
        review.accepted.push(id)
      }else if(!cardSource&&!only){
        const payload=await this.journal.draft(profile,id)
        const failure = entry.failure && payload.files.some(f => f.missing) ? { ...entry.failure, retry: false } : entry.failure
        review.waiting.push({payload,time,admission,...(failure && { failure })})
      }
    }
    return review
  }
  async check(profile:string,id:string):Promise<'accepted'|'unconfirmed'|'uncertain'> {
    this.requireOwner()
    const item=this.journal.list().find(row=>row.profile===profile&&row.id===id)
    if(!item?.sid)return 'uncertain'
    try {
      const result=await this.review(profile,item.sid,id)
      if(result.accepted.includes(id))return 'accepted'
      return this.journal.evidence(profile,item.sid).some(e => e.id === id && e.time === item.time)
        ? 'unconfirmed' : 'uncertain'
    } catch (error) {
      if (error instanceof IncompleteHistory) return 'uncertain'
      throw error
    }
  }
}
