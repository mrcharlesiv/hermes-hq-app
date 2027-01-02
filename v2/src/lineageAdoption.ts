import { drafts } from './chatOwner'
import { chatTabBooks } from './chatTabState'
import { filesSavedFor, waitingForFiles } from './continuity'
import { lockedSession, useSessionChanges } from './sessionChanges'
import { cacheKey, forgetMetadata, sessionListMarks, sessionMarks } from './sessionMetadata'
import { gatewayScope } from './sessionReads'
import { keyFor } from './shared/identity'
import {
  draftHeld,
  listedAliases,
  moveDraft,
  moveMark,
  moveTabOrder,
  watchLineage,
  type LineageAlias,
  type LineageRow,
} from './shared/lineageMove'
import type { Thread } from './shared/types'
import { get, selectBot, sessionDirectoryOwnerScope, set, setSideUnread, useHQ } from './store'
import { editDraft } from './threadViews'
import { moveTabDestination } from './windowTabSync'

// One owner for state that an earlier build saved under a compacted chat's
// newest segment. A list of this gateway names the chat by its root and reports
// the segment; the tab, pin, read mark and draft then move once, inside this
// window's own account. Nothing is matched by title, text or time.
type Waiting = LineageAlias & { profile: string; scope: string; owner: string }
const waiting = new Map<string, Waiting>()
// Every window's top tabs are asked to move once per run of the app.
const published = new Set<string>()
let timer: ReturnType<typeof setTimeout> | undefined

const scopeNow = () => gatewayScope(get().host, get().gatewayTabs?.id)
// Attachments, a send that is queued or not yet confirmed, and a recording
// belong to the id they started under. Moving them could send twice.
const sending = (t?: Thread) =>
  !!t && (!!t.submitting || t.queued.length > 0 || !!t.held || t.rows.some((row) => row.delivery))
const unsent = (t?: Thread) => sending(t) || (!!t && (t.files.length > 0 || !!t.links?.length || !!t.quoted))
function inProgress(profile: string, tip: string, root: string) {
  const s = get()
  const old = keyFor(profile, tip)
  const now = keyFor(profile, root)
  const t = s.threads[old]
  // An old tab that is on screen moves once the person leaves it. One that
  // could not open has nothing to interrupt.
  const shown = (s.key === old && !t?.error) || s.reply?.key === old || s.panelChat?.key === old
  return shown || s.recording === old || s.recording === now || waitingForFiles(s, old) || waitingForFiles(s, now) ||
    filesSavedFor(old,s.chatOwner) !== false || unsent(t) || sending(s.threads[now]) || !!t?.running || !!t?.loading || !!t?.prompts.length ||
    lockedSession(profile, tip) || lockedSession(profile, root)
}
// Cheap, so a list that keeps reporting a moved chat costs nothing.
function saved(item: Waiting) {
  const { profile, tip, owner } = item
  const s = get()
  const book = chatTabBooks().book(owner)
  const tab = (t: { profile: string; sid?: string; gateway?: string }) =>
    t.profile === profile && t.sid === tip && (t.gateway === undefined || t.gateway === s.gatewayTabs?.id)
  return book.kept.has(tip) || book.closed.has(tip) || book.order.includes(tip) || book.used.has(tip) ||
    Object.hasOwn(sessionListMarks(profile), tip) || !!s.sideUnread.get(profile)?.has(tip) ||
    !!s.threads[keyFor(profile, tip)] || s.windowTabs.some(tab) || s.windowHistory.history.some(tab) ||
    !!s.gatewayTabs?.tabs.some(tab) || draftHeld(drafts(), profile, tip)
}

function adopt(item: Waiting) {
  const { profile, tip, root } = item
  const id = JSON.stringify([item.owner, tip, root])
  if (scopeNow() !== item.scope || sessionDirectoryOwnerScope(profile) !== item.owner) {
    waiting.delete(id)
    return
  }
  const first = !published.has(id)
  const had = saved(item)
  if (!first && !had) return
  if (inProgress(profile, tip, root)) {
    waiting.set(id, item)
    return
  }
  const old = keyFor(profile, tip)
  const now = keyFor(profile, root)
  // The draft first: every later step only renames.
  const draft = draftHeld(drafts(), profile, tip) ? moveDraft(drafts(), profile, tip, root) : { draft: '', moved: false }
  if (!draft) {
    waiting.set(id, item)
    return
  }
  waiting.delete(id)
  if (draft.moved) {
    forgetMetadata('hq.draft:' + old)
    forgetMetadata('hq.draft:' + now)
  }
  if (Object.hasOwn(sessionListMarks(profile), tip)) {
    const marks = sessionMarks(profile)
    if (moveMark(marks, item)) {
      try {
        localStorage.setItem(cacheKey(profile), JSON.stringify(marks))
      } catch {
        /* The mark stays under the old id and the next read moves it. */
      }
      forgetMetadata(cacheKey(profile))
    }
  }
  const books = chatTabBooks()
  const book = books.book(item.owner)
  if (moveTabOrder(book, tip, root)) books.save(item.owner, book)
  if (get().sideUnread.get(profile)?.has(tip)) {
    setSideUnread(profile, tip)
    if (item.unread !== false) setSideUnread(profile, root, true)
  }
  const current = get().key === old
  if (draft.moved || (get().threads[old] && !current))
    set((s) => {
      const threads = { ...(draft.moved ? editDraft(s.threads, now, draft.draft) : s.threads) }
      if (s.key !== old) delete threads[old]
      return { threads }
    })
  moveTabDestination(profile, tip, root, first)
  published.add(id)
  if (published.size > 1024) published.delete(published.values().next().value!)
  if (had) useSessionChanges.setState((s) => ({ localRevision: (s.localRevision ?? 0) + 1 }))
  // Only an old tab that failed to open is still on screen here.
  if (current)
    void selectBot(profile, root, true).then(() => {
      if (get().key !== old && get().threads[old])
        set((s) => {
          const threads = { ...s.threads }
          delete threads[old]
          return { threads }
        })
    })
}

function retry() {
  timer = undefined
  for (const item of [...waiting.values()]) adopt(item)
}

let started = false
export function startLineageAdoption() {
  if (started) return
  started = true
  watchLineage((profile) => {
    const scope = scopeNow()
    const owner = sessionDirectoryOwnerScope(profile)
    return (rows: LineageRow[]) => {
      for (const alias of listedAliases(rows)) adopt({ ...alias, profile, scope, owner })
    }
  })
  // A postponed chat moves as soon as its work is done or the person leaves it.
  useHQ.subscribe((s, p) => {
    if (!waiting.size || timer !== undefined) return
    if (s.key !== p.key || s.threads !== p.threads || s.recording !== p.recording || s.reply !== p.reply ||
        s.panelChat !== p.panelChat || s.restoringFiles !== p.restoringFiles)
      timer = setTimeout(retry, 300)
  })
  useSessionChanges.subscribe((s, p) => {
    if (waiting.size && timer === undefined && (s.busy !== p.busy || s.pending !== p.pending)) timer = setTimeout(retry, 300)
  })
}
