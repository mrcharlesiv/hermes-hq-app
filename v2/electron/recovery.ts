import { address, belongs, readable, submission, type DeliveryAddress, type DeliveryOwner } from './deliveryOwner'
import { createHash, randomUUID } from 'node:crypto'
import { JsonRpcGatewayError } from '../vendor/hermes/json-rpc-channel'
import type { CanonicalSubmitParams as Params } from '../vendor/hermes/gateway-contract.generated'
import type { Assign } from './transmit'

export type ReplayPort = {
  home?: string
  current(): boolean
  submit(p: Params): Promise<unknown>
}
type Frozen = { version: 1; first: number; address: DeliveryAddress; params: Params; claim?: string }
type Verdict = 'accepted' | 'unknown' | 'offline' | 'exhausted' | undefined
const flights = new Map<string,Promise<Verdict>>()
const horizon = 7 * 86400000 - 60000
export function conflictProof(error: unknown) {
  if (!(error instanceof JsonRpcGatewayError) || error.code !== 4001) return false
  const data = error.data as {reason?: string; field?: string; detail?: string} | undefined
  return data?.reason === 'admission_conflict' && data.field === 'request_id' &&
    data.detail === 'this request id was already admitted with another payload'
}
export function exactReceipt(value: unknown, profile: string, sid: string, id: string, home?: string) {
  const r = value as {ref?: {session_id?:string;profile_id?:string}; input_id?:string; status:string; admission_id:string}
  return r?.ref?.session_id === sid && (r.ref.profile_id === profile || (!!home && r.ref.profile_id === home)) &&
    (r.input_id == null || r.input_id === id) && typeof r.admission_id === 'string' && !!r.admission_id &&
    ['queued','started','terminal'].includes(r.status)
}
import { SealedFile, type VaultCipher } from './continuity'
import type { SendFailure } from '../src/shared/types'
import type { FileGrant, Files } from './files'
import type { Outgoing, RecoveryItem, Receipt } from '../src/shared/types'

export type SendEvidence = RecoveryItem & { after?: number; afterAt?: number; submitted?: string }
type Saved = SendEvidence & {
  // Older clients spread unknown fields into recoveryList. Seal the wire
  // separately so even a downgrade cannot expose model-only context.
  sealedRequest?: string
  linked?: string
  selected?: boolean
  shared?: boolean
  waiting?: boolean
  owner: string
  address?: DeliveryAddress
  grants?: (FileGrant | null)[]
  options?: Pick<
    Outgoing,
    | 'fresh'
    | 'draftTitle'
    | 'project'
    | 'command'
    | 'model'
    | 'queued'
    | 'voice'
    | 'seedThread'
    | 'threadNote'
    | 'page'
    | 'replyTo'
  >
}

export const sendDigest = (value: string) =>
  createHash('sha256').update(value.replace(/\r\n?/g, '\n').trim()).digest('hex')

// Only the main process writes or decrypts the journal. Keep the minimal
// review list separate from attachment capabilities and model-only context.
// Separate windows can hold separate Recovery instances for one journal.
// A replacement window must never recover an upload still owned by main.
const preparingSends = new Map<string, () => void>()
export class Recovery {
  private readonly journal: SealedFile<Saved[]>
  private live = new Set<string>()
  constructor(
    private root: string,
    private cipher: VaultCipher,
    private profilePath: (profile: string) => string | undefined,
    private files?: Pick<Files, 'grant' | 'recover'>,
    private onSaved?: (id: string, profile: string) => void,
    private scope?: DeliveryOwner,
    private linked?: string,
  ) {
    this.journal = new SealedFile(root, cipher, 'unconfirmed')
  }
  private owner(profile: string) {
    const home = this.profilePath(profile.startsWith('room:') ? 'default' : profile)
    if (!home) return
    return createHash('sha256')
      .update(JSON.stringify([home, profile]))
      .digest('hex')
  }
  private peekEntries(): readonly Saved[] {
    const entries = this.journal.peek() ?? []
    if (!Array.isArray(entries)) throw new Error('Cannot read this recovery file.')
    if (this.scope && entries.some(row => this.mine(row) && !row.address)) return this.read()
    return entries
  }
  private read(): Saved[] {
    const entries = this.journal.read()
    if (entries === undefined) return []
    if (!Array.isArray(entries)) throw new Error('Couldn’t read your saved messages.')
    if (this.scope) {
      let changed = false
      for (const row of entries) {
        if (!this.mine(row) || row.address) continue
        // A contradictory older retry flag cannot authorize another submit.
        if (row.failure?.retry && (row.submitted || row.failure.stage !== 'unsent' || !row.failure.token))
          row.failure = { stage: 'unanswered', retry: false }
        row.address = this.route(row)
        changed = true
      }
      if (changed) {
        try { this.journal.save(entries, true) } catch { /* Keep the original file and retry. */ }
      }
    }
    return entries
  }
  private route(row: Saved) {
    return address(this.scope, row, JSON.stringify([row.sid ?? null, row.roomThread ?? null, row.sid ? null : row.id]))
  }
  private mine(row: Saved) {
    return readable(row) && row.linked === this.linked && belongs(this.scope, row) && Array.isArray(row.files) &&
      row.files.every(f => typeof f === 'string') && (row.sid === undefined || typeof row.sid === 'string') &&
      (!row.grants || Array.isArray(row.grants)) && this.owner(row.profile) === row.owner
  }
  // Discovery returns routing evidence only. A live lease and freshly loaded
  // profile are still required by mine(), both to read and to replay.
  static linkedTargets(root:string,cipher:VaultCipher,linked:string,account:string) {
    const rows = new SealedFile<Saved[]>(root,cipher,'unconfirmed').read() ?? []
    const seen = new Set<string>()
    return rows.flatMap(r => {
      if (!readable(r) || r.linked !== linked || r.address?.account !== account || !r.sid) return []
      const key = JSON.stringify([r.profile,r.sid])
      if (seen.has(key) || (r.failure?.stage !== 'unsent' && r.failure?.exhausted)) return []
      seen.add(key) // A paused or refused head also holds its successors.
      const waiting = r.failure?.stage === 'unsent'
      if (waiting ? r.waiting !== true : r.failure?.stage !== 'unanswered') return []
      return [{profile:r.profile,sid:r.sid,id:r.id,selected:r.selected === true,shared:r.shared === true,account,waiting}]
    })
  }
  discover() {
    const {root,cipher,linked,scope} = this
    return () => linked && scope ? Recovery.linkedTargets(root,cipher,linked,scope.account) : []
  }
  // Re-read synchronously at claim and dispatch. A stale copy held by a
  // replacement window cannot recreate an already sent, paused or edited row.
  waitingHead(profile:string,sid:string,id:string) {
    const row = this.read().find(r=>this.mine(r) && r.profile===profile && r.sid===sid &&
      (r.failure?.stage==='unsent' || !r.failure?.exhausted))
    return row?.id===id && row.failure?.stage==='unsent' && row.waiting===true &&
      row.address?.conversation===this.route(row)?.conversation && !row.sealedRequest && !row.submitted
  }
  finishCheck(profile:string,sid:string,id:string) {
    const rows = this.read()
    const row = rows.find(r=>this.mine(r) && r.profile===profile && r.sid===sid && r.id===id)
    if (!row || row.sealedRequest || row.failure?.stage!=='unanswered' || this.active(profile,id)) return
    row.failure.exhausted = true
    this.save(rows)
  }
  // A linked message that has not left yet. `waiting` is unknown to older
  // builds, which see an unsent row that never retries by itself.
  park(profile:string, sid:string, id:string, text:string, grants:FileGrant[], selected = false, shared = false) {
    const owner = this.owner(profile)
    const rows = this.read()
    if (!this.linked || !owner || !sid || rows.some(r => r.profile === profile && r.id === id && this.mine(r)))
      throw Error('This message is already sending.')
    const entry: Saved = {profile,sid,id,text,owner,linked:this.linked,selected,shared,waiting:true,time:Date.now(),grants,
      files:grants.map(g=>g.file.name), failure:{stage:'unsent',retry:false,exhausted:true}}
    entry.address = this.route(entry)
    this.save([...rows,entry])
  }
  // Journal order is sending order. `moved` rows never left and now belong to
  // another login, Bot generation or main session: shown, never sent from here.
  parked(profile:string, sid:string, selected = false) {
    if (!this.linked || !this.scope) return []
    return this.read().flatMap(r => {
      if (!readable(r) || r.linked !== this.linked || r.profile !== profile || !Array.isArray(r.files) ||
          r.address?.gateway !== this.scope!.gateway) return []
      const mine = this.mine(r), unsent = r.failure?.stage === 'unsent'
      const here = mine && r.sid === sid && (r.selected === true) === selected && r.address?.conversation === this.route(r)?.conversation
      if (!here && (!unsent || (mine ? selected || r.selected === true : (r.selected === true) !== selected ||
          (selected && r.sid !== sid)))) return []
      return [{id:r.id,text:r.text,files:r.files,failure:r.failure,waiting:here && unsent && r.waiting === true,
        moved:!here, grants:Array.isArray(r.grants) ? r.grants.filter((g):g is FileGrant=>!!g) : []}]
    })
  }
  /** Ends ('paused', 'refused') or returns ('waiting') the permission to send by itself. */
  hold(profile:string, id:string, state:'paused'|'refused'|'waiting' = 'paused') {
    const rows = this.read()
    const row = rows.find(r => this.mine(r) && r.profile === profile && r.id === id)
    if (!row || (state !== 'refused' && (row.failure?.stage !== 'unsent' || !!row.waiting === (state === 'waiting')))) return
    if (state === 'waiting') row.waiting = true
    else delete row.waiting
    if (state === 'refused') {
      delete row.submitted
      delete row.sealedRequest
      row.failure = {stage:'unsent',retry:false,exhausted:true}
    }
    this.save(rows)
  }
  /** The person removed a message that never left, whoever's login queued it in this window. */
  discard(profile:string, id:string) {
    const rows = this.read()
    const keep = rows.filter(r => !(readable(r) && this.linked && r.linked === this.linked && r.profile === profile &&
      r.id === id && r.failure?.stage === 'unsent' && r.address?.gateway === this.scope?.gateway))
    if (keep.length !== rows.length) this.save(keep)
  }
  journaled() {
    // A malformed journal entry must never authorize draining an overlapping
    // queue copy. Keep both in place until the journal can be read.
    const entries = this.read()
    if (entries.some(row => !readable(row) || (row.linked === this.linked && belongs(this.scope, row) && row.owner === this.owner(row.profile) && !this.mine(row))))
      throw Error('Couldn’t read your saved messages.')
    return new Set(entries.filter(row => this.mine(row) && !this.active(row.profile, row.id))
      .map(row => submission(row.profile, row.id)))
  }
  fileIds() {
    return this.peekEntries().flatMap((entry) => Array.isArray(entry?.grants) ? entry.grants.flatMap(grant => grant?.file?.id ?? []) : [])
  }
  private save(entries: Saved[]) {
    if (!entries.length) this.journal.clear()
    else this.journal.save(entries)
  }
  private key(profile: string, id: string) {
    return JSON.stringify([this.root, this.scope?.gateway, this.scope?.account, profile, id])
  }
  active(profile: string, id: string) {
    const key = this.key(profile, id)
    return this.live.has(key) || preparingSends.has(key)
  }
  private visible() {
    return this.peekEntries().filter((r) => this.mine(r) && !this.active(r.profile, r.id))
  }
  evidence(profile: string, sid: string): SendEvidence[] {
    return this.visible()
      .filter((r) => r.profile === profile && r.sid === sid)
      .map(({ sealedRequest: _sealed, owner: _owner, address: _address, grants: _grants, options: _options, ...row }) => row)
  }
  list(): RecoveryItem[] {
    return this.visible().map(
      ({
        sealedRequest: _sealed, owner: _owner,
        address: _address,
        grants: _grants,
        options: _options,
        after: _after,
        afterAt: _afterAt,
        submitted: _submitted,
        ...row
      }) => row,
    )
  }
  async draft(profile: string, id: string): Promise<Outgoing> {
    const entry = this.visible().find((r) => r.profile === profile && r.id === id)
    if (!entry || entry.cardSource)
      throw Error('This message is no longer available to resend. Check the conversation.')
    const files = await Promise.all(
      entry.files.map(async (name, i) => {
        const grant = entry.grants?.[i]
        if (this.files && grant) return this.files.recover(grant)
        return {
          name,
          id: 'missing:' + id + ':' + i,
          missing: true,
          bytes: 0,
          mime: 'application/octet-stream',
        }
      }),
    )
    if (
      this.active(profile, id) ||
      this.owner(profile) !== entry.owner ||
      !this.visible().some(
        (r) => r.id === id && r.profile === profile && r.time === entry.time && r.sid === entry.sid,
      )
    )
      throw Error('The message changed. Open the original chat again.')
    return {
      ...entry.options,
      ...(entry.failure?.retry && { retryToken: entry.failure.token }),
      profile,
      id,
      text: entry.text,
      sid: entry.sid,
      after: entry.after,
      afterAt: entry.afterAt,
      roomThread: entry.roomThread,
      fresh: !entry.sid && entry.options?.fresh,
      files,
    }
  }
  forget(profile: string) {
    const rows = this.read()
    const keep = rows.filter((row) => !this.mine(row) || row.profile !== profile)
    if (keep.length !== rows.length) this.save(keep)
  }
  dismiss(id: string, profile: string) {
    if (this.active(profile, id)) throw new Error('This message is still being sent.')
    const owner = this.owner(profile)
    const rows = this.read()
    const keep = rows.filter((row) => !this.mine(row) || row.profile !== profile || row.id !== id || !owner || row.owner !== owner)
    if (keep.length !== rows.length) this.save(keep)
  }
  private seal(frozen: Frozen) {
    return this.cipher.encryptString(JSON.stringify(frozen)).toString('base64')
  }
  revoke(profile: string, sid: string, id?: string, holdQueue = false) {
    const rows = this.read()
    let changed = false
    for (const row of rows) {
      if (!readable(row) || !belongs(this.scope,row) || row.owner !== this.owner(profile) || row.profile !== profile ||
          row.sid !== sid || (id && row.id !== id)) continue
      if (!row.sealedRequest) {
        if (row.failure?.stage !== 'unsent') continue
        const cancel = preparingSends.get(this.key(profile,row.id))
        // Stop and Send interrupts the reply, not the queue waiting behind it.
        if (!cancel && !(holdQueue && row.waiting) && !row.failure.retry) continue
        delete row.waiting
        cancel?.()
        row.failure = {stage:'unsent', retry:false, exhausted:true}
      } else {
        delete row.sealedRequest
        row.failure = {stage:'unanswered', retry:false, exhausted:true}
      }
      changed = true
    }
    if (changed) this.save(rows)
  }
  // The persisted nonce fences delayed completions. A fresh process replaces
  // an orphaned nonce, but never changes the original dispatch timestamp.
  async replay(profile: string, sid: string, id: string, port: ReplayPort, last = false): Promise<Verdict> {
    const rows = this.read()
    const matches = (r: Saved) => r.id === id && r.profile === profile && r.sid === sid && this.mine(r)
    const row = rows.find(matches)
    if (!row?.sealedRequest || !row.address || !this.scope || !sid || this.active(profile,id) ||
        row.failure?.stage !== 'unanswered' || row.failure.retry || row.admission) return
    const key = this.key(profile,id)
    const existing = flights.get(key)
    if (existing) return existing
    const frozen: Frozen = JSON.parse(this.cipher.decryptString(Buffer.from(row.sealedRequest,'base64')))
    const p = frozen.params
    const expired = () => !Number.isSafeInteger(frozen.first) || Date.now() < frozen.first || Date.now()-frozen.first >= horizon
    const expire = () => { this.revoke(profile,sid,id); return 'exhausted' as const }
    if (frozen.version !== 1 || JSON.stringify(row.address) !== JSON.stringify(this.route(row)) ||
        JSON.stringify(row.address) !== JSON.stringify(frozen.address) || expired() ||
        p?.session_id !== sid || p.input_id !== id || (p.profile && p.profile !== profile) ||
        row.submitted !== sendDigest(p.text) || (p.attachments?.length ?? 0) !== row.files.length ||
        p.attachments?.some(a => !a.path || !a.mime)) return expire()
    if (!port.current()) return 'offline'
    frozen.claim = randomUUID()
    const claim = row.sealedRequest = this.seal(frozen)
    this.save(rows)
    const held = () => this.read().some(r => matches(r) && r.sealedRequest === claim &&
      JSON.stringify(r.address) === JSON.stringify(frozen.address))
    const attempt = async (): Promise<Verdict> => {
      // Never reconstruct attachments from renderer data. This only reuses
      // explicit authority paths, never a draft upload or a text reference.
      for (const [i, attachment] of (p.attachments ?? []).entries()) {
        const grant = row.grants?.[i]
        if (!this.files || !grant || grant.reference || grant.file.mime !== attachment.mime) return expire()
        const file = await this.files.recover(grant).catch(() => undefined)
        if (!held()) return 'exhausted'
        if (!port.current()) return 'offline'
        if (!file || file.missing || file.mime !== attachment.mime || file.id !== grant.file.id) return expire()
      }
      if (!held()) return 'exhausted'
      if (!port.current()) return 'offline'
      if (expired()) return expire()
      let proved = false
      try {
        proved = exactReceipt(await port.submit(p),profile,sid,id,port.home)
      } catch (error) { proved = conflictProof(error) }
      if (proved) return this.consume(row,claim) ? 'accepted' : 'exhausted'
      if (!held()) return 'exhausted'
      if (!port.current()) return 'offline'
      return last || expired() ? expire() : 'unknown'
    }
    const flight = Promise.resolve().then(attempt).finally(() => flights.delete(key))
    flights.set(key,flight)
    return flight
  }
  // An answer may outlive its login or socket. Match the precise original
  // ciphertext and address, never the active owner or a replacement claim.
  private consume(row: Saved, claim: string) {
    const rows = this.journal.read() ?? []
    const keep = rows.filter(r => !(r.sealedRequest === claim && r.owner === row.owner &&
      r.linked === row.linked && JSON.stringify(r.address) === JSON.stringify(row.address)))
    if (keep.length === rows.length) return false
    this.save(keep)
    return true
  }
  async track<T extends Partial<Receipt> & { accepted?: boolean }>(
    payload: Outgoing,
    deliver: (assigned: Assign) => Promise<T>,
    warn: () => void,
    preparing?: () => SendFailure,
    parked = false,
  ): Promise<T> {
    const { id, profile, text, sid, files } = payload
    if (this.active(profile, id)) throw new Error('This message is already sending.')
    if (parked && (!sid || !this.waitingHead(profile,sid,id))) throw Error('This message is no longer waiting.')
    const owner = this.owner(profile)
    if (preparing && this.scope && this.read().some(r => this.mine(r) && r.profile === profile &&
        r.id === id && (r.sealedRequest || r.failure?.stage === 'unanswered')))
      throw Error('This message is already sending.')
    const entry: Saved = {
      id,
      profile,
      owner: owner || '',
      linked: this.linked,
      text,
      sid,
      roomThread: payload.roomThread,
      cardSource: payload.cardSource,
      time: Date.now(),
      files: files.map((f) => f.name),
      grants: files.map((f) => {
        // Only a capability already issued by Files can enter the journal.
        // Renderer-supplied paths are never trusted or replayed.
        try {
          return this.files?.grant(f.id) ?? null
        } catch {
          return null
        }
      }),
      after: payload.after,
      afterAt: payload.afterAt,
      options: payload.cardSource
        ? undefined
        : {
            fresh: payload.fresh,
            draftTitle: payload.draftTitle,
            project: payload.project,
            model: payload.model,
            command: payload.command,
            queued: payload.queued,
            voice: payload.voice,
            seedThread: payload.seedThread,
            threadNote: payload.threadNote,
            page: payload.page,
            replyTo: payload.replyTo,
          },
    }
    let secured = false
    let written = false
    const change = (remove = false) => {
      written = false
      // A storage failure must never turn a successful delivery into a retry.
      try {
        if (!owner || owner !== this.owner(profile) || !this.cipher.isEncryptionAvailable()) return warn()
        const all = this.read()
        const previous = all.find((row) => this.mine(row) && row.profile === profile && row.id === id && row.owner === owner)
        entry.sid ??= previous?.sid
        entry.shared = previous?.shared
        entry.selected = previous?.selected
        // Still waiting until the dispatch boundary; a quit during an upload sends it once later.
        entry.waiting = previous?.waiting && entry.failure?.stage === 'unsent' ? true : undefined
        if (previous && previous.sid === entry.sid && previous.text === entry.text) {
          entry.admission ||= previous.admission
          entry.submitted ??= previous.submitted
          entry.after ??= previous.after
          entry.afterAt ??= previous.afterAt
          entry.time = previous.time
        }
        entry.address = this.route(entry)
        const old = all.filter((r) => r !== previous)
        if (!remove) old.splice(previous ? all.indexOf(previous) : old.length,0,entry)
        this.save(old)
        written = true
        // Project and working-folder checks can reject creation before a chat
        // exists. Until a session is assigned, keep the original draft too.
        if (!remove && !secured && entry.sid && entry.grants?.every(Boolean)) {
          secured = true
          this.onSaved?.(id, profile)
        }
      } catch {
        warn()
      }
    }
    const key = this.key(profile, id)
    let cancelled = false
    if (preparing) preparingSends.set(key, () => { cancelled = true })
    this.live.add(key)
    try {
      // Until an assigned session exists, never recreate one automatically.
      // Claim the previous token synchronously. An interrupted attempt is
      // retryable only before the persisted dispatch boundary below.
      if (preparing) entry.failure = preparing()
      change()
      let armed = written && !!entry.failure?.retry
      if (!written && (payload.retryToken || payload.outbox)) throw Error('Cannot safely resume sending.')
      let first: number | undefined
      const result = await deliver((assigned, submitted, exact) => {
        if (cancelled || (parked && !entry.submitted &&
            (assigned !== sid || !this.waitingHead(profile,assigned,id)))) throw Error('This message is no longer waiting.')
        const digest = submitted === undefined ? undefined : sendDigest(submitted)
        if (exact || entry.sid !== assigned || (digest && entry.submitted !== digest)) {
          if (entry.sid !== assigned) entry.admission = undefined
          entry.submitted = digest
          entry.sid = assigned
          if (preparing) entry.failure = digest ? { stage: 'unanswered', retry: false } : preparing()
          if (exact && preparing && this.scope) {
            if (!assigned || !id || exact.session_id !== assigned || exact.input_id !== id || exact.text !== submitted)
              throw Error('Cannot safely save delivery progress.')
            if (entry.sealedRequest && !this.read().some(r => this.mine(r) && r.id === id &&
                r.profile === profile && r.sealedRequest === entry.sealedRequest))
              throw Error('This message is no longer waiting.')
            first ??= Date.now()
            entry.sealedRequest = this.seal({version:1,first,address:this.route(entry)!,params:exact})
          }
          change()
          if ((armed || entry.sealedRequest) && !written) throw Error('Cannot safely save delivery progress.')
          armed = written && !!entry.failure?.retry
        }
      })
      if (cancelled) {
        if (result.failure) result.failure = {stage:'unsent', retry:false, exhausted:true}
        return result
      }
      if (entry.sealedRequest && result.confirmed) {
        try { this.consume(entry,entry.sealedRequest) } catch { warn() }
        return result
      }
      if (entry.sealedRequest && !this.read().some(r => this.mine(r) && r.id === id && r.profile === profile &&
          r.sealedRequest === entry.sealedRequest)) return result
      if (result.failure || result.status === 'unknown' || result.accepted === false) {
        if (result.failure?.stage !== 'unanswered' || result.run) delete entry.sealedRequest
        entry.sid = result.sid || entry.sid
        entry.admission = result.run
        entry.failure = result.failure
        change()
        if (result.failure?.retry && !written) result.failure = { ...result.failure, retry: false, token: undefined }
      } else change(true)
      return result
    } catch (error) {
      // A definitive refusal releases the decision. A lost transport may have
      // committed and must keep the review copy until reconciliation.
      if (
        payload.cardSource &&
        !/time.*out|connection|closed|network|socket|disconnected|transport/i.test(String(error))
      )
        change(true)
      throw error
    } finally {
      this.live.delete(key)
      if (preparing) preparingSends.delete(key)
    }
  }
}
