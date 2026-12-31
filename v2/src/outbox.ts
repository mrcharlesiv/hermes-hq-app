import { chatPort } from './chatSources'
import { partition, matchesThread } from './deliveryBook'
import { gatewayScope } from './sessionReads'
import { useMemo } from 'react'
import { create } from 'zustand'
import { persistFiles } from './continuity'
import { draftRef, localDraft } from './chatOwner'
import { unsent } from './shared/unsent'
import { errorText, keyFor } from './shared/identity'
import { readOnlyMessage } from './shared/readOnly'
import { emptyThread } from './shared/messages'
import { isHQ, isOpenClaw } from './shared/availability'
import { typedSend } from './shared/busyMode'
import { chatQueue, type OutboxItem, type OutboxRequest } from './shared/outbox'
import { plainSending, withKept } from './shared/hqSending'
import { quoteMarkdown } from './shared/replyTo'
import { uiText } from './shared/localization'
import type { Attachment, Message, Outgoing, Thread } from './shared/types'
import { returnNote, setLink } from './sideThreads'
import { settlingSend } from './shared/settlingSend'
import { canProbeQueue, captureOrigin, currentOrigin, projected, get, keepUnsent, restoreSend, loadChat, read, sendQueued, set, setDraft, toast, update, useHQ } from './store'

/** `saving` has the messages for HQ's own Bots that this computer is still storing. */
export const useOutbox = create<{ items: OutboxItem[]; saving: OutboxItem[]; editing?: string }>(() => ({
  items: [],
  saving: [],
}))
const queueFor = (key: string) => chatQueue(useOutbox.getState().items, key)
const ownHQ = () => isHQ(get().host)

/** What a chat must be before a message can leave it. A Bot Chat and a side chat wait; a group or a new thread cannot. */
export function canQueue(thread: Thread) {
  return (
    !get().host?.readOnly &&
    !thread.readonly &&
    !thread.archived &&
    !thread.branch &&
    !thread.profile.startsWith('room:')
  )
}
const away = (thread: Thread) => !!thread.cachedAt || get().status !== 'online'
const busy = (thread: Thread) => thread.loading || thread.submitting || thread.rows.some(settlingSend) || (!!thread.requested && !thread.sid)
/** OpenClaw takes plain words during a reply. Anything else waits here until the reply ends, as on iPhone. */
const afterReply = (thread: Thread) =>
  thread.running && isOpenClaw(get().host) && !ownHQ() && !typedSend(thread, 'queue')
/** True when the composer's message should wait here instead of going to the gateway now. */
export function mustQueue(thread: Thread, key: string, items = useOutbox.getState().items) {
  if (!canQueue(thread) || thread.draft.trimStart().startsWith('/')) return false
  // A live opening preview is not a verified destination. Keep the words in
  // the composer, not a queue which could leave when the attach completes.
  // A requested side chat already has its own fixed destination, even
  // before the first page arrives. It may queue; drain still verifies it.
  if (thread.loading && !thread.requested && get().status === 'online' && !isOpenClaw(get().host) &&
      (!thread.rows.length || get().gatewayTabs?.presentation)) return false
  if (thread.error && !away(thread)) return false
  if (ownHQ() && chatQueue(useOutbox.getState().saving, key).length) return true
  // One that was not sent to HQ's own Bot waits for the person alone. The next one doesn't.
  const ahead = chatQueue(items, key).filter((item) => !ownHQ() || !item.paused)
  return away(thread) || busy(thread) || afterReply(thread) || ahead.length > 0
}

// A new chat's draft key becomes a session key after its first message. Later
// messages in the queue follow it, including one still being saved.
const moved = partition(() => get().chatOwner, () => new Map<string, { to: string; at: number }>())
const reads = partition(() => get().chatOwner, (): { version: number; refreshing?: Promise<void> } => ({ version: 0 }))
async function call(request: OutboxRequest) {
  const owner = get().chatOwner
  const state = reads(owner)
  const mine = ++state.version
  const clock = new Map(disconnected(owner))
  const items = await chatPort(owner).call('outbox', 'key' in request
    ? { ...request, ...draftRef(request.profile,request.key,owner) } : request)
  if (owner && owner !== get().chatOwner) return
  if (mine === state.version) {
    // A verified roster may have replaced every native client, with only
    // default reporting ready. A list begun before a later edge is stale.
    if (request.action === 'list') reconcileSockets(items, clock)
    accept(items)
  }
  // Main applies these operations synchronously in IPC order. A stale list
  // must not recursively invalidate the newer read that already covers it.
  else if (request.action !== 'list' && request.action !== 'move') void refresh()
}
/** Where a message waits is never said about HQ's own Bots, also not in an error. */
export const sayError = (e: unknown) => toast(ownHQ() ? plainSending(errorText(e)) : e)
function refresh() {
  const owner = get().chatOwner, state = reads(owner)
  return (state.refreshing ??= Promise.resolve()
    .then(() => {
      state.refreshing = undefined
      if (owner && owner !== get().chatOwner) return
      const { status, bots } = get()
      return call({
        action: 'list',
        ...(status === 'online' && { profiles: bots.filter((b) => !b.members).map((b) => b.id) }),
      })
    })
    .then(goOn)
    .catch(sayError))
}
const restart = partition(() => get().chatOwner, () => ({ resumed: false }))
/** HQ's own Bots get what was still waiting when HQ quit, without another press. */
async function goOn() {
  const owner = get().chatOwner
  if (restart(owner).resumed || !ownHQ() || get().status !== 'online' || !get().bots.length) return
  restart(owner).resumed = true
  const paused = useOutbox.getState().items.filter((item) => item.paused)
  for (const item of paused) {
    if (owner !== get().chatOwner) return
    await resumeQueue(item)
  }
}
function accept(items: OutboxItem[]) {
  const next: OutboxItem[] = []
  const moves = new Set<string>()
  for (const row of items) {
    const item = row.requested ? row : { ...row, key: row.localKey ?? localDraft(row.key,get().chatOwner) }
    const target = moved().get(item.key)
    const saving = useOutbox.getState().saving.some((row) => row.id === item.id && row.key === target?.to)
    if (!target || (!saving && !unsent(item.key)?.id && item.time > target.at)) {
      next.push(item)
      continue
    }
    // One move for the whole queue. Don't drain an optimistic copy of the
    // head: it has already handed off and may no longer be on disk.
    if (moves.has(item.key)) continue
    moves.add(item.key)
    void call({ action: 'move', profile: item.profile, key: item.key, to: target.to }).catch(toast)
  }
  useOutbox.setState({ items: next })
  schedule()
}
export function moveQueue(profile: string, key: string, to: string, owner = get().chatOwner) {
  moved(owner).set(key, { to, at: Date.now() })
  if (owner !== get().chatOwner) {
    void chatPort(owner).call('outbox', {action:'move', ...draftRef(profile,key,owner), to}).catch(() => {
      // The retained move is also applied when this owner next lists the queue.
    })
    return
  }
  const { items, saving } = useOutbox.getState()
  if (saving.some((item) => item.key === key && item.profile === profile))
    useOutbox.setState({ saving: saving.map((item) => (item.key === key ? { ...item, key: to } : item)) })
  if (items.some((item) => item.key === key && item.profile === profile)) accept(items)
}

// HQ's own Bots take every message, however fast they follow each other. Each one leaves the message box and shows in
// the chat before it is stored, and they are stored in the order they were written.
let storing: Promise<unknown> = Promise.resolve()
/** The files of a message that waits here, for its bubble. Only their names are stored outside the main process. */
const keptFiles = new Map<string, Attachment[]>()
function keepMessage(key: string, thread: Thread, payload: Outgoing) {
  const { profile, id, text } = payload
  const item: OutboxItem = {
    id,
    profile,
    key,
    requested: thread.requested,
    text,
    files: payload.files.map((file) => file.name),
    time: Date.now(),
    paused: false,
  }
  if (payload.files.length) keptFiles.set(id, payload.files)
  useOutbox.setState((s) => ({ saving: [...s.saving, item] }))
  update(key, { draft: '', files: [], links: undefined, quoted: undefined })
  const owner = get().chatOwner, port = chatPort(owner)
  const work = storing.then(async () => {
    const place = useOutbox.getState().saving.find((row) => row.id === id)?.key ?? key
    try {
      if (get().chatOwner !== owner) {
        await port.call('outbox', { ...entryOf(payload), action: 'add', ...draftRef(profile, place, owner), requested: thread.requested })
        return
      }
      await call({ ...entryOf(payload), action: 'add', key: place, requested: thread.requested })
      if (get().chatOwner !== owner) return
      // The text that a restart would bring back is dropped once the message itself is stored.
      if (!get().threads[place]?.draft) setDraft('', place)
      if (thread.files.length || thread.links?.length) {
        const now = get().threads[place]
        void persistFiles(place, profile, now?.files ?? [], toast, now?.links)
      }
    } catch (e) {
      keptFiles.delete(id)
      if (get().chatOwner === owner) keepUnsent(place, payload, e)
    } finally {
      useOutbox.setState((s) => ({ saving: s.saving.filter((row) => row.id !== id) }))
      schedule()
    }
  })
  storing = work
  return work
}
const entryOf = ({ profile, id, text, roomThread, fresh, draftTitle, project, model, seedThread, replyTo, files }: Outgoing) => ({
  profile,
  id,
  text,
  roomThread,
  fresh,
  draftTitle,
  project,
  model,
  seedThread,
  replyTo,
  files: files.map((file) => file.id),
})
/** The one message with this id that waits here for a chat with one of HQ's own Bots. */
export const keptItem = (id: string) =>
  ownHQ() ? useOutbox.getState().items.find((item) => item.id === id) : undefined
/** Puts a message that could not go out back in the message box. */
export async function editKept(item: OutboxItem) {
  const owner = get().chatOwner
  const payload = await chatPort(owner).call('outboxDraft', { profile: item.profile, id: item.id })
  if (!payload || owner !== get().chatOwner) return false
  if (!restoreSend(item.key, payload, payload.files)) return false
  await cancelQueued(item)
  return true
}
const noItems: OutboxItem[] = []
/** The chat as the person sees it: a message that waits here for its chat is one more bubble at the end. */
export function useSentRows(key: string, rows: Message[]) {
  const hq = useHQ((s) => isHQ(s.host))
  const items = useOutbox((s) => (hq ? s.items : noItems))
  const saving = useOutbox((s) => (hq ? s.saving : noItems))
  return useMemo(() => {
    const waiting = [...items, ...saving.filter((row) => !items.some((item) => item.id === row.id))]
    return withKept(rows, chatQueue(waiting, key), (id) => keptFiles.get(id))
  }, [key, rows, items, saving])
}

const adding = partition(() => get().chatOwner, () => new Set<string>())
export async function queueMessage(key: string, thread: Thread, payload: Outgoing) {
  if (ownHQ()) return keepMessage(key, thread, payload)
  // A second Return while the first is being saved must not queue the same words twice.
  const owner = get().chatOwner, pending = adding(owner)
  if (pending.has(key)) return
  pending.add(key)
  try {
    const { profile, id, text, roomThread, fresh, draftTitle, project, model, seedThread, replyTo } = payload
    await call({
      action: 'add',
      profile,
      key,
      id,
      text,
      roomThread,
      fresh,
      draftTitle,
      project,
      model,
      seedThread,
      replyTo,
      requested: thread.requested,
      session: !isOpenClaw(get().host) && !payload.command && !payload.steerGeneration && !payload.correctionOnly
        ? thread.storedId || thread.sid || thread.requested : undefined,
      files: payload.files.map((file) => file.id),
    })
    if (owner !== get().chatOwner) return
    // Sending again also restarts a queue that was paused.
    if (queueFor(key).some((item) => item.paused)) await call({ action: 'resume', profile, key, session: thread.storedId || thread.sid })
    if (owner !== get().chatOwner) return
    const now = get().threads[key]
    if (now?.draft === thread.draft) setDraft('', key)
    if (now && now.files === thread.files && now.links === thread.links) {
      update(key, { files: [], links: undefined })
      if (thread.files.length || thread.links?.length) void persistFiles(key, profile, [], toast, undefined, undefined, get().chatOwner)
    }
    if (now?.quoted === thread.quoted) update(key, { quoted: undefined })
    toast(uiText('Queued'))
  } catch (e) {
    toast(e)
  } finally {
    pending.delete(key)
    schedule()
  }
}
export const cancelQueued = (item: OutboxItem) =>
  call({ action: 'remove', profile: item.profile, id: item.id })
export const editQueued = (item: OutboxItem, text: string) =>
  call({ action: 'edit', profile: item.profile, id: item.id, text })
export const resumeQueue = (item: OutboxItem) =>
  call({ action: 'resume', profile: item.profile, key: item.key,
    ...(ownHQ() && { id: item.id }),
    ...(!isOpenClaw(get().host) && { session: get().threads[item.key]?.storedId || get().threads[item.key]?.sid }),
  })
const pauseItem = (item: OutboxItem, key = item.key) =>
  call({ action: 'pause', profile: item.profile, key, ...(ownHQ() && { id: item.id }) })
/** Only OpenClaw's queue waits here during a reply. Hermes keeps its own, with its own Stop and Send. */
export const canStopFor = (thread?: Thread) =>
  !!thread?.running &&
  !!thread.sid &&
  isOpenClaw(get().host) &&
  !ownHQ() &&
  get().status === 'online' &&
  canQueue(thread) &&
  !away(thread) &&
  !busy(thread)
/** Stops the reply, then sends this message ahead of the rest of the queue. */
export async function stopAndSendQueued(item: OutboxItem) {
  const { profile, key, id } = item
  await call({ action: 'first', profile, id })
  await call({ action: 'resume', profile, key })
  const thread = get().threads[key]
  // The reply ended meanwhile, so the queue is already going on with this message.
  if (!thread || !canStopFor(thread)) return
  urgent().add(key)
  try {
    await window.hq.rpc(profile, 'session.interrupt', {
      session_id: thread.sid!,
      execution_generation: thread.generation,
    })
  } catch (e) {
    if (get().threads[key]?.running) {
      urgent().delete(key)
      throw e
    }
    return
  }
  if (get().threads[key]?.running) update(key, { activity: 'Stopping…' })
  window.setTimeout(() => {
    if (get().threads[key]?.running) void loadChat(key, true)
  }, 1500)
}
export function holdQueued(id?: string) {
  const item = id && useOutbox.getState().items.find(row=>row.id===id)
  if (item && item.session) pauseQueue(item.key)
  useOutbox.setState({ editing: id })
  if (!id) schedule()
}

/** True when a side chat still has messages waiting here. */
export const hasQueued = (profile: string, sid: string) =>
  useOutbox
    .getState()
    .items.some(
      (item) => item.profile === profile && (item.requested === sid || item.key === keyFor(profile, sid)),
    )
/** Stop holds what waits behind the reply until the person resumes or sends again, as on iPhone. */
export function pauseQueue(key: string) {
  // What a person wrote to one of HQ's own Bots is answered after Stop, and after one message that could not be sent.
  if (ownHQ()) return
  const item = queueFor(key)[0]
  if (!item || item.paused) return
  // Fence the drain synchronously; the IPC pause receipt arrives on a later tick.
  useOutbox.setState(({ items }) => ({ items: items.map(row =>
    row.key === key && row.profile === item.profile ? { ...row, paused: true } : row) }))
  void call({ action: 'pause', profile: item.profile, key }).catch(toast)
}

/** The same hold for a book that is not shown: its queue is not in this view. */
export function holdQueue(profile: string, key: string, owner = get().chatOwner) {
  if (owner === get().chatOwner) return pauseQueue(key)
  void chatPort(owner).call('outbox', { action: 'pause', ...draftRef(profile,key,owner) }).catch(() => {})
}

const draining = partition(() => get().chatOwner, () => new Set<string>())
/** Chats that changed while their queue was being read. */
const again = partition(() => get().chatOwner, () => new Set<string>())
const reopened = partition(() => get().chatOwner, () => new Set<string>())
let scheduled = false
/** Look again after anything that could free a chat. Cheap when nothing waits. */
function schedule() {
  if (scheduled || !useOutbox.getState().items.length) return
  scheduled = true
  queueMicrotask(() => {
    scheduled = false
    if (get().status !== 'online') return reopened().clear()
    for (const key of new Set(useOutbox.getState().items.map((item) => item.key))) void drain(key)
  })
}
const head = (key: string) => {
  const queue = queueFor(key)
  const first = ownHQ() ? queue.find((item) => !item.paused) : queue[0]
  return first && !first.paused && useOutbox.getState().editing !== first.id ? first : undefined
}
function open(key: string, item: OutboxItem) {
  if (get().threads[key]) return get().threads[key]
  if (!get().bots.some((bot) => bot.id === item.profile && !bot.members)) return
  const thread: Thread = {
    ...emptyThread(item.profile, item.requested),
    draft: read('draft:' + key, ''),
    ...(item.project && { draftProject: item.project, title: item.project.name }),
  }
  set((s) => ({ threads: { ...s.threads, [key]: thread } }))
  return thread
}
const free = (thread?: Thread) =>
  !!thread &&
  get().status === 'online' &&
  canQueue(thread) &&
  !away(thread) &&
  !busy(thread) &&
  !thread.error &&
  !thread.held &&
  !(thread.running && isOpenClaw(get().host) && !ownHQ())
// Words OpenClaw already holds for the next reply start it a moment after this one ends. They were written first,
// so what waits here goes after them.
const settleTime = 1500
const replying = partition(() => get().chatOwner, () => new Set<string>())
/** Chats whose next message was chosen with Stop and Send. It does not wait behind words OpenClaw holds. */
const urgent = partition(() => get().chatOwner, () => new Set<string>())
const settling = partition(() => get().chatOwner, () => new Map<string, ReturnType<typeof setTimeout>>())
function settled(key: string, thread?: Thread) {
  if (ownHQ()) return true
  if (thread?.running && isOpenClaw(get().host)) {
    clearTimeout(settling().get(key))
    settling().delete(key)
    replying().add(key)
    return false
  }
  if (urgent().delete(key)) {
    clearTimeout(settling().get(key))
    settling().delete(key)
    replying().delete(key)
    return true
  }
  if (!replying().has(key)) return true
  const owner = get().chatOwner
  if (!settling().has(key))
    settling().set(
      key,
      setTimeout(() => {
        settling(owner).delete(key)
        replying(owner).delete(key)
        if (owner === get().chatOwner) schedule()
      }, settleTime),
    )
  return false
}
// A live reconnect owns its own timer. A terminal exit has no such owner;
// only a runnable head may ask for a quiet verification of its own chat.
const delays = [1000, 3000, 8000]
type Fence = { verify: Set<string>; reconnecting: boolean; due: number; tries: number; reading?: boolean; timer?: ReturnType<typeof setTimeout> }
const disconnected = partition(() => get().chatOwner, () => new Map<string,Fence>())
export function queueConnection(profile: string, state: 'online' | 'reconnecting' | 'offline', owner = get().chatOwner) {
  const book = disconnected(owner), old = book.get(profile)
  clearTimeout(old?.timer)
  const verify = old?.verify ?? new Set<string>()
  if (state === 'offline' && owner === get().chatOwner) {
    for (const row of useOutbox.getState().items) if (row.profile === profile) verify.add(row.key)
  }
  if (state === 'online' && !verify.size) book.delete(profile)
  else if (state === 'online' && old) {
    old.timer = undefined
    old.reconnecting = false
    old.due = Date.now()
  } else {
    const tries = old?.tries ?? 0
    book.set(profile, { verify, reconnecting: state === 'reconnecting', tries, due: Date.now() + delays[Math.min(tries, delays.length-1)] })
  }
  if (owner === get().chatOwner) schedule()
}
export function queueVerified(profile: string, key: string) {
  const fence = disconnected().get(profile)
  if (!fence) return
  fence.verify.delete(key)
  queueConnection(profile,'online')
}
function reconcileSockets(items: OutboxItem[], clock: Map<string,Fence>) {
  for (const [profile, fence] of disconnected()) {
    if (clock.get(profile) !== fence) continue
    const state = items.find(row => row.profile === profile)?.socket
    if (!state) continue
    if (state === 'reconnecting') {
      if (!fence.reconnecting) queueConnection(profile,'reconnecting')
    } else if (fence.reconnecting && state !== 'connecting') {
      // Ready or replaced via another path is permission to verify, not send.
      queueConnection(profile,'offline')
    }
  }
}
function verifyQueue(key: string, thread: Thread, fence: Fence) {
  if (fence.reconnecting || fence.reading || fence.timer || thread.submitting || !canProbeQueue(thread)) return
  const owner = get().chatOwner
  fence.verify.add(key)
  const remaining = fence.due - Date.now()
  if (remaining > 0) {
    fence.timer = setTimeout(() => {
      fence.timer = undefined
      if (get().chatOwner === owner) schedule()
    }, remaining)
    return
  }
  fence.reading = true
  fence.tries++
  void loadChat(key,true,undefined,false,false,undefined,'queue').finally(() => {
    fence.reading = false
    fence.due = Date.now() + delays[Math.min(fence.tries, delays.length-1)]
    if (owner === get().chatOwner && disconnected().get(thread.profile) === fence) schedule()
  })
}
// Only meaningful while main still owns the original unsent queue row.
export function queueUnavailable(error: unknown) {
  const reason = errorText(error)
  return reason === readOnlyMessage || reason === 'Wait for the Bot change to finish.' ||
    reason === 'Reopen the original conversation first.' ||
    /\b(disconnected|(?:connection|socket) (?:lost|closed|reset|dropped)|ECONNRESET|network error)\b/i.test(reason)
}
async function drain(key: string) {
  const item = head(key)
  if (!item || get().status !== 'online') return
  if (!get().bots.some(b => b.id === item.profile && !b.members && !b.hidden)) return
  if (draining().has(key)) return void again().add(key)
  const source = captureOrigin(item.profile)
  if (!source) return
  draining().add(key)
  let started = false
  try {
    let thread = open(key, item)
    if (!thread || thread.profile !== item.profile || thread.submitting) return
    const fence = disconnected().get(item.profile)
    if (fence && (fence.reconnecting || !fence.verify.size || fence.verify.has(key))) return verifyQueue(key,thread,fence)
    if (!settled(key, thread) || thread.loading || thread.locked !== undefined) return
    // A chat in the background keeps its offline copy until something opens it.
    if (!reopened().has(key) && (thread.cachedAt || thread.error || !thread.sid) && !key.includes('::draft-')) {
      reopened().add(key)
      await loadChat(key, true)
      if (!currentOrigin(source,item.profile)) return
      thread = get().threads[key]
    }
    if (item.session && thread.sid && !thread.loading && !away(thread) &&
        (thread.sid !== item.session || (thread.storedId || thread.sid) !== item.session)) return pauseQueue(key)
    if (!free(thread) || (item.session && (!thread.sid || !get().bots.some(b=>b.id===item.profile && !b.members && !b.hidden)))) return
    const before = thread
    const payload = await chatPort(source.owner).call('outboxDraft', { profile: item.profile, id: item.id })
    if (!currentOrigin(source,item.profile)) return
    if (!payload) {
      await refresh()
      if (currentOrigin(source,item.profile) && head(key)?.id===item.id) {
        // Refreshing notifies the drain too. Keep this one in charge until
        // the next check, and only while this same row is still waiting.
        await new Promise(resolve=>setTimeout(resolve,3000))
      }
      return
    }
    thread = get().threads[key]
    if (!currentOrigin(source,item.profile) || thread?.profile !== item.profile || !matchesThread(before,thread) ||
        payload.profile !== item.profile || payload.id !== item.id || !free(thread) || head(key)?.id !== item.id || payload.text !== item.text) return
    if (payload.files.some((file) => file.missing)) {
      await pauseItem(item, key)
      return toast(
        ownHQ()
          ? uiText('An attachment is missing. Edit the message and attach the file again.')
          : uiText('An attachment in a queued message is missing. Cancel the message and attach the file again.'),
      )
    }
    const note = payload.text && !payload.seedThread ? returnNote(thread) : undefined
    started = true
    // OpenClaw has no reply field. The engine is not always known while the message is written.
    const quoted = isOpenClaw(get().host) ? payload.replyTo : undefined
    await sendQueued(key, {
      ...payload,
      ...(quoted && { text: quoteMarkdown(quoted) + payload.text, replyTo: undefined }),
      fresh: payload.fresh && !thread.sid,
      ...(note && { threadNote: note.text }),
    })
    const visible = projected(source)
    const table = visible ? get().threads : get().books?.[JSON.stringify(source.owner)] ?? {}
    const row = Object.values(table)
      .find((t) => t.profile === item.profile && t.rows.some((m) => m.id === item.id))
      ?.rows.find((m) => m.id === item.id)
    // A refusal, or a send that never started, stops the messages behind it. The person decides what goes next.
    const stopped = (!!before.sid && table[key]?.sid !== before.sid) ||
      (!!row && !settlingSend(row) && (row.delivery === 'failed' || row.delivery === 'unknown'))
    if (!visible) {
      if (stopped) await chatPort(source.owner).call('outbox', {
        action:'pause', ...draftRef(item.profile,key,source.owner),
      })
      return
    }
    if (note && !stopped) for (const ref of note.refs) setLink(ref, { pendingNote: false })
    await refreshAfterSend(item, stopped)
  } catch (e) {
    if (!currentOrigin(source,item.profile)) return
    if (item.session) {
      await refresh()
      if (!currentOrigin(source,item.profile) || head(key)?.id !== item.id) return
      if (queueUnavailable(e)) {
        if (!disconnected().has(item.profile)) queueConnection(item.profile,'offline')
        return
      }
    }
    sayError(e)
    await pauseItem(item, key).catch(sayError)
  } finally {
    draining(source.owner).delete(key)
    // A chat that is still busy wakes this up when it changes. Looking again at once would never end.
    if ((again(source.owner).delete(key) || started) && source.owner === get().chatOwner) schedule()
  }
}
async function refreshAfterSend(item: OutboxItem, stopped: boolean) {
  const owner = get().chatOwner
  await call({ action: 'list' })
  if (owner !== get().chatOwner) return
  const { items } = useOutbox.getState()
  const kept = items.find((row) => row.id === item.id)
  const key = kept?.key ?? moved().get(item.key)?.to ?? item.key
  if (!kept) keptFiles.delete(item.id)
  // For HQ's own Bots each message stands alone. One that had to wait again goes out by itself later.
  if (ownHQ() ? kept && free(get().threads[key]) : kept || stopped)
    await pauseItem(item, key)
}

/** Load what an earlier session left behind and follow the connection. */
export function watchOutbox() {
  if (window.hq.utility) return () => {}
  void refresh()
  const unsubscribe = useHQ.subscribe((s, old) => {
    // Dropping an uncertain row during a session replacement is not settlement.
    // Hold its waiting successors before the new session can read a draft.
    if (s.chatOwner === old.chatOwner && s.threads !== old.threads &&
        gatewayScope(s.host, s.gatewayTabs?.id) === gatewayScope(old.host, old.gatewayTabs?.id)) {
      for (const key of new Set(useOutbox.getState().items.map(item => item.key))) {
        const before = old.threads[key]
        if (before?.sid && before.sid !== s.threads[key]?.sid &&
            before.rows.some(row => settlingSend(row) || row.delivery === 'unknown')) pauseQueue(key)
      }
    }
    if (s.chatOwner !== old.chatOwner) {
      for (const fence of disconnected(old.chatOwner).values()) {
        clearTimeout(fence.timer)
        fence.timer = undefined
      }
      useOutbox.setState({items:[],saving:[],editing:undefined})
      void refresh()
      return
    }
    if (
      s.status === 'online' &&
      (old.status !== 'online' ||
        ((s.host !== old.host || s.bots !== old.bots) && useOutbox.getState().items.some(item => disconnected().has(item.profile))) ||
        (s.bots !== old.bots && !old.bots.length))
    )
      void refresh()
    if (s.threads !== old.threads || s.status !== old.status) schedule()
  })
  return () => {
    unsubscribe()
    for (const fence of disconnected().values()) clearTimeout(fence.timer)
    disconnected().clear()
  }
}
