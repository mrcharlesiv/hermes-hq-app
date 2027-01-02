import {MessageCircle} from 'lucide-react'
import {navigationIcons} from './NavigationIcon'
import {uiText} from '../shared/localization'
export type TabStatus=''|'Needs you'|'Working'|'Unread'
export function tabStatus(tab:{needs?:boolean;working?:boolean;unread?:boolean}):TabStatus{
 return tab.needs?'Needs you':tab.working?'Working':tab.unread?'Unread':''
}
export function TabStatusDot({status,announce=false}:{status:TabStatus;announce?:boolean}){
 if(!status)return null
 return <span className="tab-status" data-state={status} role={announce?'img':undefined}
  aria-label={announce?uiText(status):undefined} aria-hidden={announce?undefined:true}/>
}
// Both strips reserve the same icon canvas even when status is absent. The
// existing left-hand close target replaces only the glyph, never this canvas.
export function TabLeading({session,status='',announce=false}:{session:boolean;status?:TabStatus;announce?:boolean}){
 const Icon=session?MessageCircle:navigationIcons.bots
 return <span className="tab-type-icon"><Icon size={14} aria-hidden="true"/><TabStatusDot status={status} announce={announce}/></span>
}
