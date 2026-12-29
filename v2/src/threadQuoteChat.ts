import type {QuoteChat} from './quoteJump'
import type {State} from './store'

type Store = {get: () => State; set: (change: Partial<State>) => void; earlier: (key: string) => Promise<void>}

/** An ordinary or side chat as the quote jump reads it. */
export function threadQuoteChat(key: string, side: boolean, {get, set, earlier}: Store): QuoteChat {
  const sid = get().threads[key]?.sid
  const shown = () => {
    const state = get(), thread = state.threads[key]
    return (state.key === key || state.reply?.key === key) && thread?.sid === sid ? thread : undefined
  }
  return {
    rows: () => shown()?.rows,
    more: () => !!shown()?.next,
    older: () => earlier(key),
    // The main transcript mounts and unfolds a focused row, as search does.
    reveal: id => {
      const state = get()
      if (!side) { if (state.key === key) set({find: false, focusMessage: id}); return }
      // A thread pane holds only its replies; what it inherited is in the chat beside it.
      const source = shown()?.rows.find(row => row.id === id)
      const rows = (state.key ? state.threads[state.key]?.rows : undefined) ?? []
      const there = rows.find(row => row.id === id) ??
        rows.findLast(row => row.role === source?.role && row.text === source?.text)
      const pane = document.querySelector<HTMLElement>('.chat:not(dialog .chat) .transcript')
      if (!there || !pane) return
      // Closing the thread would drop a recording made in it.
      if (state.panelChat && state.recording && pane.closest('[inert]')) return
      // A narrow window or the task chat column covers the chat with the thread, so close it.
      set({find: false, focusMessage: there.id, ...(pane.closest('[inert]') && {reply: undefined})})
      return {pane, id: there.id}
    },
  }
}
