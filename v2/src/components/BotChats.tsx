import { uiText } from '../shared/localization'
import { isTaskRow } from '../shared/taskChatIndex'
import { useBotTasks } from './useTaskChats'
import { chatWorking } from '../shared/kanbanCards'
import { windowHidden, onVisibilityChange, offVisibilityChange } from '../windowVisibility'
import { threadMeta } from '../threadViews'
import {useChatMenu} from './SessionMenu'
import {shortcutRows} from '../sessionPage'
import {useProfileResults} from './sessionDirectory'
import {useBotDirectory} from './botDirectory'
import {mergeSession,ordinaryChat,primaryChat,outsideChat,chatOrigin} from '../shared/sessionVisibility'
import { composerMessage } from '../shared/backgroundText'
import {useCallback,useEffect,useLayoutEffect,useMemo,useRef,useState} from 'react'
import {chatLine,chatLineKey,chatLines,chatLineTint,lineStatus} from '../shared/chatLines'
import {ChatLineMark} from './ChatLineMark'
import {Bell,ListChecks,History,CornerDownRight,Pin,MinusCircle,MessageCircle} from 'lucide-react'
import {get,modal,pref,selectBot,sessionDirectoryScope,setTurnAlerts,startDraft,turnAlerts,useHQ,type Preferences} from '../store'
import {cardsFor,cardId} from '../shared/chatCards'
import {cardChoices,decisionState,expiresAt} from '../shared/cardActions'
import {bareChoice,dismissedTools,hasQuestionContext,questionParts} from '../shared/questions'
import {talkQuestion} from '../shared/talk'
import {protectedChat} from '../shared/sessionReview'
import {notificationPreview,redactPrivate} from '../shared/notificationPreview'
import {maskSecrets} from '../shared/maskSecrets'
import {cleanPreviewText} from '../hq/bot-preview'
import {lastShownMessage} from '../shared/chatPreview'
import {Prompt} from './Prompts'
import {details} from './SessionView'
import {keyFor,millis,storedId} from '../shared/identity'
import type {Bot,Face,Thread} from '../shared/types'
import {placement,placements,shortcuts,underBot,type SidebarChat} from '../shared/chatPlacement'
import {useSessionChanges} from '../sessionChanges'
import {fileSpring} from '../fileSpring'
import {useLiveWaiting,waitingKeys} from '../liveWaiting'
import {gatewayScope} from '../sessionReads'
import {hasSessionDraft,sessionListMarks,type SessionRow} from '../sessionActions'
import {keyboardContext,Row,Select,type Action} from './ui'

// Only hold a chat in Needs you while its question can still be answered.
async function pendingChoice(t:Thread){
 const rows=t.rows
 const dismissed=dismissedTools(rows)
 for(let i=rows.length-1;i>=0;i--){
  const row=rows[i]
  if(row.questionDismissed || dismissed.has(row))continue
  for(const card of cardsFor(row)){
   if(card.readOnly||!['ask','draft','clarify','order','proactive'].includes(card.kind)||!cardChoices(card).length)continue
   if(!decisionState(card,await cardId(card),rows.slice(i+1),t.queued.filter(composerMessage).map(q=>q.text)))return expiresAt(card)
  }
 }
 return 0
}
const decisions = new WeakMap<Thread['rows'], { queued: Thread['queued']; until: number; value: Promise<number> }>()
function needsChoice(t: Thread) {
 if (t.readonly || t.archived) return 0
 // A request can remain in the snapshot after its explicit gateway deadline.
 // Do not turn that retained control record into an infinite attention claim.
 const now = Date.now()
 const until = Math.max(0, ...t.prompts.map(q => q.expiresAt ?? Infinity).filter(until => until > now))
 if (until) return until
 const hit = decisions.get(t.rows)
 if (hit && hit.queued === t.queued && hit.until > Date.now()) return hit.value
 const rows = t.rows
 const entry = { queued: t.queued, until: Infinity, value: pendingChoice(t) }
 decisions.set(rows, entry)
 void entry.value.then(until => {
   entry.until = until || Infinity
 }, () => { if (decisions.get(rows) === entry) decisions.delete(rows) })
 return entry.value
}
export async function awaitingChoice(t: Thread) {
 return (await needsChoice(t)) > Date.now()
}
const EMPTY_KEYS: Set<string> = new Set()
export function useAttention(profile?:string, enabled = true){
 const [keys,apply]=useState<Set<string>>(()=>EMPTY_KEYS)
 useEffect(()=>{
  if (!enabled) return
  let version=0
  let soon: ReturnType<typeof setTimeout> | undefined
  let expiry: ReturnType<typeof setTimeout> | undefined
  const run=()=>{
   clearTimeout(soon)
   clearTimeout(expiry)
   soon=undefined
   const id=++version
   if (windowHidden()) return
   const items=Object.entries(get().threads).filter(([,t])=>!profile||profile===t.profile)
   const results: {key:string;until:number}[] = []
   let cursor = 0
   const worker = async () => {
     while (cursor < items.length && id === version) {
       const [key, t] = items[cursor++]
       results.push({ key, until: await needsChoice(t) })
     }
   }
   const workers = Math.max(1, Math.min(3, items.length))
   void Promise.all(Array.from({ length: items.length ? workers : 0 }, worker)).then(()=>{
     if(id!==version)return
     const set=new Set<string>()
     let next=Infinity
     for (const {key,until} of results) {
       if (until > Date.now()) set.add(key)
       if (until) next = Math.min(next, until)
     }
     for (const key of waitingKeys(useLiveWaiting.getState().chats, get().threads))
       if (!profile || key.startsWith(profile+'::')) set.add(key)
     if (Number.isFinite(next)) expiry=setTimeout(run,Math.max(1,Math.min(next-Date.now()+1,2147483647)))
     apply(prev=>prev.size===set.size&&[...prev].every(k=>set.has(k))?prev:set)
   }).catch(()=>{})
  }
  // A continuous stream must not keep pushing a decision off the end
  // of a debounce window. All lists share the same settled row result.
  const schedule=()=>{soon ??= setTimeout(run,140)}
  schedule()
  const off=useHQ.subscribe((s,old)=>{
   if(soon || windowHidden() || threadMeta(s)===threadMeta(old))return
   const entries=Object.entries(s.threads)
   if(entries.length!==Object.keys(old.threads).length || entries.some(([key,t])=>{
    const prior=old.threads[key]
    return (!profile || t.profile===profile || prior?.profile===profile) && t!==prior &&
      (!prior || t.profile!==prior.profile || t.rows!==prior.rows || t.queued!==prior.queued ||
       t.prompts!==prior.prompts || t.sid!==prior.sid || t.loading!==prior.loading || t.promptDisconnected!==prior.promptDisconnected || t.readonly!==prior.readonly || t.archived!==prior.archived)
   }))schedule()
  })
  const offLive=useLiveWaiting.subscribe(schedule)
  onVisibilityChange(run)
  return ()=>{version++;off();offLive();clearTimeout(soon);clearTimeout(expiry);offVisibilityChange(run)}
 },[profile, enabled])
 return enabled ? keys : EMPTY_KEYS
}
export function ChatPlacement(){
 const p=useHQ(s=>s.prefs)
 return <>
 <Row right={<Select label={uiText("Pinned Bots")} value={p.pinnedLook} change={v=>pref({pinnedLook:v==='rows'?'rows':'faces'})} options={[['faces',uiText("Faces")],['rows',uiText("Rows")]]}/>}>{uiText("Pinned Bots")}</Row>
 <Row right={<Select label={uiText("Chats under Bots")} value={placement(p.chatsUnder)} change={v=>pref({chatsUnder:v})} options={placements}/>}
  detail={uiText("Applies to rows. Each Bot can have its own choice.")}>{uiText("Chats under Bots")}</Row>
 <Row right={<Select label={uiText("Line beside chats")} value={chatLine(p.appearance[chatLineKey])}
   change={v=>pref({appearance:{...get().prefs.appearance,[chatLineKey]:v}})} options={chatLines.map(([id,label])=>[id,uiText(label)])}/>}
  detail={uiText("The line beside each bot’s chats in the sidebar")}>{uiText("Line beside chats")}</Row></>
}
export function chatModeMenu(bot:Pick<Bot,'id'|'name'|'pinned'>,p:Pick<Preferences,'botChats'>):Action{
 const options:[string,string][]=[['','Same as all Bots'],...placements]
 return {label:'Chats under '+bot.name,icon:History,sub:options.map(([v,label])=>({
   label,checked:(p.botChats[bot.id]??'')===v,action:()=>{
    const next={...get().prefs.botChats}
    if(v)next[bot.id]=v;else delete next[bot.id]
    pref({botChats:next,...(bot.pinned&&v&&v!=='off'?{pinnedLook:'rows'}:{})})
   }
 }))}
}
export function shortcutAction(bot:Bot,id:string):Action{
 const isHere=(r:{profile:string;id:string})=>r.profile===bot.id&&r.id===id
 const shown=shortcuts(get().prefs.sessionPrefs.botChatShortcuts).some(isHere)
 return {label:(shown?'Remove from under ':'Show under ')+bot.name,icon:shown?MinusCircle:CornerDownRight,action:()=>{
   const p=get().prefs
   const saved=shortcuts(p.sessionPrefs.botChatShortcuts).filter(r=>!isHere(r))
   if(!shown)saved.push({profile:bot.id,id})
   pref({sessionPrefs:{...p.sessionPrefs,botChatShortcuts:saved},...(bot.pinned&&!shown?{pinnedLook:'rows'}:{})})
 }}
}
export function useBotDisclosures(){
 const owner=useHQ(s=>gatewayScope(s.host,s.gatewayTabs?.id))
 const [folds,setFolds]=useState<Record<string,{choice:string;expanded:boolean}>>({})
 const [last,setLast]=useState<Record<string,string>>({})
 const profile=useHQ(s=>s.active)
 const resume=useHQ(s=>{
   const t=s.threads[s.key]
   return !s.noChat && t?.profile===s.active && t.sid && !t.archived && t.requested && ordinaryChat(chatOrigin(t))
     ? t.requested : undefined
 })
 useEffect(()=>{
   if(!resume)return
   const key=JSON.stringify([owner,profile])
   setLast(old=>old[key]===resume?old:{...old,[key]:resume})
 },[owner,profile,resume])
 return useCallback((id:string,mode:string,ids:string[],hasRows:boolean)=>{
   const scope=JSON.stringify([owner,id])
   const choice=JSON.stringify([mode,ids])
   const override=folds[scope]?.choice===choice?folds[scope].expanded:undefined
   const expanded=override??hasRows
   const fetch=override??(mode!=='off'||!!ids.length)
   const show=(open:boolean)=>setFolds(old=>({...old,[scope]:{choice,expanded:open}}))
   return {scope,expanded,show,fetch,resume:last[scope],mode:override&&mode==='off'?'recent:2':mode}
 },[owner,folds,last])
}

// Use the same live, single-request checks as Talk. Keep sensitive text and
// decisions about external actions in the owning conversation.
function simpleQuestion(t:Thread){
 const q=talkQuestion(t)
 if(!q||q.operation||q.vaultHost||q.context||q.restored||!hasQuestionContext(q)||Object.keys(q.locked??{}).length)return
 if(!q.id||(q.rpc ? !q.frame : q.generation!==t.generation))return
 if(q.choices?.some(choice=>typeof choice!=='string'||!bareChoice(choice).trim()||choice.length>100))return
 if(q.choices && (new Set(q.choices.map(bareChoice)).size!==q.choices.length||
   (q.draft?.answer&&!q.choices.some(choice=>bareChoice(choice)===q.draft?.answer))))return
 const text=[q.title,q.detail,q.toolExplanation,...(q.choices??[])].join('\n')
 const sensitive=/:\/\/|••••|\b(?:password|passcode|passphrase|secrets?|tokens?|credentials?|api[-_ ]?key|verification code|otp|sudo|pin|login|sign in)\b/i
 const action=/\b(?:approve|approval|allow|deny|authori[sz]e|grant|send|email|post|publish|share|upload|delete|deploy|execute|connect|purchase|buy|pay|payment|charge|transfer|book a|place an order)\b/i
 const visible=text+'\n'+(q.draft?.answer??'')
 if(sensitive.test(visible)||action.test(text)||maskSecrets(visible)!==visible||redactPrivate(visible)!==visible)return
 return q
}

function childPreview(c:SidebarChat,row:SessionRow,t:Thread|undefined,key:string,preview:boolean){
 const line=(value?:string|null)=>preview?notificationPreview(cleanPreviewText(maskSecrets(value??'')),90):''
 if(c.attention)return t?.prompts[0]?.type==='approval'?uiText('Needs approval'):uiText('Needs you')
 if(hasSessionDraft(key,t))return [uiText('Draft'),line(t?.draft)].filter(Boolean).join(' · ')
 if(c.running)return line(t?.activity)||uiText('Working…')
 if(c.unread)return line(t&&lastShownMessage(t.rows)?.text)||line(row.last_reply||row.preview)||uiText('Unread')
}

const alertHint=uiText('For this turn on this device only. Failures and requests still alert you.')


function ChatBranch({first,chat}:{first:boolean;chat:SidebarChat}){
 const line=useHQ(s=>chatLine(s.prefs.appearance[chatLineKey]))
 const slot=useRef<HTMLSpanElement>(null)
 const [height,measure]=useState(30)
 useLayoutEffect(()=>{
   const child=slot.current?.closest<HTMLElement>('.bot-child')
   if(!child)return
   const sync=()=>measure(child.offsetHeight+1)
   sync()
   const observer=new ResizeObserver(sync)
   observer.observe(child)
   return ()=>observer.disconnect()
 },[])
 return <span ref={slot} className="bot-branch"><ChatLineMark style={line} height={height}
   first={first} last={false} more={false} status={lineStatus(chat)}/></span>
}

export function BotChats({bot,mode,ids,resume,onRows}:{bot:Bot;mode:string;ids:string[];resume?:string;onRows:(value:boolean)=>void}){
 const menu=useChatMenu()
 const profile=bot.id
 const {pending,version}=useSessionChanges()
 const unread=useHQ(s=>s.sideUnread.get(profile))
 const tasks=useBotTasks(profile)
 const selected=useHQ(s=>s.noChat ? undefined : s.key)
 const online=useHQ(s=>s.status==='online')
 const threads=useHQ(threadMeta)
 const cards=useHQ(s=>s.chatCards)
 const reply=useHQ(s=>s.reply?.key)
 const readOnly=useHQ(s=>s.host?.readOnly)||bot.gatewayReadOnly
 const recording=useHQ(s=>!!s.recording)
 const preview=useHQ(s=>details(s.prefs.sessionPrefs).includes('preview'))
 const line=useHQ(s=>chatLine(s.prefs.appearance[chatLineKey]))
 const needs=useAttention(profile,online)
 const owner=sessionDirectoryScope(profile)
 const listed=useBotDirectory(profile,online,bot.lastActive,true)
 const profiles=useMemo(()=>[profile],[profile])
 // Resume and saved shortcuts can be older than the first directory page.
 const wanted=useMemo(()=>resume&&mode.startsWith('recent:')&&!ids.includes(resume)?[...ids,resume]:ids,[ids,resume,mode])
 const missing=useMemo(()=>{
   const present=new Set(listed?.rows.map(storedId))
   return listed?wanted.filter(id=>!present.has(id)):[]
 },[listed,wanted])
 const older=useProfileResults(profiles,(profile,signal)=>shortcutRows(profile,missing,[],listed?.cursor,signal),
   [owner,profile,missing.join('\0')],[version],online&&missing.length>0,{id:'shortcuts:'+owner+missing.join('\0'),domain:'sessions',retainKey:'shortcuts:'+owner})
 const found=older.value?.results.get(profile)
 const page=useMemo(()=>listed&&{
   rows:[...listed.rows,...(found??[]).filter(row=>missing.includes(storedId(row)!))],more:listed.more},[listed,found,missing])
 const {rows,shown}=useMemo(()=>{
   if(!page)return {rows:new Map<string,SessionRow>(),shown:[],more:0}
   const marks=sessionListMarks(profile)
   const map=new Map<string,SessionRow>()
   const mainSid=threads[keyFor(profile)]?.sid
   for(const row of page.rows){
     const sid=storedId(row)
     if(!sid||threads[keyFor(profile,sid)]?.archived||primaryChat(row,bot.session,mainSid)||pending.some(p=>p.profile===profile&&p.sid===sid))continue
     map.set(sid,mergeSession(map.get(sid),row))
   }
   // A task link supplies the title and route, never an extra slot under the bot.
   for(const task of tasks??[]){
     const sid=task.id
     const row=map.get(sid)
     if(mode==='off'||primaryChat(task,bot.session,mainSid)||threads[keyFor(profile,sid)]?.archived||
        (row&&!ordinaryChat(row))||pending.some(p=>p.profile===profile&&p.sid===sid)){
       map.delete(sid)
       continue
     }
     map.set(sid,task)
   }
   const list=underBot([...map].filter(([id,r])=>ordinaryChat(r)&&ordinaryChat({id,source:threads[keyFor(profile,id)]?.source||marks[id]?.source})).map(([sid,row])=>{
     const key=keyFor(profile,sid),thread=threads[key]
     const task=isTaskRow(row)
     return {sid,task,name:row.title||row.root_title||thread?.title||uiText('Untitled chat'),time:(task&&thread?.rows.at(-1)?.time)||millis(row.last_active_at??row.started_at),
      running:!!(row.running||thread?.running||chatWorking(cards,thread,sid,row.id,row.session_id)),unread:!!(unread?.has(sid)||thread?.unread||(row.unread??marks[sid]?.unread)),
      pinned:!!(row.pinned??marks[sid]?.pinned),attention:needs.has(key)}
   }),mode,ids,{resume})
   return {rows:map,...list}
 },[page,profile,bot.session,threads,pending,cards,needs,mode,ids,tasks,unread,resume])
 useLayoutEffect(()=>{
   onRows(shown.length>0)
   return ()=>onRows(false)
 },[onRows,shown.length])
 return <div className="bot-children" role="group" aria-label={uiText('Chats under %@').replace('%@',()=>bot.name)}
   data-line={line} style={{'--chat-line':chatLineTint(bot)} as React.CSSProperties}>
  {menu.view}
  {!online?<small>{uiText('Offline')}</small>:!page&&<small role="status">{uiText('Loading chats…')}</small>}
  {shown.map((c,i)=>{
    const key=keyFor(profile,c.sid),row=rows.get(c.sid)!,t=threads[key]
    const current=selected===key
    const live=!c.task&&online&&t?.profile===profile&&t.sid===c.sid&&t.requested&&!t.branch&&!protectedChat(row)&&!protectedChat(t)
    const q=live&&!current&&reply!==key&&!readOnly&&preview&&!outsideChat(row)&&!outsideChat(chatOrigin(t))?simpleQuestion(t):undefined
    const inline=q?.choices&&q.choices.length>=2&&q.choices.length<=4?q:undefined
    const detail=q&&!inline&&preview
      ?notificationPreview(questionParts(q.title).title,90)
      :childPreview(c,row,t,key,preview)
    const alerts=live&&t.running&&!c.attention?turnAlerts(t):undefined
    return <div key={c.sid} className="bot-child" data-state={c.attention?'attention':c.unread?'unread':undefined}>
      <button type="button" data-chat-key={keyFor(profile,c.sid)} aria-current={current||undefined}
         {...(c.task ? undefined : fileSpring({profile,sid:c.sid},()=>selectBot(profile,c.sid)))}
        onKeyDown={c.task?undefined:keyboardContext}
        onContextMenu={c.task?undefined:e=>menu.open(e,bot,{...row,running:c.running,unread:c.unread,pinned:c.pinned},shortcutAction(bot,c.sid))}
        className={c.unread?'unread':''} title={c.name} onClick={()=>void selectBot(profile,c.sid)}>
        <ChatBranch first={!i} chat={c}/>
        {c.task&&<ListChecks size={14} aria-hidden="true"/>}
        {c.attention?<MessageCircle size={13} className="attention" aria-label={uiText("Needs you")}/>:c.pinned?<Pin size={12} aria-label={uiText('Pinned')}/>:
         c.sid===resume?<History size={13} aria-label={uiText('Last opened')}/>:null}
        <span className="bot-child-text">
          <span className="ellipsis">{c.name}</span>
          {detail&&!inline&&<small className="ellipsis">{detail}</small>}
        </span>
         {c.task&&c.unread?<span className="unread-dot" role="img" aria-label={uiText("Unread")}/>:c.unread&&<span className="sr-only">{uiText("Unread")}</span>}
      </button>
      {alerts&&<div className="bot-turn-alerts" title={alertHint}>
        <Bell size={13}/>
        <Select label={uiText('Alerts for %@').replace('%@',()=>c.name)+'. '+alertHint} value={alerts}
          options={[['normal',uiText('When done')],['problems',uiText('Only problems')]]}
          change={value=>setTurnAlerts(key,t,value==='problems'?'problems':'normal')}/>
      </div>}
      {inline&&<Prompt inline key={JSON.stringify([key,inline.id,inline.generation,inline.frame])} chatKey={key} q={inline} t={t}/>}
    </div>
  })}
  <div className="bot-chat-actions">
    <button type="button" aria-label={uiText('All chats with %@').replace('%@',()=>bot.name)} disabled={!online||recording} onClick={()=>modal('sessions',profile)}>{shown.length>0&&<ChatLineMark style={line} height={30} first={false} last more status="quiet"/>}{uiText('All chats')}</button>
    {!readOnly&&<button type="button" aria-label={uiText('New chat with %@').replace('%@',()=>bot.name)} disabled={recording} onClick={()=>startDraft(profile)}>{uiText('New chat')}</button>}
  </div>
 </div>
}

type Child = import('../shared/chatPlacement').SidebarChat
export function BotChatRows({label,shown,more,partial,selected,open,history,context,children,face,files}:{
 label:string; shown:Child[]; more:number; partial:boolean; selected?:(sid:string)=>boolean
 open:(sid:string)=>void; history:()=>void; context?:(e:React.MouseEvent<HTMLButtonElement>,c:Child)=>void; children?:React.ReactNode
 face?:Pick<Face,'color'>&Partial<Pick<Face,'head'>>
 /** What takes files held over a chat. Only this window's own chats do. */
 files?:(sid:string)=>React.HTMLAttributes<HTMLElement>
}){
 const line=useHQ(s=>chatLine(s.prefs.appearance[chatLineKey]))
 const box=useRef<HTMLDivElement>(null)
 const [height,measure]=useState(30)
 const some=shown.length>0
 // Rows share one height, which follows the text size.
 useLayoutEffect(()=>{
  const row=box.current?.querySelector('button')
  if(!row)return
  const read=()=>measure(row.offsetHeight||30)
  read()
  const watch=new ResizeObserver(read)
  watch.observe(row)
  return ()=>watch.disconnect()
 },[some])
 if(!some)return null
 const rest=more>0||partial
 const draw=(index:number,c?:Child)=><ChatLineMark style={line} height={height+1} first={!index} last={index===shown.length-(rest?0:1)}
   more={!c} status={c?lineStatus(c):'quiet'}/>
 return <div ref={box} className="bot-children" role="group" aria-label={'Chats under '+label} data-line={line}
  style={{'--chat-line':chatLineTint(face)} as React.CSSProperties}>
  {children}
  {shown.map((c,i)=><button type="button" key={c.sid} {...(c.task?undefined:files?.(c.sid))} aria-current={selected?.(c.sid)}
    onKeyDown={context&&!c.task?keyboardContext:undefined}
    onContextMenu={context&&!c.task?e=>context(e,c):undefined}
    className={c.unread?'unread':''} title={c.name} onClick={()=>open(c.sid)}>
    {draw(i,c)}
    {c.task&&<ListChecks size={14} aria-hidden="true"/>}
    {c.attention?<MessageCircle size={13} className="attention" aria-label={uiText("Needs you")}/>:c.pinned&&shown.length>1?<Pin size={12}/>:null}
    <span className="ellipsis">{c.name}</span>
    {c.task&&c.running&&<span role="img" aria-label={uiText("Working")}>…</span>}
    {c.task&&c.unread?<span className="unread-dot" role="img" aria-label={uiText("Unread")}/>:c.unread&&<span className="sr-only">{uiText("Unread")}</span>}
  </button>)}
  {rest&&<button type="button" onClick={history}>{draw(shown.length)}{partial?uiText("All chats"):more+' more'}</button>}
 </div>
}
