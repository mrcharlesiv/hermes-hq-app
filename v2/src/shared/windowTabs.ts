import { keyFor } from './identity'
import {sessionName,namedTitle} from './sessionPresentation'
import type { GatewayTabRoute } from './gatewayTabs'

// A draft key is meaningful only inside its owning renderer. Never persist or
// forward it with the list of saved conversations.
export type WindowTab = {
  profile: string
  sid?: string
  draftKey?: string
  draftPosition?: number
  title?: string
  pinned?: boolean
  used?: number
  gateway?: string
  busy?: boolean
  unread?: boolean
  needs?: boolean
}
export type WindowRoute = GatewayTabRoute & { draftKey?: string }
export type WindowHistory = { history: WindowRoute[]; index: number }
export type TabBook = WindowHistory & { tabs: WindowTab[] }

export const localTabKey = (tab: WindowTab) => tab.draftKey ?? keyFor(tab.profile, tab.sid)
export const windowTabKey = (tab: WindowTab) =>
  tab.gateway === undefined ? localTabKey(tab) : JSON.stringify([tab.gateway, localTabKey(tab)])
export const sessionTab = (tab: WindowTab) => !!(tab.sid || tab.draftKey)
export const sameRoute = (a: WindowRoute | undefined, b: WindowRoute) =>
  !!a && a.page === b.page && windowTabKey(a) === windowTabKey(b)

export function visit(book: WindowHistory, route: WindowRoute, target?: number): WindowHistory {
  if (target !== undefined && sameRoute(book.history[target], route))
    return { history: book.history, index: target }
  if (sameRoute(book.history[book.index], route)) return book
  const history = [...book.history.slice(0, book.index + 1), route].slice(-40)
  return { history, index: history.length - 1 }
}

// Keep the cursor on the same destination when a Bot or session disappears.
export function filterHistory(book: WindowHistory, keep: (route: WindowRoute) => boolean): WindowHistory {
  const history = book.history.filter(keep)
  if (history.length === book.history.length) return book
  return {
    history,
    index: Math.max(history.length ? 0 : -1, book.history.slice(0, book.index + 1).filter(keep).length - 1),
  }
}

// Profile lifecycle changes apply to this account even while its combined
// strip is hidden. A session change must leave the parent Bot untouched.
// `moved` names the id a saved chat now goes by. Its tab keeps its place and
// pin, and a second tab for the same chat is folded into it.
export type TabDestinationChange = { profile: string; sid?: string; rename?: string; moved?: string }
function moveTabSession(book: TabBook, profile: string, tip: string, root: string, gateway?: string): TabBook {
  const saved = (sid: string) => (t: WindowTab) =>
    (gateway === undefined || t.gateway === gateway) && !t.draftKey && t.profile === profile && t.sid === sid
  const old = saved(tip)
  if (tip === root || (!book.tabs.some(old) && !book.history.some(old))) return book
  const first = book.tabs.find(old)
  const twin = first && book.tabs.find(saved(root))
  const used = Math.max(first?.used ?? 0, twin?.used ?? 0)
  const merged = first && {
    ...first,
    sid: root,
    ...(namedTitle(twin?.title) ? { title: twin!.title } : {}),
    ...(twin?.pinned ? { pinned: true } : {}),
    ...(first.used !== undefined || twin?.used !== undefined ? { used } : {}),
  }
  const tabs = first ? book.tabs.flatMap((t) => (t === first ? [merged!] : t === twin || old(t) ? [] : [t])) : book.tabs
  const history: WindowRoute[] = []
  let index = book.index
  book.history.forEach((entry, at) => {
    const route = old(entry) ? { ...entry, sid: root } : entry
    if (!history.length || !sameRoute(history.at(-1), route)) history.push(route)
    else if (at <= book.index) index--
  })
  return { tabs, history, index }
}
export function changeTabDestination(book: TabBook, change: TabDestinationChange, gateway?: string): TabBook {
  const { profile, sid, rename } = change
  if (change.moved !== undefined) return sid && !rename ? moveTabSession(book, profile, sid, change.moved, gateway) : book
  const owned = (t: WindowTab) => gateway === undefined || t.gateway === gateway
  const affected = (t: WindowTab) => owned(t) && t.profile === profile && (!sid || t.sid === sid)
  if (!book.tabs.some(affected) && !book.history.some(affected)) return book
  const keep = (t: WindowTab) => (rename ? !owned(t) || t.profile !== rename : !affected(t))
  function update<T extends WindowTab>(tab: T): T {
    if (!rename || !affected(tab)) return tab
    return {
      ...tab,
      profile: rename,
      ...(tab.draftKey ? { draftKey: rename + tab.draftKey.slice(profile.length) } : {}),
    }
  }
  const { history, index } = filterHistory(book, keep)
  return { history: history.map(update), index, tabs: book.tabs.filter(keep).map(update) }
}

// Pinned tabs lead the strip. Bot chats come before sessions within each half.
export const windowTabGroup = (tab: WindowTab) => (tab.pinned ? 0 : 2) + (sessionTab(tab) ? 1 : 0)

export function groupWindowTabs(tabs: WindowTab[]) {
  return [...tabs].sort((a, b) => windowTabGroup(a) - windowTabGroup(b))
}

export function pinWindowTab(tabs: WindowTab[], id: string, pinned: boolean, used = Date.now()) {
  return groupWindowTabs(tabs.map((t) => (windowTabKey(t) === id ? { ...t, pinned, used } : t)))
}

// A shared strip contains saved sessions only. Remember each draft's position
// within the session group in its own window, never in the shared snapshot.
export function mergeDraftTabs(saved: WindowTab[], drafts: WindowTab[]) {
  if (!drafts.length) return saved
  const sessions = saved.filter(sessionTab)
  for (const draft of drafts) sessions.splice(draft.draftPosition ?? sessions.length, 0, draft)
  return groupWindowTabs([...saved.filter((tab) => !sessionTab(tab)), ...sessions])
}

// Apply an edit of the visible strip to a book that also holds hidden tabs.
export function mergeHiddenTabs(book: WindowTab[], edited: WindowTab[], visible: (tab: WindowTab) => boolean) {
  const rest = [...edited]
  const tabs = book.flatMap((tab) => (visible(tab) ? rest.splice(0, 1) : [tab]))
  return groupWindowTabs([...tabs, ...rest])
}

export function localDraftTabs(tabs: WindowTab[]) {
  return tabs
    .filter(sessionTab)
    .flatMap((tab, draftPosition) =>
      tab.draftKey ? [tab.draftPosition === draftPosition ? tab : { ...tab, draftPosition }] : [],
    )
}

export function readWindowTabs(input: unknown): WindowTab[] {
  if (!Array.isArray(input)) return []
  const tabs = new Map<string, WindowTab>()
  for (const item of input) {
    if (typeof item?.profile !== 'string' || !item.profile || item.draftKey || item.gateway !== undefined)
      continue
    if (item.sid !== undefined && (typeof item.sid !== 'string' || !item.sid)) continue
    const tab = {
      profile: item.profile,
      sid: item.sid,
      pinned: item.pinned === true,
      title: typeof item.title === 'string' ? namedTitle(item.title)||undefined : undefined,
      used: Number.isSafeInteger(item.used) && item.used >= 0 ? item.used : 0,
    }
    tabs.set(windowTabKey(tab), tab)
  }
  return groupWindowTabs([...tabs.values()])
}

export type SessionNameRow={id:string;title?:string|null;root_title?:string|null;preview?:string|null;last_reply?:string|null}
// Change labels only. Preserve object identity, order, recency, history and all
// navigation/limit fields when a directory read knows more than an old tab.
export function relabelSessionTabs(tabs:WindowTab[],profile:string,gateway:string|undefined,rows:SessionNameRow[],hint:(id:string)=>string|undefined=()=>undefined){
 const names=new Map(rows.map(row=>[row.id,row]))
 return tabs.map(tab=>{
  const row=tab.profile===profile&&tab.sid&&(tab.gateway===undefined||tab.gateway===gateway)?names.get(tab.sid):undefined
  if(!row||!tab.sid)return tab
  const title=sessionName(row,hint(tab.sid)||namedTitle(row.title)||namedTitle(row.root_title)||namedTitle(tab.title))
  return title==='Untitled chat'||title===tab.title?tab:{...tab,title}
 })
}
export function rememberWindowTab(tabs: WindowTab[], tab: WindowTab, previousKey = windowTabKey(tab)) {
  const id = windowTabKey(tab)
  const old = tabs.find((t) => windowTabKey(t) === previousKey)
  if (!old) return groupWindowTabs([...tabs, {...tab,title:namedTitle(tab.title)||undefined}])
  const updated = { ...old, ...tab, title: namedTitle(tab.title) || namedTitle(old.title) || undefined, draftKey: tab.draftKey }
  if (!updated.draftKey) delete updated.draftPosition
  return groupWindowTabs(tabs.flatMap((t) => (t === old ? [updated] : windowTabKey(t) === id ? [] : [t])))
}

export function moveWindowTab(tabs: WindowTab[], from: string, to: string) {
  const start = tabs.findIndex((t) => windowTabKey(t) === from)
  const end = tabs.findIndex((t) => windowTabKey(t) === to)
  if (start < 0 || end < 0 || start === end || windowTabGroup(tabs[start]) !== windowTabGroup(tabs[end])) return tabs
  const next = [...tabs]
  next.splice(end, 0, ...next.splice(start, 1))
  return next
}

// Measure only at launch and on new opens. Resizing must never close a tab.
export function windowTabLimit(available: number) {
  if (available <= 0) return 10
  const reserve = available > 720 ? Math.min(120, Math.round(available * 0.1)) : 0
  return Math.min(10, Math.max(6, Math.floor((available - reserve) / 210)))
}
export function trimWindowTabs(
  tabs: WindowTab[],
  limit: number,
  selected: string | undefined,
  busy: (tab: WindowTab) => boolean,
) {
  const unpinned = tabs.filter((t) => !t.pinned)
  const excess = unpinned.length - limit
  if (excess <= 0) return tabs
  const idle = unpinned
    .filter((t) => windowTabKey(t) !== selected && !busy(t))
    .sort((a, b) => (a.used ?? 0) - (b.used ?? 0))
  const remove = new Set(idle.slice(0, excess))
  return remove.size ? tabs.filter((t) => !remove.has(t)) : tabs
}
