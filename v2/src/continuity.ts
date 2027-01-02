import { chatPort } from './chatSources'
import { partition } from './deliveryBook'
import { windowOwner } from './chatOwner'
import { draftRef, localDraft } from './chatOwner'
import { sameDraft, releasedTarget, unsent } from './shared/unsent'
import { threadList } from './threadViews'
import type { State } from './store'
import type { Attachment, Thread } from './shared/types'
import { recentChat, rosterCopy, type DraftRef, type Shelf } from './shared/continuity'
import { emptyThread } from './shared/messages'
import { keyFor } from './shared/identity'
import { readDraftTitle } from './draftTitle'

type ReadState = ()=>State
type WriteState = (change:Partial<State>)=>void
type Subscribe = (f:(s:State,before:State)=>void)=>()=>void
type ReadDraft = (key:string)=>string

export function warmStart(data: Shelf, readDraft:ReadDraft, last?:string):Partial<State>|undefined {
  const threads: Record<string,Thread>={}
  let selected = data.selected
  for (const c of data.chats) {
    const key = c.sid || c.requested ? c.key : c.localKey ?? localDraft(c.key)
    if (data.selected === c.key) selected = key
    const fresh = sameDraft(key,c.profile)
    const draftTitle = fresh ? readDraftTitle(key) : undefined
    const t={...emptyThread(c.profile,c.requested), sid:c.sid,title:fresh ? draftTitle || 'New chat' : c.title,draftTitle,rows:c.rows,cachedAt:fresh ? undefined:c.savedAt,draft:readDraft(key)}
    threads[key]=t
  }
  const active=threads[selected]?.profile
  if(!active || !data.bots.some(b=>b.id===active))return
  // The Bot selection and draft are saved synchronously. Closing a gateway
  // immediately after typing can leave the offline copy one selection behind.
  if (last && last !== active && data.bots.some(b => b.id === last && !b.hidden)) {
    const key = keyFor(last)
    if (threads[key]?.draft ?? readDraft(key)) {
      // Leave a missing thread absent so the live roster loads its history on boot.
      return { bots: data.bots, active: last, key, threads }
    }
  }
  return {bots:data.bots,active,key:selected,threads}
}
export function shelfEntries(state:Pick<State,'threads'|'key'>) {
  return Object.entries(state.threads)
    .filter(([key,t])=>!t.branch && !t.submitting && !t.error && (t.sid|| sameDraft(key,t.profile)))
    .sort(([a,l],[b,r])=>a===state.key?-1:b===state.key?1:(r.rows.at(-1)?.time??0)-(l.rows.at(-1)?.time??0))
    .slice(0,24)
}
export function snapshot(state:State):Shelf {
  let selected = state.key
  const chats = shelfEntries(state).map(([key,t]) => {
    const ref = t.sid ? { key, profile:t.profile } : draftRef(t.profile,key)
    if (key === state.key) selected = ref.key
    return { ...recentChat(ref.key,t,t.cachedAt), ...ref }
  })
  return {selected, bots:rosterCopy(state.bots),chats}
}

export async function readRecent(get:ReadState,set:WriteState,readDraft:ReadDraft) {
  void window.hq.call('offlineCopies',{on:get().prefs.offlineChats}).catch(()=>{})
  if (!get().prefs.offlineChats || get().bots.length) return
  const data=await window.hq.call('recentChats',undefined)
  if(!data || get().bots.length || !get().prefs.offlineChats)return
  const view=warmStart(data,readDraft,get().prefs.last)
  if(view) set(view)
}

// A new reply has no server session or shelf entry. Keep its verified
// selection separate until the user opens the matching parent and anchor.
const fileBooks = partition(windowOwner, () => ({
  replySelections: new Map<string, { owner: string; files: Attachment[]; links?: string[] }>(),
  selections: undefined as Set<string> | undefined,
  restoring: undefined as Set<string> | undefined,
  warned: false,
}))
function replyOwner(state: State, profile: string) {
  const h = state.host
  return JSON.stringify([profile, h?.gatewayId, h?.favoriteAccountDigest, h?.account?.provider, h?.account?.user])
}
export function takeReplySelection(state: State, key: string, profile: string) {
  const { replySelections } = fileBooks(state.chatOwner)
  const saved = replySelections.get(key)
  replySelections.delete(key)
  if (saved && saved.owner === replyOwner(state, profile) && state.bots.some(b => b.id === profile))
    return { files: saved.files, links: saved.links }
}
export const waitingForFiles = (state: State, key: string) =>
  state.restoringFiles === 'index' || !!state.restoringFiles?.has(key)
// Which chats have a saved file or link selection. Unknown until the sealed
// index has been read once; a caller that must not separate files from their
// chat waits for it.
export const filesSavedFor = (key: string, owner = windowOwner()) => fileBooks(owner).selections?.has(key)
export function persistFiles(key:string,profile:string,files:Attachment[],warn:(message:unknown)=>void,links?:string[], ref?: DraftRef, owner = windowOwner()) {
  ref ??= draftRef(profile,key,owner)
  const book = fileBooks(owner)
  const { restoring, replySelections, selections } = book
  restoring?.add(key)
  replySelections.delete(key)
  if (files.length || links?.length) selections?.add(key)
  else selections?.delete(key)
  return chatPort(owner).call('draftFiles',{...ref,ids:files.map(f=>f.id),links}).then(()=>true,()=>{
    if(!book.warned) warn('Couldn’t save attachments. Keep this chat open or choose them again after restart.')
    book.warned=true
    return false
  })
}
export async function restoreAttachments(get: ReadState, set: WriteState, readDraft: ReadDraft, valid: () => boolean) {
  const generation = crypto.randomUUID()
  const touched = new Set<string>()
  const owner = get().chatOwner, port = chatPort(owner), book = fileBooks(owner)
  const { replySelections } = book
  book.restoring = touched
  book.selections = undefined
  replySelections.clear()
  set({ restoringFiles: 'index' })
  const threads = get().threads
  let host = get().host
  const current = () => {
    const state = get()
    // The first host read can race the first roster on launch.
    host ??= state.host
    return state.chatOwner === owner && book.restoring === touched && valid() && state.status === 'online' && (!host || !!state.host) &&
      state.host?.gatewayId === host?.gatewayId && state.host?.favoriteAccountDigest === host?.favoriteAccountDigest &&
      state.host?.account?.provider === host?.account?.provider && state.host?.account?.user === host?.account?.user
  }
  // Capture selection identity before indexing. Typing changes the thread,
  // but leaves the file and link selections intact.
  const eligible = ({ key, profile }: DraftRef, before = threads[key]) => {
    const now = get().threads[key]
    return current() && !touched.has(key) && get().bots.some(b => b.id === profile) &&
      (!now || now.profile === profile) && !now?.submitting && !now?.files.length && !now?.links?.length &&
      (!before || (now?.files === before.files && now?.links === before.links))
  }
  let opened = false
  try {
    const index = await port.call('draftIndex', { generation })
    opened = index.length > 0
    if (!current()) return
    const stored = index.filter(({key}) => !key.includes('::reply-') || unsent(key) || releasedTarget(key))
      .map(({key,profile,localKey,...row}) => ({...row, profile, key: localKey ?? localDraft(key,owner),
        disk: localKey ? {key,profile,localKey} : {key,profile}}))
    book.selections = new Set(stored.map(row => row.key))
    if (!opened) return
    const waiting = new Map(stored.map(row => [row.key, row]))
    const pending = new Set(stored.filter(row => eligible(row)).map(row => row.key))
    set({ restoringFiles: new Set(pending) })
    let failed = false
    const worker = async () => {
      while (waiting.size && current()) {
        const row = waiting.get(get().key) ?? waiting.values().next().value!
        const { key, profile, links } = row
        waiting.delete(key)
        const before = get().threads[key]
        const sid = key.slice(keyFor(profile).length)
        try {
          if (!eligible(row)) continue
          const checked = await port.call('restoreFiles', { generation, ...row.disk }).catch(() => undefined)
          if (!eligible(row, before)) continue
          // Never enable sending just the text after a failed file check.
          // Reuse the existing missing-file affordance, with no file grants.
          if (!checked) failed = true
          const files = checked ?? row.labels.map(file => ({...file, missing: true}))
          if (!files.length && !links?.length) continue
          if (sid.startsWith('reply-') && !get().threads[key]) {
            replySelections.set(key, { owner: replyOwner(get(), profile), files, links })
            continue
          }
          const thread = get().threads[key] ?? {
            ...emptyThread(profile, sid && !sid.startsWith('draft-') ? sid : undefined),
            draft: readDraft(key),
          }
          set({ threads: { ...get().threads, [key]: { ...thread, files, links } } })
        } catch {
          failed = true
        } finally {
          if (pending.delete(key) && current()) set({ restoringFiles: new Set(pending) })
        }
      }
    }
    await Promise.all(Array.from({ length: Math.min(3, waiting.size) }, worker))
    if (failed && current()) throw Error('Unable to restore file selections.')
  } finally {
    if (book.restoring === touched && get().chatOwner === owner) {
      book.restoring = undefined
      set({ restoringFiles: undefined })
    }
    if (opened) await port.call('restoreFiles', { generation, finish: true })
  }
}

export function watchContinuity(get:ReadState, subscribe:Subscribe,warn:(msg:unknown)=>void) {
  let pending: ReturnType<typeof setTimeout>|undefined
  let unavailable=false
  // Include selection and sanitized content, excluding only the capture clock.
  // Main handles keep/clear in IPC order and atomically replaces the sealed file.
  let last: { signature: string } | undefined
  const flush=()=>{
    clearTimeout(pending)
    pending=undefined
    const s=get()
    if (!s.prefs.offlineChats || !s.bots.length || s.status!=='online' || !s.threads[s.key] || s.threads[s.key].cachedAt || s.threads[s.key].submitting)return
    const data=snapshot(s)
    if (!data.chats.length)return
    const signature = JSON.stringify(data, (key, value) => key === 'savedAt' ? undefined : value)
    if (last?.signature === signature) return
    const attempt = { signature }
    last = attempt
    void window.hq.call('keepChats',data).catch(()=>{
      if (last === attempt) last = undefined
      if(!unavailable) warn('Couldn’t save recent chats for offline use. Check secure storage in Settings.')
      unavailable=true
    })
  }
  const stop=subscribe((state,old)=>{
    const t=state.threads[state.key]
    const before=old.threads[old.key]
    if (state.host?.gatewayId !== old.host?.gatewayId || state.host?.account !== old.host?.account)
      last = undefined
    if(old.prefs.offlineChats && !state.prefs.offlineChats) {
      last = undefined
      clearTimeout(pending)
      pending=undefined
      void window.hq.call('clearChats',undefined).then(()=>window.hq.call('offlineCopies',{on:false})).catch(warn)
      return
    }
    if(!old.prefs.offlineChats && state.prefs.offlineChats)void window.hq.call('offlineCopies',{on:true}).catch(warn)
    if(!state.prefs.offlineChats || !t || state.status!=='online')return
    const backgroundSettled = threadList(state) !== threadList(old) && Object.keys(state.threads).some(key => {
      if (key === state.key) return false
      const next = state.threads[key], prior = old.threads[key]
      return next !== prior && !next.running && !next.submitting &&
        (prior?.submitting || prior?.running || next.rows !== prior?.rows)
    })
    if (backgroundSettled || t.rows!==before?.rows || state.key!==old.key || state.status!==old.status ||
        t.cachedAt!==before?.cachedAt || t.submitting!==before?.submitting || state.bots!==old.bots ||
        !old.prefs.offlineChats) {
      // A sustained token stream must not trigger encryption on every frame.
      if(!pending) pending=setTimeout(flush,t.running?2600:480)
    }
  })
  const leaving=()=>flush()
  window.addEventListener('pagehide',leaving)
  return ()=>{stop();leaving(); window.removeEventListener('pagehide',leaving)}
}
