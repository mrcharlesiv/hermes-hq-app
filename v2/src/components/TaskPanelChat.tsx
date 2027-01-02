import { useEffect, useLayoutEffect, useRef } from 'react'
import { closePanelChat, openPanelChat, useHQ } from '../store'
import { conversationFrame } from '../threadViews'
import { ChatPane } from './Chat'
import { ReplyPane } from './ReplyPane'
import { TaskBrowserAsk } from './TaskBrowser'
import { Spinner } from './ui'

let switched = 0

/** The window's own chat, shown beside the Tasks list. Same thread, draft and read rules as everywhere else. */
export function TaskPanelChat({ profile, sid, focus, refused }: {
  profile: string; sid: string
  /** The person asked for the chat, so it takes the keyboard. Opening a task alone leaves it where it is. */
  focus: boolean
  refused: () => void
}) {
  const bot = useHQ((s) => s.bots.find((b) => b.id === profile))
  const t = useHQ((s) => (s.panelChat?.key === s.key ? conversationFrame(s.threads[s.key]) : undefined))
  const reply = useHQ((s) => s.reply)
  // A chat still being resumed knows only the session it asked for.
  const ready = !!bot && t?.profile === profile && (t.sid === sid || t.requested === sid)
  const refuse = useRef(refused)
  refuse.current = refused
  // Leaving the panel, closing it or switching to the details returns the window to its own chat.
  useLayoutEffect(() => {
    let mounted = true
    const show = () => void openPanelChat(profile, sid).then((opened) => { if (!opened && mounted) refuse.current() })
    // Stepping quickly through tasks loads the chat it stops on, not every chat on the way.
    const now = Date.now(), wait = focus || now - switched > 250 ? 0 : 200
    switched = now
    const timer = wait ? window.setTimeout(show, wait) : undefined
    if (!wait) show()
    return () => {
      mounted = false
      window.clearTimeout(timer)
      closePanelChat()
    }
  }, [profile, sid])
  useEffect(() => {
    if (!ready || !focus) return
    const at = document.activeElement
    if (at === document.body || at?.closest('.task-detail'))
      document.querySelector<HTMLElement>('.task-side-chat #composer')?.focus({ preventScroll: true })
  }, [ready, focus])
  if (!ready) return <div className="empty-state" role="status"><Spinner size={22} /></div>
  // A thread covers the chat, which stays mounted so a quote can lead back into it.
  return <>
    <TaskBrowserAsk bot={bot} sid={sid} />
    <ChatPane key={sid} panel t={t} bot={bot} showInfo={false} covered={!!reply} />
    {reply && <ReplyPane key={reply.key} bot={bot} reply={reply} />}
  </>
}
