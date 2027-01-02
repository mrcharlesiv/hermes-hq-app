import { linkedFace, type LinkedBot } from './linkedBots'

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

export type GatewayBot = {profile:string; name:string; unread:number; working:boolean; attention?:string; face?:LinkedBot['face']
  /** Placement facts for the shared Bots list. */
  lastActive?:number; created?:number; pinned?:boolean; room?:boolean
  /** Its place in that gateway's own hand-made order. */
  order?:number
  /** The Bot has a photo that its window has not loaded yet. Only the owner's report carries this. */
  photoPending?:boolean
  /** Words for the shared Bots list, only while All Gateways Together is on. They stay in
   * memory: never saved, logged, pushed or given to a picker or a linked Bot. */
  preview?:string; role?:string
  /** Its main chat alone, without the side chats that `unread` and `working` also cover. */
  chatUnread?:boolean; chatWorking?:boolean
  /** Bots in a group chat, for its faces and for finding it by a member. */
  members?:string[]
  /** Their names, as the group itself shows them. A member can live on another gateway. */
  people?:string
  /** For its menu and section in the shared Bots list, and only there. */
  section?:string; primary?:boolean; muted?:'forever'|'timed'}
/** One menu choice for a Bot of another gateway. Each says what it wants, so an old menu can't turn it around. */
export type GatewayBotCommand =
  | {kind:'info'|'newChat'}
  | {kind:'read'; unread:boolean}
  | {kind:'mute'; hours:number|'forever'|null}
  | {kind:'pin'; pinned:boolean}
  | {kind:'hide'; hidden:boolean}
  | {kind:'section'; section:string}
/** Only these show something in the Bot's own window. */
export const opensGatewayBot=(command:GatewayBotCommand)=>command.kind==='info'||command.kind==='newChat'
export function gatewayBotCommand(value:unknown):GatewayBotCommand {
  const v=(value && typeof value==='object' ? value : {}) as Record<string,unknown>
  const own=(key?:string)=>Object.keys(v).every(k=>k==='kind'||k===key)
  const ok=v.kind==='info'||v.kind==='newChat' ? own()
    : v.kind==='read' ? own('unread') && typeof v.unread==='boolean'
    : v.kind==='pin' ? own('pinned') && typeof v.pinned==='boolean'
    : v.kind==='hide' ? own('hidden') && typeof v.hidden==='boolean'
    : v.kind==='mute' ? own('hours') && (v.hours===null || v.hours==='forever' || typeof v.hours==='number' && v.hours>0 && v.hours<=8760)
    : v.kind==='section' && own('section') && typeof v.section==='string' && !!v.section.trim() && v.section.length<=maxSection &&
      v.section!=='Hidden Bots'
  if(!ok)throw Error('Choose an available Bot.')
  return {...v} as GatewayBotCommand
}
/** Chat titles under one Bot of another open gateway. */
export type GatewayChildren = {profile:string; shown:import('./chatPlacement').SidebarChat[]; more:number; partial:boolean}
export type GatewayPresence = {state:'online'|'offline'|'connecting'|'closed'; bots:GatewayBot[]
  /** Kept apart so counts, search and links never treat a hidden Bot as listed. */
  hidden?:GatewayBot[]
  /** Its sections in their own order, only while All Gateways Together is on. */
  sections?:string[]
  /** Offline because its saved sign-in no longer works. */
  signedOut?:boolean}
export type GatewaySection = GatewayPresence & {id:string; name:string; engine?: 'openclaw'; harness?: 'hq'; background?: boolean; sleeping?: boolean}
export type BrowseSection = Omit<GatewaySection, 'bots' | 'hidden'> & {row:string; bots:(GatewayBot & {row:string})[]}
export type BrowseRequest = {view:string; action:'start'|'refresh'|'stop'|'open'; row?:string}
export type BrowseResult = {sections?:BrowseSection[]; local?:{profile:string; sid?:string}}
// Read markers are scoped to their own account in the main process. Never
// include them in a GatewaySection returned to another account's window.
export type GatewayMarker = {profile: string; through: number; mutedUntil: number; unread: boolean}
export type GatewaySnapshot = GatewayPresence & {
  sessionSync?: boolean
  markers: GatewayMarker[]
  /** The groups this device hid or pinned here, for the shared Bots list while this window is closed. */
  groups?: {profile:string; hidden?:boolean; pinned?:boolean}[]
  alerts?: Pick<import('./notifications').NotificationPrefs, 'notifications' | 'disabledAlerts'> & { showBody?: boolean; outside?: boolean; projectNotify?: {profile:string; session:string}[] }
}

const reauthPattern =
  /sign[ -]?in(?: to [\w ]+)? again|did not accept this sign-in|refused this sign-in|session expired|token expired|unauthoriz|not authorized|invalid credentials|access refused|401\b/i

export function needsReauth(error?: string): boolean {
  return !!error && reauthPattern.test(error)
}

/** How much text one gateway's list may carry in all, and for each Bot. */
const maxWords=100_000, maxPreview=300, maxRole=160, maxPeople=600, maxSection=160
const words=(value:unknown,max:number)=>typeof value==='string'
  // eslint-disable-next-line no-control-regex
  ? value.slice(0,max*4).replace(/[\u0000-\u001f\u007f-\u009f\s]+/g,' ').trim().slice(0,max).replace(/[\ud800-\udbff]$/,'') : ''

/** A list without its messages, for everything but the shared Bots list. */
export function withoutWords<T extends GatewayPresence>(section:T):T {
  const plain=(bots:GatewayBot[])=>bots.map(({preview:_preview,role:_role,members:_members,people:_people,
    section:_section,primary:_primary,muted:_muted,...bot})=>bot)
  const {sections:_sections,...rest}=section
  return {...rest as T,bots:plain(section.bots),...(section.hidden?{hidden:plain(section.hidden)}:{})}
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
  const when=(at?:number)=>typeof at==='number' && Number.isFinite(at) && at>0 ? Math.floor(at) : undefined
  const rows=(list:GatewayBot[])=>list.slice(0,500).map(({profile,name,unread,working,attention,face,lastActive,created,pinned,room:group,order,preview,role,members,people,chatUnread,chatWorking,section,primary,muted})=>{
    if(typeof profile!=='string'||!profile||profile.length>512||typeof name!=='string')throw Error('Invalid Bot summary.')
    const line=text(preview,maxPreview), about=text(role,maxRole)
    const joined=texts && group===true && Array.isArray(members)
      ? members.filter(id=>typeof id==='string' && id && id.length<=512).slice(0,8) : []
    const seated=group===true ? text(people,maxPeople) : ''
    const filed=text(section,maxSection)
    return {profile,name:name.slice(0,160),unread:Math.max(0,Math.min(10000,Math.floor(Number(unread)||0))),working:!!working,
      ...(drawings && face ? {face:fits(linkedFace(face,profile))} : {}),
      ...(typeof attention==='string' && attention.length && attention.length<=512?{attention}:{}),
      ...(when(lastActive)?{lastActive:when(lastActive)}:{}),...(when(created)?{created:when(created)}:{}),
      ...(pinned===true?{pinned}:{}),...(group===true?{room:true}:{}),
      ...(Number.isSafeInteger(order) && order!>=0?{order}:{}),
      ...(texts && chatUnread===true?{chatUnread}:{}),...(texts && chatWorking===true?{chatWorking}:{}),
      ...(line?{preview:line}:{}),...(about?{role:about}:{}),...(joined.length?{members:joined}:{}),...(seated?{people:seated}:{}),
      ...(filed?{section:filed}:{}),...(texts && primary===true?{primary}:{}),...(texts && (muted==='forever'||muted==='timed')?{muted}:{})}
  })
  // Listed Bots come first when the photos run out of room.
  const bots=rows(value.bots)
  const hidden=Array.isArray(value.hidden)?rows(value.hidden):[]
  const sections=texts && Array.isArray(value.sections) ? value.sections.slice(0,100).map(s=>text(s,maxSection)).filter(Boolean) : []
  return {state,bots,...(hidden.length?{hidden}:{}),...(sections.length?{sections}:{})}
}

