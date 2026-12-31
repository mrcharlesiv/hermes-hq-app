import { previewReason, type PreviewReason } from './previewNotes'
import type { GatewayClient } from '../vendor/hermes/node/gateway-client'
import type { InboxListResult } from '../vendor/hermes/gateway-contract.generated'
import { readTranscriptPage, dashboardTranscriptPage } from './transcriptPage'
import type { GatewayHttp } from './gatewayHttp'
import { PeerUnread } from './peerUnread'
import { botRowPreview, quietPreview } from '../src/shared/chatPreview'
import { isHeadMirror } from '../src/shared/identity'
import type { Bot, WaitingChats } from '../src/shared/types'
import {
  closedPreview,
  closedRooms,
  extraTime,
  mainActivity,
  roomCache,
  savedOrder,
  type RoomPlace,
} from './closedRoster'
import { Profiles } from './profiles'
import { errorText } from '../src/shared/identity'
import { gatewayBotFacts } from '../src/shared/gatewayRoster'
import { inboxPage } from '../src/shared/inbox'
import {needsReauth,safePresence,type GatewayPresence,type GatewayMarker} from '../src/shared/gateways'

/** The combined directory receives display labels, Bot photos, counts, placement, last active
 * times and a chat identifier.
 * No account tokens, prompt contents or file grants travel with it. Last messages, roles and
 * group chats join it only while All Gateways Together is on, and are never saved or logged.
 * The All Gateways view's row previews stay in this reader's memory; only a live view receives
 * them, through the source broker. */
type AgentDirectory = {
  roster(input: {}, words?: boolean): Promise<Bot[]>
  photo?(profile: string): Promise<unknown>
  waiting?(): Promise<WaitingChats>
  close(): void
}
export type Together = {
  on(): boolean
  places(): ReadonlyMap<string, RoomPlace> | undefined
  /** What this device last read there, from the gateway's own window. */
  marks?(): ReadonlyMap<string, GatewayMarker> | undefined
  canRead?(): boolean
  paused?(): boolean
  dashboard?(connected: GatewayClient): GatewayHttp | undefined
  repaint?(): void
}
/** The broker gives a whole list 7.5 seconds. Everything beside the Bots ends before that. */
const rosterTime = 6500, photoTime = 3000
export class DirectoryReader{
  latestMarks: ReadonlyMap<string, GatewayMarker> = new Map()
  private replies: PeerUnread
  private rooms = roomCache()
  private clients=new Map<string,GatewayClient>()
  private roster?: Promise<GatewayPresence>
  private flight?: Promise<GatewayPresence>
  private idle?: ReturnType<typeof setTimeout>
  private disposed = false
  private portraits = new Map<string, import('../src/shared/types').Bot>()
  private previews = new Map<string, string>()
  private reasons = new Map<string, PreviewReason | undefined>()
  previewReason(profile: string) { return this.reasons.get(profile) }
  // Only optional reads on this closed gateway yield. Its roster still
  // establishes identity, and other readers/windows have their own lifetime.
  private openings = new Set<Promise<void>>()
  prioritizeOpen() {
    let done!: () => void
    const pending = new Promise<void>(resolve => { done = resolve })
    this.openings.add(pending)
    return () => { if (this.openings.delete(pending)) done() }
  }
  private connected = new Set<string>()
  private readable() {
    try {
      return !this.disposed && !this.sleeping() && this.connected.has('default') &&
        this.together?.on() && this.together.canRead?.() === true
    } catch { return false }
  }
  pausePreviews() { this.replies.pause() }
  needsCatchup() { return this.replies.missed && this.readable() }
  withdrawOpenings() { this.replies.clear(true) }
  openingFor(profile: string, sid: string) {
    if (!this.readable()) { this.replies.clear(true); return }
    if (this.session(profile) === sid) return this.replies.page(profile, sid)
  }
  preview(profile: string) {
    const sid = this.session(profile)
    if (sid && this.together?.canRead) {
      const page = this.openingFor(profile, sid)
      if (page) return page.preview || undefined
    }
    return this.previews.get(profile)
  }
  /** The Bot's main chat, which never appears under it. Main process only. */
  session(profile: string) {
    return this.portraits.get(profile)?.session
  }
  portrait(profile: string): import('./gatewayPortraits').Portrait | undefined {
    const bot = this.portraits.get(profile)
    if (
      this.disposed ||
      this.openClaw ||
      !bot ||
      bot.hidden ||
      bot.members ||
      (!bot.photo && !bot.avatarRevision)
    )
      return
    return {
      version: JSON.stringify([bot.avatarRevision, bot.photo, bot.headRevision]),
      read: async () => {
        const asset = await this.client('default').request<{ found: boolean; data?: string }>(
          'profiles.get_asset',
          { name: profile, asset: 'avatar' },
          5000,
        )
        return asset.found && asset.data && !isHeadMirror(asset.data) ? asset.data : undefined
      },
    }
  }
  constructor(
    private create: (profile: string) => GatewayClient,
    private markers?: ReadonlyMap<string, GatewayMarker>,
    private openClaw?: () => AgentDirectory,
    private sleeping: () => boolean = () => false,
    private changes?: {offline():void; reconnected():void; listing?():(names:string[])=>void},
    private photos?: (rows: Bot[], load: (profile: string) => Promise<unknown>, wait: number) => Promise<Map<string, string>>,
    private together?: Together, source?: string) {
    this.replies = new PeerUnread(source)
  }
  private client(profile:string){
    if(this.disposed || this.sleeping())throw Error('Gateway changed.')
    const old=this.clients.get(profile)
    if(old)return old
    const c=this.create(profile)
    this.clients.set(profile,c)
    if (this.together?.canRead) c.on?.('event', event => {
      if (this.disposed || this.clients.get(profile) !== c) return
      if (event.type === 'gateway.reconnecting') {
        this.connected.delete(profile)
        this.replies.clear(true)
      }
      if (event.type === 'gateway.ready') this.connected.add(profile)
    })
    let lost = false
    c.on?.('exit', () => {
      if (this.disposed || this.clients.get(profile) !== c) return
      lost = true
      this.connected.delete(profile)
      this.replies.clear(true)
      this.previews.clear()
      this.reasons.clear()
      this.changes?.offline()
    })
    c.on?.('event', event => {
      if (lost && !this.disposed && this.clients.get(profile) === c && event.type === 'gateway.ready') {
        lost = false
        this.changes?.reconnected()
      }
    })
    c.start()
    c.drain()
    return c
  }
  private async rows():Promise<GatewayPresence>{
    const profiles=new Profiles(()=>this.client('default'),undefined,()=>this.changes?.listing?.())
    // A directory read has no UI owner for incoming chat events or approvals.
    const claw = this.openClaw?.()
    this.current = claw
    const words = !!this.together?.on()
    const began = Date.now()
    let rows: Bot[], pictures: Map<string, string> | undefined
    let order: string[] | undefined
    let live: Awaited<ReturnType<typeof mainActivity>> | undefined
    try {
      rows = claw ? await claw.roster({}, words) : await profiles.list()
      if (!claw) this.mains = new Map(rows.map(b => [b.id, b.session]))
      // Photos, groups and activity share what is left. The Bots never wait for them longer.
      const ends = Math.min(Date.now() + extraTime, began + rosterTime)
      const left = () => ends - Date.now()
      const known = rows
      // The Bots in the list come before the hidden ones.
      const first = [...known.filter(b => !b.hidden), ...known.filter(b => b.hidden)]
      const photos = this.photos?.(first.filter(b => !b.members), async profile => claw ? claw.photo?.(profile)
        : this.client('default').request('profiles.get_asset', {name:profile, asset:'avatar'}), Math.min(photoTime, left()))
      photos?.catch(() => {})
      if (words && !claw) {
        let places: ReadonlyMap<string, RoomPlace> | undefined
        try { places = this.together!.places() } catch { /* Locked secure storage. */ }
        const request = async <T>(method: string, params: Record<string, unknown>) => {
          // closedRooms/mainActivity already bound their wait. Never dispatch
          // a deferred request after the directory's budget has run out.
          while (this.openings.size && left() > 0) await Promise.all(this.openings)
          if (left() <= 0) throw Error('Directory refresh expired.')
          return this.client('default').request<T>(method, params)
        }
        const [rooms, activity] = await Promise.all([
          // Without its saved place a hidden group could show, so then no group does. That is so until
          // the gateway's own window has reported once, or while secure storage is locked.
          places ? closedRooms(request, [...profiles.rows.values()], new Map(known.map(b => [b.id, b.name])), this.rooms, left).catch(() => []) : [],
          mainActivity(request, profiles.rows, left()).catch(() => undefined),
        ])
        order = savedOrder(profiles.rows)
        live = new Map([...activity ?? [], ...this.rooms.busy])
        rows = [
          ...known.map(b => ({...b, preview: closedPreview(profiles.rows.get(b.id))})),
          ...rooms.map(b => ({...b, hidden: !!places?.get(b.id)?.hidden, pinned: !!places?.get(b.id)?.pinned})),
        ]
      } else this.rooms = roomCache()
      if (claw?.waiting) live = new Map((await claw.waiting().catch(() => undefined))?.chats.map(({ profile, sid }) => [profile, { attention: sid }]))
      pictures = await photos
    } finally {
      claw?.close()
      if (claw && this.current === claw) this.current = undefined
    }
    this.portraits = new Map(
      rows
        .filter((b) => !b.hidden && !b.members)
        .slice(0, 500)
        .map((b) => [b.id, b]),
    )
    this.reasons = new Map(rows.filter(b => !b.hidden).slice(0, 500).map(b =>
      [b.id, previewReason(profiles.rows.get(b.id)?.canonical_session?.preview)]))
    this.previews = new Map(
      rows
        .filter((b) => !b.hidden)
        .slice(0, 500)
        .flatMap((b) => {
          const text = botRowPreview(profiles.rows.get(b.id)?.canonical_session?.preview)
          return text ? [[b.id, text] as const] : []
        }),
    )
    const facts = (b: Bot) => ({
      profile: b.id,
      name: b.name,
      working: false,
      unread: 0,
      face: { ...b, image: pictures?.get(b.id) ?? (b.members ? b.image : undefined) },
      ...gatewayBotFacts(b, order, words),
      section: b.section,
    })
    let marks: ReadonlyMap<string, GatewayMarker> | undefined
    if (words)
      try {
        marks = this.together!.marks?.()
      } catch {
        /* Locked secure storage. */
      }
    if (words && !claw) await this.replies.verify(rows, id => this.markers?.get(id) ?? marks?.get(id),
      id => this.client(id), rosterTime - (Date.now() - began), this.together?.canRead ? {
        current: () => !!this.readable(),
        paused: this.together.paused,
        working: profile => !!live?.get(profile)?.working,
        read: (profile, sid, limit, cursor) => {
          const client = this.clients.get(profile)
          if (client && this.connected.has(profile)) return readTranscriptPage(client, sid, limit, cursor)
          return dashboardTranscriptPage(this.together?.dashboard?.(this.clients.get('default')!), profile, sid, limit, cursor)
        },
        changed: this.together.repaint,
      } : undefined)
    else this.replies.clear()
    this.latestMarks = new Map(rows.map(b => {
      const mark = this.markers?.get(b.id) ?? marks?.get(b.id)
      return [b.id, { ...mark, profile: b.id, session: b.session,
        activity: b.unreadAt ?? b.lastActive, through: mark?.through ?? 0,
        mutedUntil: mark?.mutedUntil ?? 0, unread: mark?.unread ?? false }]
    }))
    const bots = rows
      .filter((b) => !b.hidden)
      .map((b, index) => {
        const mark = this.markers?.get(b.id) ?? marks?.get(b.id)
        const preview = profiles.rows.get(b.id)?.canonical_session?.preview
        const unread =
          mark &&
          mark.mutedUntil <= Date.now() &&
          (mark.unread ||
            ((b.unreadAt ?? (!words || b.members || claw ? b.lastActive : 0)) > mark.through + 1000 && !(preview && quietPreview(preview))))
        const muted =
          mark && mark.mutedUntil > Date.now()
            ? mark.mutedUntil === Number.MAX_SAFE_INTEGER
              ? ('forever' as const)
              : ('timed' as const)
            : undefined
        return {
          ...facts(b),
          ...live?.get(b.id),
          unread: unread ? 1 : 0,
          lastActive: b.lastActive || b.createdAt || 0,
          pinned: b.pinned,
          // A gateway arranged by hand keeps that order; otherwise the order its window lists them.
          ...(order ? {} : { order: index }),
          primary: b.primary,
          marked: !!mark?.unread,
          muted,
        }
      })
    const hidden = rows
      .filter((b) => b.hidden)
      .map((b) => ({
        ...facts(b),
        lastActive: b.lastActive || b.createdAt || 0,
      }))
    return safePresence({ state: 'online', bots, hidden }, true, words)
  }
  private async withInbox(roster:GatewayPresence):Promise<GatewayPresence>{
    if(roster.state!=='online')return roster
    const bots=roster.bots.map(bot=>({...bot}))
    const queue=[...bots]
    await Promise.all([0,1,2].map(async()=>{
      while(queue.length && !this.disposed) {
        const bot=queue.shift()!
        try {
          const result=await this.client(bot.profile).request<InboxListResult>('inbox.list',{limit:40})
          const inbox = inboxPage(result,bot.profile)
          bot.unread=inbox.unread_count
          bot.working=inbox.items.some(item=>item.running)
        } catch { /* A legacy gateway can have a roster without an Inbox. */ }
      }
    }))
    return safePresence({...roster,bots})
  }
  read(rosterOnly=false):Promise<GatewayPresence>{
    if(this.disposed || this.sleeping()){
      this.reset()
      return Promise.resolve({state:'offline' as const,bots:[]})
    }
    clearTimeout(this.idle)
    // A broker owns the lifetime explicitly. Legacy standalone readers retain
    // their idle cap; a broker connection must keep reporting transport loss.
    if (!this.changes) this.idle=setTimeout(()=>this.reset(),90000)
    if(!rosterOnly && this.flight)return this.flight
    // All Gateways can share the roster with the picker. Only All Gateways
    // needs to wait for per-profile inboxes, and it enriches its own copy.
    this.roster??=this.rows().catch((error):GatewayPresence=>{
      this.reset()
      return {state:'offline',bots:[],...(needsReauth(errorText(error)) ? {signedOut:true} : {})}
    }).finally(()=>{this.roster=undefined})
    if(rosterOnly || this.markers || this.openClaw)return this.roster
    this.flight=this.roster.then(rows=>this.withInbox(rows))
      .finally(()=>{this.flight=undefined})
    return this.flight
  }
  /** Each Bot's main chat in the last answer, so that a list of its other chats can leave it out. */
  mains: ReadonlyMap<string, string | undefined> = new Map()
  private current?: AgentDirectory
  private reset() {
    this.replies.clear()
    this.portraits.clear()
    this.previews.clear()
    this.reasons.clear()
    this.current?.close()
    this.current=undefined
    this.connected.clear()
    this.clients.forEach(c=>c.kill())
    this.clients.clear()
  }
  close(){
    this.disposed=true
    clearTimeout(this.idle)
    this.reset()
  }
}
