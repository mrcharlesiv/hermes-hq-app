import { Pin, PinOff } from 'lucide-react'
import { uiText } from '../shared/localization'
import { shortcuts } from '../shared/chatPlacement'
import { get, pref } from '../store'
import type { Action } from './ui'

// Chats added under a Bot with the former Show under command. They stay listed
// there until Unpin chat, and are never written to the gateway as pins.
function saved(profile: string, id: string) {
  return shortcuts(get().prefs.sessionPrefs.botChatShortcuts).some((r) => r.profile === profile && r.id === id)
}
function forget(profile: string, id: string) {
  const p = get().prefs.sessionPrefs
  pref({ sessionPrefs: { ...p,
    botChatShortcuts: shortcuts(p.botChatShortcuts).filter((r) => r.profile !== profile || r.id !== id) } })
}

// `disabled` covers gateway writes. Removing a saved chat alone needs none.
export function pinAction(
  profile: string,
  id: string,
  pinned: boolean,
  disabled: boolean,
  write: (action: 'pin' | 'unpin') => void,
): Action {
  const listed = saved(profile, id)
  const on = pinned || listed
  return {
    label: on ? uiText('Unpin chat') : uiText('Pin chat'),
    icon: on ? PinOff : Pin,
    disabled: disabled && (pinned || !listed),
    action: () => {
      if (listed) forget(profile, id)
      if (pinned) write('unpin')
      else if (!listed) write('pin')
    },
  }
}
