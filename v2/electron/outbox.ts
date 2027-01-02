import { address, belongs, readable, submission, type DeliveryAddress, type DeliveryOwner } from './deliveryOwner'
import { createHash } from 'node:crypto'
import { SealedFile, type VaultCipher } from './continuity'
import type { FileGrant, Files } from './files'
import { unsent } from '../src/shared/unsent'
import { draftKeyOK, validDraftRef } from '../src/shared/continuity'
import { maxChatFiles } from '../src/shared/attachmentLimit'
import { validReply } from '../src/shared/replyTo'
import type { OutboxItem, OutboxRequest } from '../src/shared/outbox'
import type { Outgoing } from '../src/shared/types'

type Saved = Omit<OutboxItem, 'files' | 'paused'> & {
  owner: string
  waiting?: string
  address?: DeliveryAddress
  grants: FileGrant[]
  options: Pick<Outgoing, 'roomThread' | 'fresh' | 'draftTitle' | 'model' | 'seedThread' | 'replyTo' | 'mode'>
}
type State = {
  /** The last verified home of each Bot, so a message can wait before the roster loads. */
  owners: Record<string, string>
  items: Saved[]
}
export const outboxFile = 'outbox'
const maxItems = 100
const maxText = 256 * 1024
const gone = 'This queued message was already sent or removed.'
const clip = (value: unknown, limit: number) =>
  typeof value === 'string' && value && value.length <= limit && !/[\u0000-\u001f]/.test(value)
    ? value
    : undefined
const words = (value: unknown) => {
  if (typeof value !== 'string' || value.length > maxText)
    throw Error('This message is too long to queue. Keep the draft and reconnect to send it.')
  return value
}

// Messages typed while a chat cannot send wait here, in order. One leaves only
// when the recovery journal has taken it, so a crash can neither drop it nor
// send it twice. Only permission for the original stored conversation survives a quit.
export class Outbox {
  private readonly file: SealedFile<State>
  private readonly active = new Set<string>()
  private roster = new Set<string>()
  constructor(
    root: string,
    cipher: VaultCipher,
    private home: (profile: string) => string | undefined,
    private files: Pick<Files, 'draftGrant' | 'recover'>,
    private journaled: () => ReadonlySet<string> = () => new Set(),
    private scope?: DeliveryOwner,
    private hermes = true,
  ) {
    this.file = new SealedFile(root, cipher, outboxFile)
  }
  private peekState(): Readonly<State> {
    const saved = this.file.peek()
    if (saved === undefined) return { owners: {}, items: [] }
    if (!Array.isArray(saved?.items) || Array.isArray(saved.owners) || typeof saved.owners !== 'object' || !saved.owners)
      throw Error('Could not read the queued messages.')
    // Migrate on the mutable path only, never by editing a shared snapshot.
    if (this.scope && saved.items.some(row => readable(row) && belongs(this.scope, row) &&
        (!validDraftRef(row) || row.address?.conversation !== this.route(row)))) return this.read()
    return saved
  }
  private read(): State {
    const saved = this.file.read()
    if (saved === undefined) return { owners: {}, items: [] }
    if (!Array.isArray(saved?.items) || Array.isArray(saved.owners) || typeof saved.owners !== 'object' || !saved.owners)
      throw Error('Could not read the queued messages.')
    if (this.scope) {
      let changed = false
      // A release move spreads unknown fields while assigning a real sid.
      // Its stale draft alias cannot invalidate the assigned submission.
      for (const row of saved.items) {
        if (row?.localKey && row.requested && row.key === row.profile + '::' + row.requested &&
            readable(row) && belongs(this.scope,row) && !validDraftRef(row)) {
          delete row.localKey
          changed = true
        }
      }
      for (const row of this.own(saved)) {
        const route = this.route(row)
        if (row.address?.conversation === route) continue
        delete row.waiting
        row.address = address(this.scope, row, route)
        changed = true
      }
      if (changed) {
        try { this.file.save(saved, true) } catch { /* Read in place, retry next time. */ }
      }
    }
    return saved
  }
  private route(row: Pick<Saved, 'key' | 'profile' | 'id' | 'localKey'>) {
    const key = row.localKey ?? row.key
    if (unsent(key)?.id) return JSON.stringify([key.slice(row.profile.length + 2), null])
    const suffix = row.key.slice(row.profile.length + 2)
    // Never split an ambiguous release reply suffix into guessed parent IDs.
    return JSON.stringify([suffix, /^(draft|reply)-/.test(suffix) ? row.id : null])
  }
  // Older releases may retain unknown fields when editing a row. Bind its
  // permission to the actual words, files, identity and stored conversation.
  private mark({waiting: _, ...row}: Saved) {
    if (!this.hermes || !this.scope || !row.session || !row.address || row.options.fresh ||
        row.options.roomThread || row.text.trimStart().startsWith('/') ||
        row.key !== row.profile+'::'+(row.requested ?? '') || (row.requested && row.requested !== row.session)) return
    return createHash('sha256').update(JSON.stringify(row)).digest('hex')
  }
  private awake(row: Saved) {
    const active = this.active.has(this.ticket(row))
    if (!row.session) return active
    return !!row.waiting && row.waiting === this.mark(row) &&
      (active || (this.roster.has(row.profile) && !!this.home(row.profile)))
  }
  private slot(profile: string) {
    return this.scope ? JSON.stringify([this.scope.gateway, this.scope.account, profile]) : profile
  }
  private remember(owners: State['owners'], profile: string, owner: string) {
    owners[this.slot(profile)] = owner
    if (!this.scope || this.scope.adopt) owners[profile] = owner
  }
  private ticket(row: Pick<Saved, 'profile' | 'id'>) {
    return this.scope ? submission(row.profile, row.id) : row.id
  }
  private owner(state: Readonly<State>, profile: string) {
    const home = this.home(profile)
    if (home)
      return createHash('sha256')
        .update(JSON.stringify([home, profile]))
        .digest('hex')
    const slot = this.slot(profile)
    if (Object.hasOwn(state.owners, slot)) return state.owners[slot]
    if (this.scope?.adopt && Object.hasOwn(state.owners, profile)) return state.owners[profile]
  }
  private own(state: Readonly<State>) {
    return state.items.filter((item) => readable(item) && belongs(this.scope, item) &&
      validDraftRef(item) && item.options && typeof item.options === 'object' &&
      Array.isArray(item.grants) && item.grants.every(g => typeof g?.file?.name === 'string') &&
      item.owner === this.owner(state, item.profile))
  }
  /** Remember who owns each Bot while the roster is verified. Without it, a cold offline start could not queue. */
  note(profiles: Iterable<string>) {
    const state = this.read()
    const owners = { ...state.owners }
    this.roster = new Set(profiles)
    let ownersChanged = false
    for (const profile of this.roster) if (this.home(profile)) {
      const owner = this.owner(state, profile)!
      if (owners[this.slot(profile)] !== owner || (this.scope?.adopt && owners[profile] !== owner)) {
        this.remember(owners, profile, owner)
        ownersChanged = true
      }
    }
    // A crash between the journal and the handoff leaves a copy here. The journal decides what happened to it.
    const journal = state.items.length ? this.journaled() : new Set<string>()
    const mine = new Set(this.own(state))
    const items = state.items.filter((item) => !mine.has(item) || !journal.has(this.ticket(item)))
    if (items.length !== state.items.length) this.file.save({ ...state, owners, items })
    else if (ownersChanged) {
      try { this.file.save({ ...state, owners, items }) } catch (error) {
        // Refreshing a roster hint cannot hide the existing queue on ENOSPC.
        if (!items.length) throw error
      }
    }
  }
  // Stop may arrive before the first renderer list, or from another window.
  stop(profile: string, session: string) {
    const state = this.read()
    const rows = this.own(state).filter(row => row.profile === profile && row.session === session && row.waiting)
    if (!rows.length) return
    for (const row of rows) delete row.waiting
    this.file.save(state)
  }
  fileIds() {
    return this.peekState().items.flatMap((item) => Array.isArray(item?.grants) ? item.grants.flatMap(g => g?.file?.id ?? []) : [])
  }
  list(): OutboxItem[] {
    const items = this.own(this.peekState())
    if (!items.length) return []
    const journal = this.journaled()
    return items
      .filter((item) => !journal.has(this.ticket(item)))
      .map(row => {
        const {owner, address, waiting, grants, options, ...item} = row
        return {...item, files: grants.map(grant => grant.file.name), paused: !this.awake(row)}
      })
  }
  perform(q: OutboxRequest): OutboxItem[] {
    if ('key' in q && !validDraftRef(q)) throw Error('Choose a valid chat.')
    if (q.action === 'list') {
      if (Array.isArray(q.profiles)) this.note(q.profiles.filter((p) => typeof p === 'string').slice(0, 500))
      return this.list()
    }
    if (q.action === 'add') this.add(q)
    else if (q.action === 'pause' || q.action === 'resume') {
      const state = this.read()
      const rows = this.own(state).filter(r=>r.profile===q.profile && (q.id === undefined || q.id === r.id) && (r.localKey ? r.localKey === (q.localKey ?? q.key) : r.key === q.key))
      for (const row of rows) {
        if (q.action==='resume') {
          if (row.session && q.session) row.session = clip(q.session,512) ?? row.session
          row.waiting = this.mark(row)
        } else delete row.waiting
      }
      if (rows.some(row=>row.session)) this.file.save(state)
      for (const item of rows) {
        if (q.action === 'resume') this.active.add(this.ticket(item))
        else this.active.delete(this.ticket(item))
      }
    } else {
      const state = this.read()
      const mine = new Set(this.own(state))
      if (q.action === 'move') {
        if (!draftKeyOK(q.to, q.profile)) throw Error('Choose a valid chat.')
        const requested = q.to.slice(q.profile.length + 2) || undefined
        this.file.save({
          ...state,
          items: state.items.map((item) =>
            mine.has(item) && item.profile === q.profile && (item.localKey ? item.localKey === (q.localKey ?? q.key) : item.key === q.key)
              ? {
                  ...item,
                  key: q.to, localKey: undefined,
                  waiting: undefined,
                  session: undefined,
                  address: address(this.scope, item, this.route({ ...item, key: q.to, localKey: undefined })),
                  requested,
                  project: undefined,
                  options: { ...item.options, fresh: undefined, draftTitle: undefined },
                }
              : item,
          ),
        })
      } else {
        const found = state.items.find(
          (item) => mine.has(item) && item.id === q.id && item.profile === q.profile,
        )
        if (q.action === 'edit') {
          if (!found) throw Error(gone)
          const text = words(q.text).trim()
          if (!text && !found.grants.length) throw Error('Enter a message before saving.')
          this.file.save({
            ...state,
            items: state.items.map((item) => (item === found ? { ...item, text, waiting: undefined } : item)),
          })
        } else if (q.action === 'first') {
          if (!found) throw Error(gone)
          const ahead = state.items.find(
            (item) => mine.has(item) && item.profile === found.profile && item.key === found.key,
          )!
          if (ahead !== found)
            this.file.save({
              ...state,
              items: state.items.flatMap((item) =>
                item === ahead ? [found, item] : item === found ? [] : [item],
              ),
            })
        } else if (q.action === 'remove') {
          if (found) this.drop(state, found)
        } else throw Error('Unknown queue action.')
      }
    }
    return this.list()
  }
  private drop(state: State, found: Saved) {
    this.file.save({ ...state, items: state.items.filter((item) => item !== found) })
    this.active.delete(this.ticket(found))
  }
  private add(q: Extract<OutboxRequest, { action: 'add' }>) {
    if (!clip(q.id, 128) || !draftKeyOK(q.key, q.profile) || q.profile.startsWith('room:'))
      throw Error('Choose a valid chat.')
    if (!Array.isArray(q.files) || q.files.length > maxChatFiles) throw Error('Choose fewer attachments.')
    const text = words(q.text).trim()
    if (!text && !q.files.length) throw Error('Enter a message before sending.')
    const state = this.read()
    const owner = this.owner(state, q.profile)
    if (!owner) throw Error('Reconnect before sending. Your draft is saved.')
    if (state.items.some((item) => item?.id === q.id)) throw Error('This message is already queued.')
    if (state.items.length >= maxItems)
      throw Error('Too many messages are queued. Reconnect or cancel one first.')
    const project =
      q.project && clip(q.project.id, 512) && typeof q.project.name === 'string' ? q.project : undefined
    const owners = { ...state.owners }
    this.remember(owners, q.profile, owner)
    const item: Saved = {
      id: q.id,
      address: address(this.scope, q, this.route(q)),
      profile: q.profile,
      key: q.key, localKey: q.localKey,
      requested: clip(q.requested, 512),
      project: project && {
        id: project.id,
        name: project.name.slice(0, 512),
        key: project.key,
        ...(project.folder === true && { folder: true }),
      },
      owner,
      text,
      time: Date.now(),
      // Only access that Files already issued can be saved. A path from the renderer is never trusted.
      grants: q.files.map((id) => this.files.draftGrant(id)),
      options: {
        roomThread: clip(q.roomThread, 512),
        fresh: q.fresh === true || undefined,
        draftTitle: clip(q.draftTitle, 512),
        model: q.model,
        // Preserve Auto guidance, never a live correction target from an earlier turn.
        mode: q.mode === 'auto' ? 'auto' : undefined,
        seedThread: q.seedThread === true || undefined,
        replyTo: validReply(q.replyTo),
      },
      session: clip(q.session,512),
    }
    item.waiting = this.mark(item)
    if (!item.waiting) delete item.session
    this.file.save({ ...state, owners, items: [...state.items,item] })
    this.active.add(this.ticket(q))
  }
  private find(profile: string, id: string) {
    const state = this.peekState()
    const item = this.own(state).find((row) => row.id === id && row.profile === profile)
    if (!item || this.journaled().has(this.ticket(item))) throw Error(gone)
    return { state, item }
  }
  async draft({ profile, id }: { profile: string; id: string }): Promise<Outgoing> {
    const { item } = this.find(profile, id)
    const files = await Promise.all(item.grants.map((grant) => this.files.recover(grant)))
    if (JSON.stringify(this.find(profile, id).item) !== JSON.stringify(item)) throw Error('The queued message changed.')
    return { ...item.options, project: item.project, profile, id, text: item.text, files, outbox: true }
  }
  /** Check before the journal opens an entry, so a second send of the same message leaves no trace. */
  expect(q: Pick<Outgoing, 'profile' | 'id' | 'outbox' | 'sid' | 'text'>) {
    if (!q.outbox) return
    const {state,item} = this.find(q.profile, q.id)
    if (!item.session) return
    if (!this.awake(item) || !this.home(item.profile) || item.text !== q.text ||
        this.own(state).find(r=>r.key===item.key) !== item) throw Error(gone)
    const pause = () => this.perform({action:'pause', profile:item.profile, key:item.key})
    if (q.sid !== item.session) {
      pause()
      throw Error('The chat changed. Review the queued message.')
    }
    return pause
  }
  /** The journal owns the message from here. A removal that cannot be saved stops the send. */
  handoff(q: Pick<Outgoing, 'profile' | 'id' | 'outbox'>) {
    if (!q.outbox) return
    const state = this.read()
    const found = this.own(state).find((item) => item.id === q.id && item.profile === q.profile)
    if (!found) throw Error(gone)
    this.drop(state, found)
  }
  forget(profile: string) {
    const state = this.read()
    const owners = { ...state.owners }
    delete owners[this.slot(profile)]
    if (!this.scope || this.scope.adopt) delete owners[profile]
    const mine = new Set(this.own(state))
    const items = state.items.filter((item) => !mine.has(item) || item.profile !== profile)
    if (Object.keys(owners).length !== Object.keys(state.owners).length || items.length !== state.items.length) this.file.save({ ...state, owners, items })
  }
}
