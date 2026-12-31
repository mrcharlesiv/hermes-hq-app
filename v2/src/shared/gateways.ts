import { linkedFace, type LinkedBot } from './linkedBots'
import { placements } from './chatPlacement'

export type AccessToken = {client:string; secret:string}
export type NearbyClaw={name:string;host:string;port:number;address?:string}
export type OpenClawLogin = {
  stayInPicker?: boolean
  management?:boolean
  tlsFingerprint?:string
  /** The person accepted an unencrypted connection to this private address. */
  cleartext?: boolean
  address: string
  name: string
  /** Only an explicit reauthentication may reuse an existing device identity. */
  gateway?: string
  method: 'token' | 'password' | 'setup'
  secret: string
  /** For a gateway behind Cloudflare Access. */
  access?: AccessToken
}
export type GatewayLogin = {
  stayInPicker?: boolean
  address:string
  name:string
  method?:'browser'|'password'
  username?:string
  password?:string
  access?:AccessToken
  /** Nous only: true starts in a fresh window with none of the browser's logins, false returns to the browser. */
  separate?: boolean
  /** Save the sign-in, then update this gateway's older Hermes before its window opens. */
  update?: boolean
}
export type SignInUpdateRequest = { gateway: string } & (
  | { action: 'check' | 'release' }
  | { action: 'start'; review: string }
  | { action: 'status'; run?: { pid?: number; actionId?: string } }
  | { action: 'cancel'; actionId: string }
)
export type SignInUpdate = {
  check?: Awaited<ReturnType<typeof import('../../electron/maintenance').checkUpdate>>
  run?: import('../../electron/maintenance').Run
  status?: Awaited<ReturnType<typeof import('../../electron/maintenance').operationStatus>>
  /** null: Hermes is new enough now. */
  older?: { date: string; canUpdate: boolean } | null
}
export type SignInOptions = {
  /** The normalized HTTPS address that Electron checked. */
  address:string
  version?:string
  browser?:string
  password:boolean
  protected:boolean
  outdated:boolean
  olderRelease?: {date:string; canUpdate:boolean}
  openClaw?:boolean
  /** The next Nous sign-in opens in a fresh HQ window. */
  separate?: boolean
}

export type GatewayBot = {
  profile: string
  name: string
  unread: number
  working: boolean
  attention?: string
  face?: LinkedBot['face']
  section?: string
  lastActive?: number
  created?: number
  pinned?: boolean
  room?: boolean
  /** Its place in that gateway's own hand-made order. */
  order?: number
  // For the Bot menu and pinned area. `muted`, `main` and `chats` are known only from an open owner window.
  pinOrder?: number
  primary?: boolean
  group?: 'room' | 'local'
  marked?: boolean
  muted?: 'forever' | 'timed'
  main?: boolean
  chats?: string
  // Chats under Bots: the owner's unread side chats. `under` is what an older window saved as "Show under".
  under?: string[]
  unreadChats?: string[]
  /** The Bot has a photo that its window has not loaded yet. Only the owner's report carries this. */
  photoPending?: boolean
  /** Message text and role. safePresence drops them unless its caller asks for words. They stay in
   * memory: never saved, logged, pushed or given to a picker or a linked Bot. */
  preview?:string; role?:string
  /** Its main chat alone, without the side chats that `unread` and `working` also cover. */
  chatUnread?:boolean; chatWorking?:boolean
  /** Bots in a group chat, for its faces and for finding it by a member. */
  members?:string[]
  /** Their names, as the group itself shows them. A member can live on another gateway. */
  people?: string
}

/** An owner window's row previews, bounded, for main-process memory only. */
export function shownPreviews(bots: GatewayBot[]) {
  return new Map(
    bots
      .slice(0, 500)
      .flatMap(({ profile, preview }) =>
        typeof profile === 'string' && typeof preview === 'string' && preview
          ? [[profile, preview.slice(0, 180)] as const]
          : [],
      ),
  )
}
/** Chat titles under one Bot of another open gateway. */
export type GatewayChildren = {
  profile: string
  shown: import('./chatPlacement').SidebarChat[]
  more: number
  partial: boolean
}
export type GatewayPresence = {
  state: 'online' | 'offline' | 'connecting' | 'closed'
  bots: GatewayBot[]
  readOnly?: boolean
  agentFiles?: boolean
  jobs?: boolean
  sections?: string[]
  // Kept apart from `bots`, so nothing that counts or lists Bots can see them.
  // safePresence drops them without drawings; the broker hands them only to a live All Gateways view.
  hidden?: GatewayBot[]
  /** Offline because its saved sign-in no longer works. */
  signedOut?: boolean
}
export type GatewaySection = GatewayPresence & {
  id: string
  name: string
  engine?: 'openclaw'
  harness?: 'hq'
  background?: boolean
  sleeping?: boolean
}
export type BrowseSection = Omit<GatewaySection, 'bots' | 'hidden'> & {
  row: string
  bots: (GatewayBot & { row: string })[]
  hidden?: (GatewayBot & { row: string })[]
}
export type BrowseRequest = {
  view: string
  action:
    | 'start'
    | 'refresh'
    | 'stop'
    | 'open'
    | 'conversation'
    | 'command'
    | 'children'
    | 'portrait'
    | 'portraitStop'
  row?: string
  session?: string
  id?: string
  profile?: string
  ticket?: string
  picker?: boolean
  command?: BotCommand
}
/** One Bot menu choice. The owner's window runs it with its own checks. Every
 * choice states its intent, so an out-of-date menu can't invert it. */
export type BotCommand =
  | {
      kind:
        | 'info'
        | 'members'
        | 'face'
        | 'edit'
        | 'share'
        | 'history'
        | 'agentFiles'
        | 'jobs'
        | 'newChat'
        | 'main'
        | 'newSection'
    }
  | { kind: 'read'; unread: boolean }
  // Only main may attach members for dispatch to the owning window.
  | { kind: 'readAll'; rows: string[]; members?: {profile:string; account:string; session:string}[] }
  | { kind: 'mute'; hours: number | 'forever' | null }
  | { kind: 'pin'; pinned: boolean }
  | { kind: 'hide'; hidden: boolean }
  | { kind: 'chats'; mode: string }
  | { kind: 'section'; section: string }
/** These change state without showing anything in the owner's window. */
export const quietBotCommand = (command: BotCommand) =>
  ['read', 'readAll', 'mute', 'pin', 'hide', 'chats', 'section', 'main'].includes(command.kind)
export function botCommand(value: unknown): BotCommand {
  const v = (value && typeof value === 'object' ? value : {}) as Record<string, unknown>
  const only = (...keys: string[]) => Object.keys(v).every((k) => k === 'kind' || keys.includes(k))
  const text = (s: unknown, max: number) => typeof s === 'string' && s.length <= max
  const ok = [
    'info',
    'members',
    'face',
    'edit',
    'share',
    'history',
    'agentFiles',
    'jobs',
    'newChat',
    'main',
    'newSection',
  ].includes(v.kind as string)
    ? only()
    : v.kind === 'read'
      ? only('unread') && typeof v.unread === 'boolean'
      : v.kind === 'readAll'
        ? only('rows') &&
          Array.isArray(v.rows) &&
          v.rows.length <= 500 &&
          v.rows.every((p) => text(p, 512))
        : v.kind === 'mute'
          ? only('hours') &&
            (v.hours === null ||
              v.hours === 'forever' ||
              (typeof v.hours === 'number' && v.hours > 0 && v.hours <= 8760))
          : v.kind === 'pin'
            ? only('pinned') && typeof v.pinned === 'boolean'
            : v.kind === 'hide'
              ? only('hidden') && typeof v.hidden === 'boolean'
              : v.kind === 'chats'
                ? only('mode') &&
                  (v.mode === '' || v.mode === 'off' || placements.some(([mode]) => mode === v.mode))
                : v.kind === 'section'
                  ? only('section') &&
                    text(v.section, 160) &&
                    !/^\s*(hidden bots|group chats)?\s*$/i.test(v.section as string)
                  : false
  if (!ok) throw Error('Choose an available Bot action.')
  return { ...v } as BotCommand
}
export type BrowseResult = {
  opened?: boolean
  children?: { rows: Record<string, import('./chatPlacement').SidebarChat[]>; partial: boolean }
  portrait?: Uint8Array
  sections?: BrowseSection[]
  conversation?: import('./linkedBots').LinkedDestination
  local?: { profile: string; sid?: string }
}
// Read markers are scoped to their own account in the main process. Never
// include them in a GatewaySection returned to another account's window.
export type GatewayMarker = {profile: string; through: number; mutedUntil: number; unread: boolean;
  session?: string; reply?: string; activity?: number; manualAt?: number; sides?: { sid: string; at: number; activity?: number; manualAt?: number; reply?: string }[] }
export type GatewaySnapshot = GatewayPresence & {
  sessionSync?: boolean
  markers: GatewayMarker[]
  /** The groups this device hid or pinned here, for the shared Bots list while this window is closed. */
  groups?: {profile:string; hidden?:boolean; pinned?:boolean}[]
  alerts?: Pick<import('./notifications').NotificationPrefs, 'notifications' | 'disabledAlerts'> & { showBody?: boolean; outside?: boolean; projectNotify?: {profile:string; session:string}[] }
  /** Answers a `gatewayPresenceWanted` event. */
  asked?: string
}

const reauthPattern =
  /sign[ -]?in(?: to [\w ]+)? again|did not accept this sign-in|refused this sign-in|session expired|token expired|unauthoriz|not authorized|invalid credentials|access refused|401\b/i

export function needsReauth(error?: string): boolean {
  return !!error && reauthPattern.test(error)
}

const sids = (key: 'under' | 'unreadChats', value: unknown, max: number) => {
  const list = Array.isArray(value)
    ? value.filter((s): s is string => typeof s === 'string' && !!s && s.length <= 200).slice(0, max)
    : []
  return list.length ? { [key]: list } : {}
}

/** How much text one gateway's list may carry in all, and for each Bot. */
const maxWords=100_000, maxPreview=300, maxRole=160, maxPeople=600
const words=(value:unknown,max:number)=>typeof value==='string'
  // eslint-disable-next-line no-control-regex
  ? value.slice(0,max*4).replace(/[\u0000-\u001f\u007f-\u009f\s]+/g,' ').trim().slice(0,max).replace(/[\ud800-\udbff]$/,'') : ''

/** A list without its messages, for everything but the shared Bots list. */
export function withoutWords<T extends GatewayPresence>(section:T):T {
  const plain=(bots:GatewayBot[])=>bots.map(({preview:_preview,role:_role,members:_members,people:_people,...bot})=>bot)
  return {...section,bots:plain(section.bots),...(section.hidden?{hidden:plain(section.hidden)}:{})}
}

/** `texts` keeps last messages and roles. Without it none can pass. */
export function safePresence(value:GatewayPresence, drawings=false, texts=false):GatewayPresence {
  const state=value.state
  if(!['online','offline','connecting','closed'].includes(state) || !Array.isArray(value.bots)) throw Error('Invalid gateway summary.')
  if(state !== 'online') return {state,bots:[],...(state==='offline' && value.signedOut===true ? {signedOut:true} : {})}
  // Photos are small copies. Past this total the rest keep their drawn faces.
  let room=4_000_000
  const fits=(face:NonNullable<GatewayBot['face']>)=>{
    const {image,...drawn}=face
    return !image || (room-=image.length)>=0 ? face : drawn
  }
  let left=maxWords
  const text=(value:unknown,max:number)=>{
    const kept=texts && left>0 ? words(value,Math.min(max,left)) : ''
    left-=kept.length
    return kept
  }
  const at = (value: unknown) =>
    typeof value === 'number' && Number.isFinite(value) && value >= 0 ? value : undefined
  // Times of the shared list: whole and positive, or left out.
  const when = (value: unknown) => {
    const time = at(value)
    return time ? Math.floor(time) : undefined
  }
  const flag = (key: 'readOnly' | 'agentFiles' | 'jobs') =>
    drawings && value[key] === true ? { [key]: true } : {}
  const listed = value.bots.slice(0, 500).map(
    ({
      profile,
      name,
      unread,
      working,
      attention,
      face,
      section,
      lastActive,
      created,
      pinned,
      room: chatRoom,
      order,
      pinOrder,
      primary,
      group,
      marked,
      muted,
      main,
      chats,
      under,
      unreadChats,
      preview,
      role,
      members,
      people,
      chatUnread,
      chatWorking,
    }) => {
      if (typeof profile !== 'string' || !profile || profile.length > 512 || typeof name !== 'string')
        throw Error('Invalid Bot summary.')
      const line = text(preview, maxPreview),
        about = text(role, maxRole)
      const joined =
        texts && chatRoom === true && Array.isArray(members)
          ? members.filter((id) => typeof id === 'string' && id && id.length <= 512).slice(0, 8)
          : []
      const seated = chatRoom === true ? text(people, maxPeople) : ''
      return {
        profile,
        name: name.slice(0, 160),
        unread: Math.max(0, Math.min(10000, Math.floor(Number(unread) || 0))),
        working: !!working,
        ...(drawings && face ? { face: fits(linkedFace(face, profile)) } : {}),
        ...(drawings && typeof section === 'string' && section ? { section: section.slice(0, 160) } : {}),
        ...(when(lastActive) ? { lastActive: when(lastActive) } : {}),
        ...(when(created) ? { created: when(created) } : {}),
        // Only a yes is a pin; a Bot list of this window also says when one is not.
        ...(pinned === true || (drawings && pinned === false) ? { pinned } : {}),
        ...(chatRoom === true ? { room: true } : {}),
        ...(Number.isSafeInteger(order) && order! >= 0 && order! < 500 ? { order } : {}),
        ...(drawings && Number.isSafeInteger(pinOrder) && pinOrder! >= 0 && pinOrder! < 500
          ? { pinOrder }
          : {}),
        ...(drawings && primary === true ? { primary } : {}),
        ...(drawings && (group === 'room' || group === 'local') ? { group } : {}),
        ...(drawings && marked === true ? { marked } : {}),
        ...(drawings && (muted === 'forever' || muted === 'timed') ? { muted } : {}),
        ...(drawings && typeof main === 'boolean' ? { main } : {}),
        ...(drawings && typeof chats === 'string' ? { chats: chats.slice(0, 40) } : {}),
        ...(drawings ? sids('under', under, 20) : {}),
        ...(drawings ? sids('unreadChats', unreadChats, 100) : {}),
        ...(typeof attention === 'string' && attention.length && attention.length <= 512
          ? { attention }
          : {}),
        ...(texts && chatUnread === true ? { chatUnread } : {}),
        ...(texts && chatWorking === true ? { chatWorking } : {}),
        ...(line ? { preview: line } : {}),
        ...(about ? { role: about } : {}),
        ...(joined.length ? { members: joined } : {}),
        ...(seated ? { people: seated } : {}),
      }
    },
  )
  // A hidden Bot carries its name and drawing only: no unread, work, attention or pin.
  const hidden =
    drawings && Array.isArray(value.hidden)
      ? value.hidden.slice(0, 500).map(({ profile, name, face, section, lastActive, group }) => {
          if (typeof profile !== 'string' || !profile || profile.length > 512 || typeof name !== 'string')
            throw Error('Invalid Bot summary.')
          return {
            profile,
            name: name.slice(0, 160),
            unread: 0,
            working: false,
            ...(face ? { face: fits(linkedFace(face, profile)) } : {}),
            ...(typeof section === 'string' && section ? { section: section.slice(0, 160) } : {}),
            ...(at(lastActive) !== undefined ? { lastActive } : {}),
            ...(group === 'room' || group === 'local' ? { group } : {}),
          }
        })
      : []
  return {
    state,
    ...flag('readOnly'),
    ...flag('agentFiles'),
    ...flag('jobs'),
    ...(hidden.length ? { hidden: hidden } : {}),
    ...(drawings && Array.isArray(value.sections)
      ? {
          sections: value.sections
            .filter((s) => typeof s === 'string' && !!s)
            .slice(0, 100)
            .map((s) => s.slice(0, 160)),
        }
      : {}),
    bots: listed,
  }
}

