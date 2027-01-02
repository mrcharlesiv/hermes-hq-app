import type { MouseEvent } from 'react'
import { History, MoreHorizontal } from 'lucide-react'
import { uiText } from '../shared/localization'
import { Button } from './ui'

/** Shared supported toolbar controls; each callback already names its chat owner. */
export function ChatToolbarActions({ history, expanded, disabled, actions }: {
  history?: () => void
  expanded: boolean
  disabled?: boolean
  actions: (event: MouseEvent<HTMLButtonElement>) => void
}) {
  return <>
    {history && <Button plain icon={History} label={uiText('Chats')} title={uiText('Chat history')} onClick={history}/>}
    <Button plain icon={MoreHorizontal} label={uiText('Chat actions')} aria-haspopup="menu"
      aria-expanded={expanded} disabled={disabled} onClick={actions}/>
  </>
}
