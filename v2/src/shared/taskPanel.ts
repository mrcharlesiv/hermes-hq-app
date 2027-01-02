// An open task sits to the right of the lists and a narrow task list, its chat to the right of that.
export const taskColumns = { sidebar: 220, list: 280, panelMin: 300, panel: 390, panelMax: 560, gap: 16 }
/** Side by side: the narrowest each column may be, and where extra room goes (the chat first). */
export const chatColumns = { sidebar: 220, list: 260, listMax: 360, detail: 300, detailMax: 420, chat: 340, chatFirst: 520, gap: 12 }
/** Panel width, or the whole page when the window cannot hold all the columns. */
export function panelColumns(width: number, sidebar: boolean) {
  const { list, panelMin, panel, panelMax, gap } = taskColumns
  const taken = list + gap + (sidebar ? taskColumns.sidebar + gap : 0)
  // Not measured yet: let the stylesheet's own widths stand.
  if (!width) return { panelOnly: false, panel: 0 }
  if (width - taken < panelMin) return { panelOnly: true, panel: 0 }
  return { panelOnly: false, panel: Math.round(Math.min(width - taken, panelMax, Math.max(panel, width * 0.44))) }
}
export type TaskLayout = { view: 'columns' | 'panel' | 'page'; sidebar: boolean; panel: number; detail: number; chat: number }
/** `chat` asks for the chat beside the details. The lists fold away first when that is what it takes. */
export function taskLayout(width: number, sidebar: boolean, chat: boolean): TaskLayout {
  const c = chatColumns
  if (chat && width) {
    const need = c.list + c.detail + c.chat + 2 * c.gap
    const keep = sidebar && width >= need + c.sidebar + c.gap
    let extra = width - need - (keep ? c.sidebar + c.gap : 0)
    if (extra >= 0) {
      const take = (most: number) => { const part = Math.min(extra, most); extra -= part; return part }
      const first = c.chat + take(c.chatFirst - c.chat)
      const detail = c.detail + take(c.detailMax - c.detail)
      take(c.listMax - c.list)
      return { view: 'columns', sidebar: keep, panel: 0, detail: Math.floor(detail), chat: Math.floor(first + extra) }
    }
  }
  const single = panelColumns(width, sidebar)
  return { view: single.panelOnly ? 'page' : 'panel', sidebar, panel: single.panel, detail: 0, chat: 0 }
}
