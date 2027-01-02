import { botViewSort, type BotActivity, type BotKind, type BotSort } from './botView'
import type { BrowseSection } from './gateways'

export type AllGatewayList = {sort: BotSort; flat: boolean; kind: BotKind; activity: BotActivity; visibility: 'all'|'pins'|'none'; hidden: boolean}
type Single = {botSort?: BotSort; rowOrder: string[]; flatBots?: boolean; botVisibility?: AllGatewayList['visibility']; showHiddenBots?: boolean}
export function initialAllGatewayList(single: Single, saved?: unknown): AllGatewayList {
  const value = saved && typeof saved === 'object' ? saved as Partial<AllGatewayList> : {}
  return {sort: value.sort === 'recent' || value.sort === 'manual' ? value.sort : botViewSort(single.botSort,single.rowOrder),
    flat: typeof value.flat === 'boolean' ? value.flat : !!single.flatBots,
    // Show and Activity are temporary, as in the single view: a restart never leaves Bots filtered out.
    kind: 'all', activity: 'all',
    visibility: (['all','pins','none'] as const).find(id => id === value.visibility) ?? single.botVisibility ?? 'all',
    hidden: typeof value.hidden === 'boolean' ? value.hidden : single.showHiddenBots !== false}
}

// Presentation only: keep the broker's exact Bot/offer objects. No ordering or
// section choice can invent a destination or move a Bot to another source.
// Sections follow the order their gateway saved, as its own list does. `empty`
// keeps this window's created sections on screen.
export function allGatewayGroups(source: BrowseSection, prefs: Pick<AllGatewayList,'sort'|'flat'>, saved: string[] = source.sections ?? [], empty = false) {
  if(source.state !== 'online' || source.sleeping)return []
  const rank=(bot:BrowseSection['bots'][number])=>bot.order ?? source.bots.indexOf(bot)
  const rows=[...source.bots].sort((a,b)=>Number(!!b.pinned)-Number(!!a.pinned) || (a.pinned || prefs.sort==='manual'
    ? rank(a)-rank(b)
    : (b.lastActive ?? 0)-(a.lastActive ?? 0)))
  if(prefs.flat)return [{key:'all',name:'',bots:rows}]
  const pins=rows.filter(b=>b.pinned),members=rows.filter(b=>!b.pinned)
  const used=source.bots.filter(b=>!b.pinned).map(b=>b.section || 'Bots')
  const groups=[...new Set([...saved,...used])].filter(name=>used.includes(name) || empty && saved.includes(name) && name!=='Unassigned')
    // Unassigned is the fallback block, not a user-arranged section. Move it
    // last without disturbing saved section order or each block's Bot order.
    .sort((a,b)=>Number(a==='Unassigned')-Number(b==='Unassigned'))
  return [...(pins.length?[{key:'pins',name:'Pinned Bots',bots:pins}]:[]),
    ...groups.map(name=>({key:'section:'+name,name,bots:members.filter(b=>(b.section || 'Bots')===name)}))]
}

type Rankable = {id:string; primary?:boolean}
/** A gateway's own pin order: its main profile first, then the saved order. */
export function pinRanks(bots: Rankable[], saved: string[]) {
  const main = bots.find(b=>b.primary)?.id
  const order = [...(main ? [main] : []), ...saved.filter(id => id !== main)]
  const rank = (id:string) => { const at = order.indexOf(id); return at < 0 ? order.length : at }
  return new Map([...bots].sort((a,b)=>rank(a.id)-rank(b.id)).map((b,index)=>[b.id,index]))
}

/** Every connected gateway's pins, in gateway order and each one's own order. */
export function sharedPins(sections: BrowseSection[]) {
  return sections.flatMap(source => source.state !== 'online' || source.sleeping ? [] : source.bots
    .filter(bot => bot.pinned)
    .map((bot,index) => ({source, bot, rank: bot.pinOrder ?? bot.order ?? index}))
    .sort((a,b) => a.rank - b.rank)
    .map(({source,bot}) => ({source, bot})))
}
