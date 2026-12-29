import { uiText } from '../shared/localization'
import { botActivities, botKinds, type BotActivity, type BotKind, type BotSort } from '../shared/botView'
import { placement } from '../shared/chatPlacement'
import { placementLabels } from './BotChats'
import type { Action } from './ui'

export type BotViewChoices = {
  kind: BotKind; activity: BotActivity; sort: BotSort; flat: boolean
  visibility: 'all' | 'pins' | 'none'; pinnedLook: 'faces' | 'rows'; chatsUnder: string; showHidden: boolean
}
/** The whole Filter and sort Bots menu, for the ordinary list and All Gateways alike. */
export function botViewMenu(view: BotViewChoices, change: (patch: Partial<BotViewChoices>) => void): Action[] {
  function choices<T>(values: readonly (readonly [T, string])[], current: T, pick: (value: T) => void): Action[] {
    return values.map(([value, label]) => ({ label, choice: 'radio' as const, checked: current === value, action: () => pick(value) }))
  }
  const items: Action[] = [
    { label: uiText('Show'), sub: choices(botKinds, view.kind, kind => change({ kind })) },
    { label: uiText('Activity'), sub: choices(botActivities, view.activity, activity => change({ activity })) },
    ...botArrangeMenu(view.sort, view.flat, patch => change({
      ...(patch.botSort ? { sort: patch.botSort } : {}), ...(patch.flatBots !== undefined ? { flat: patch.flatBots } : {}),
    })),
    { label: uiText('Bots in sidebar'), sub: choices([['all', 'All Bots'], ['pins', 'Pinned Bots only'], ['none', 'None']] as const,
      view.visibility, visibility => change({ visibility })) },
    { label: uiText('Pinned Bots'), sub: choices([['faces', uiText('Faces')], ['rows', uiText('Rows')]] as const,
      view.pinnedLook, pinnedLook => change({ pinnedLook })) },
    { label: uiText('Chats under Bots'), sub: choices(placementLabels(), placement(view.chatsUnder), chatsUnder => change({ chatsUnder })) },
    { label: uiText('Show hidden Bots'), choice: 'checkbox', checked: view.showHidden,
      action: () => change({ showHidden: !view.showHidden }) },
  ]
  if (view.kind !== 'all' || view.activity !== 'all')
    items.push({ label: uiText('Clear filters'), divider: true, action: () => change({ kind: 'all', activity: 'all' }) })
  return items
}

// The ordinary Bots page and All Gateways use the same choices, with different
// preference owners. Neither caller can change the other surface's settings.
export function botArrangeMenu(sort: BotSort, flat: boolean, change: (patch: {botSort?: BotSort; flatBots?: boolean})=>void): Action[] {
  return [
    {label:uiText('Sort by'),divider:true,sub:([
      ['recent','Recent activity'],['manual','Manual'],
    ] as const).map(([value,label])=>({label:uiText(label),choice:'radio',checked:sort===value,action:()=>change({botSort:value})}))},
    {label:uiText('Group by'),sub:([
      [false,'Sections'],[true,'None'],
    ] as const).map(([value,label])=>({label:uiText(label),choice:'radio',checked:flat===value,action:()=>change({flatBots:value})}))},
  ]
}
