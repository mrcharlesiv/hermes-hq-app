import { previewSource } from '../src/hq/bot-preview'
import { quietPreview } from '../src/shared/chatPreview'
import { uiText } from '../src/shared/localization'
import { notificationPreview } from '../src/shared/notificationPreview'
import { failureAlert } from '../src/shared/turnFailure'
import { requestDetail } from '../src/shared/requestNotice'
import type { Question } from '../src/shared/types'
import { quietable, type Category, type ClearNotices, type Notice } from '../src/shared/notifications'
import type { GatewayMarker, GatewaySnapshot } from '../src/shared/gateways'

export type AlertChat = {
  sid: string
  profile: string
  /** The Bot's own chat. Other chats count once this watch has seen them working. */
  main: boolean
  busy: boolean
  waiting?: boolean
  at: number
  preview: string
  /** It started in Telegram, Discord or another app. */
  outside?: boolean
}
export type AlertRead = { names: ReadonlyMap<string, string>; chats: AlertChat[] }
export type AlertRequest = { id: string; profile: string; sid: string; question: Question }
export type AlertSource = {
  read(): Promise<AlertRead>
  /** Checks a finished turn against its transcript. Undefined means it could not tell. */
  verify?(chat: AlertChat): Promise<{ kind: 'reply' | 'failed' | 'none'; text: string } | undefined>
  /** Events can be lost while the Mac sleeps. Read everything again next time. */
  stale?(): void
  close(): void
}
export type AlertHandlers = {
  changed(): void
  asked(request: AlertRequest): void
  settled(id: string): void
}
export type AlertPreferences = NonNullable<GatewaySnapshot['alerts']>
/** What a window leaves behind when it closes. Only HQ's own Bots keep a part of it, to alert before their window opens. */
export type AlertContext = {
  account?: string
  markers: GatewayMarker[]
  preferences?: AlertPreferences
  alreadyRead?(chat: AlertChat, current: () => boolean): Promise<boolean>
  covered(notice: Notice): boolean
  send(notice: Notice): void
  clear(target: ClearNotices): void
  dispose(): void
}
// Exact roster times a previous watch handled in each Bot's own chat are not user read marks.
type Remembered = AlertContext & { settled: Map<string, number> }
type Watch = {
  context: Remembered
  source: AlertSource
  names: ReadonlyMap<string, string>
  started: boolean
  seen: Map<string, number>
  /** The last activity in each Bot's own chat, whichever chat that was. */
  own: Map<string, number>
  mains: Set<string>
  busy: Set<string>
  maybe: Set<string>
  waiting: Map<string, ClearNotices | undefined>
  asked: Map<string, ClearNotices>
  dirty: boolean
  last: number
  failures: number
  reading: boolean
  timer?: ReturnType<typeof setTimeout>
}
const changeGap = 3000,
  busyGap = 10000,
  idleGap = 30000,
  confirmGap = 2000,
  maxVerifyConcurrent = 2,
  maxTrackedChats = 500

/** Alerts for a gateway whose window is closed while "Check in the background"
 * is on. It reads chat status only. It never opens a chat or answers a request. */
export class BackgroundAlerts {
  private watching = new Map<string, Watch>()
  private contexts = new Map<string, Remembered>()
  private count = 0
  private verifyActive = 0
  private verifyQueue: (() => void)[] = []
  constructor(
    private connect: (id: string, handlers: AlertHandlers) => AlertSource,
    private asleep: (id: string) => boolean = () => false,
  ) {}

  private acquireVerifySlot(): Promise<void> | undefined {
    if (this.verifyActive < maxVerifyConcurrent) {
      this.verifyActive++
      return undefined
    }
    return new Promise<void>((resolve) => this.verifyQueue.push(resolve))
  }
  private releaseVerifySlot() {
    const next = this.verifyQueue.shift()
    if (next) next()
    else this.verifyActive--
  }

  /** Call before the background check starts for a window that is closing. */
  remember(id: string, context: AlertContext) {
    // A window can close before its page has reported anything. That is not "alerts off":
    // the settings and read marks its last window left here still hold.
    const last = this.contexts.get(id)
    const snapshot = context.preferences ? context : last ?? context
    this.contexts.set(id, {
      ...context,
      preferences: snapshot.preferences,
      markers: snapshot.markers.map((m) => ({ ...m })),
      settled: last?.settled ?? new Map(),
    })
  }
  read(id: string, account: string, profile: string, sid: string, through: number) {
    const context = this.contexts.get(id)
    if (!context || context.account !== account) return
    const watch = this.watching.get(id), key = JSON.stringify([profile, sid])
    if (watch) watch.seen.set(key, Math.max(watch.seen.get(key) ?? 0, through))
    context.clear({ profile, sid })
  }
  start(id: string) {
    const context = this.contexts.get(id)
    if (!context || this.watching.has(id) || context.preferences?.notifications !== true) return
    let watch: Watch | undefined
    const live = () => watch && this.watching.get(id) === watch
    const source = this.connect(id, {
      changed: () => {
        if (!live()) return
        watch!.dirty = true
        this.arm(id, watch!)
      },
      asked: (request) => {
        if (live()) this.ask(watch!, request)
      },
      settled: (request) => {
        const target = live() && watch!.asked.get(request)
        if (!target) return
        watch!.asked.delete(request)
        context.clear(target)
      },
    })
    watch = {
      context,
      source,
      names: new Map(),
      started: false,
      seen: new Map(),
      own: new Map(),
      mains: new Set(),
      busy: new Set(),
      maybe: new Set(),
      waiting: new Map(),
      asked: new Map(),
      dirty: false,
      last: 0,
      failures: 0,
      reading: false,
    }
    this.watching.set(id, watch)
    void this.check(id)
  }
  stop(id: string) {
    const watch = this.watching.get(id)
    if (!watch) return
    this.watching.delete(id)
    clearTimeout(watch.timer)
    watch.source.close()
    watch.context.dispose()
  }
  forget(id: string) {
    this.stop(id)
    this.contexts.delete(id)
  }
  refresh(id: string) {
    const watch = this.watching.get(id)
    if (!watch) return
    watch.failures = 0
    watch.source.stale?.()
    watch.dirty = true
    void this.check(id)
  }

  private arm(id: string, watch: Watch) {
    if (watch.reading) return
    clearTimeout(watch.timer)
    const pace = watch.failures
      ? Math.min(60000, 2000 * 2 ** watch.failures)
      : watch.maybe.size
        ? confirmGap
        : watch.dirty
          ? changeGap
          : watch.busy.size || watch.waiting.size
            ? busyGap
            : idleGap
    watch.timer = setTimeout(() => void this.check(id), Math.max(0, watch.last + pace - Date.now()))
    watch.timer.unref?.()
  }
  async check(id: string) {
    const watch = this.watching.get(id)
    if (!watch || watch.reading) return
    clearTimeout(watch.timer)
    watch.reading = true
    watch.dirty = false
    watch.last = Date.now()
    try {
      if (this.asleep(id)) throw Error('Gateway is asleep.')
      const read = await watch.source.read()
      if (this.watching.get(id) !== watch) return
      watch.failures = 0
      this.apply(id, watch, read)
    } catch {
      if (this.watching.get(id) !== watch) return
      watch.failures++
      // A failed read cannot confirm that a chat is still waiting.
      watch.maybe.clear()
    }
    watch.reading = false
    this.arm(id, watch)
  }

  private apply(id: string, watch: Watch, { names, chats }: AlertRead) {
    const previous = watch.names
    watch.names = names
    const markers = new Map(watch.context.markers.map((m) => [m.profile, m]))
    const waiting = new Set<string>()
    const present = new Set<string>()
    for (const chat of chats) {
      const { sid, profile, main, preview } = chat
      const key = JSON.stringify([profile, sid])
      present.add(key)
      if (main) watch.mains.add(key)
      const quiet = chat.outside && watch.context.preferences?.outside === false
      if (chat.waiting && !quiet) {
        waiting.add(key)
        this.wait(watch, chat)
      }
      const { settled } = watch.context
      const first = !watch.seen.has(key)
      if (first) {
        // An unknown initial roster is history. A Bot already listed without a
        // chat can start one. Keep exact wake/reopen times separate from the
        // window's rounded read mark, which may be old or missing. A Bot can also
        // be given another own chat; what it held before then is history too.
        const known = main ? markers.get(profile) : undefined
        const last = main ? Math.max(watch.own.get(profile) ?? 0, settled.get(profile) ?? 0) : 0
        // A positively identified unread reply is backlog, not every future
        // reply in that chat. A first read can race the window's final snapshot.
        const unreadAt = known?.session === sid && (known.activity ?? 0) > 0 ? known.activity! : chat.at
        const baseline = known ? (known.unread ? unreadAt : known.through + 1000)
          : last || previous.has(profile) ? last : chat.at
        watch.seen.set(key, Math.max(last, Math.min(chat.at, baseline)))
      }
      if (main) watch.own.set(profile, Math.max(chat.at, watch.own.get(profile) ?? 0))
      if (chat.busy || chat.waiting) {
        watch.busy.add(key)
        continue
      }
      const worked = watch.busy.delete(key)
      const fresh = main ? chat.at > watch.seen.get(key)! && (!first || !!preview) : worked
      watch.seen.set(key, Math.max(chat.at, watch.seen.get(key)!))
      if (fresh && !quiet) {
        // Repeated reads in this watch coalesce above. If sleep interrupts
        // verification, the next watch must still check this reply.
        void this.reply(id, watch, chat).then(() => {
          if (!main || this.watching.get(id) !== watch) return
          settled.set(profile, Math.max(chat.at, settled.get(profile) ?? 0))
          while (settled.size > 500) settled.delete(settled.keys().next().value!)
        })
      }
    }
    while (watch.own.size > maxTrackedChats) watch.own.delete(watch.own.keys().next().value!)
    for (const sid of watch.seen.keys()) {
      if (!present.has(sid) && !watch.mains.has(sid)) watch.seen.delete(sid)
    }
    for (const sid of watch.busy) {
      if (!present.has(sid) && !watch.mains.has(sid)) watch.busy.delete(sid)
    }
    while (watch.seen.size > maxTrackedChats) {
      const oldest = watch.seen.keys().next().value!
      watch.seen.delete(oldest)
      watch.mains.delete(oldest)
      watch.busy.delete(oldest)
    }
    while (watch.busy.size > maxTrackedChats) {
      watch.busy.delete(watch.busy.values().next().value!)
    }
    for (const sid of watch.maybe) if (!waiting.has(sid)) watch.maybe.delete(sid)
    for (const [sid, target] of watch.waiting) {
      if (waiting.has(sid)) continue
      watch.waiting.delete(sid)
      if (target) watch.context.clear(target)
    }
    watch.started = true
  }
  private wait(watch: Watch, { sid, profile, outside }: AlertChat) {
    const key = JSON.stringify([profile, sid])
    if (watch.waiting.has(key)) return
    // The window already showed a request that was open when it closed.
    if (!watch.started) return void watch.waiting.set(key, undefined)
    // A page or terminal read also waits for a moment. Two reads mean a person.
    if (!watch.maybe.delete(key)) return void watch.maybe.add(key)
    const eventId = 'waiting:' + sid + ':' + ++this.count
    watch.waiting.set(key, { profile, sid, eventId })
    const category = this.off(watch, 'questions') ? 'approvals' : 'questions'
    this.send(watch, {
      profile,
      sid,
      category,
      eventId,
      title: '',
      detail: uiText('Waiting for you'),
      ...(outside ? { outside } : {}),
    })
  }
  private ask(watch: Watch, { id, profile, sid, question }: AlertRequest) {
    if (watch.asked.has(id)) return
    const eventId = 'request:' + id
    watch.asked.set(id, { profile, sid, eventId })
    while (watch.asked.size > 200) watch.asked.delete(watch.asked.keys().next().value!)
    const approval = question.type === 'approval'
    this.send(watch, {
      profile,
      sid,
      eventId,
      title: '',
      category: approval ? 'approvals' : 'questions',
      expires: question.expiresAt,
      detail: watch.context.preferences?.showBody
        ? requestDetail(question)
        : uiText(approval ? 'Review an approval request' : 'A question needs your reply'),
    })
  }
  private async reply(id: string, watch: Watch, chat: AlertChat) {
    const { sid, profile, preview, at, outside } = chat
    if (preview && quietPreview(preview)) return
    const quiet = watch.context.preferences?.projectNotify
    if (Array.isArray(quiet) && quiet.some((row) => row.profile === profile && row.session === sid)) return
    if (this.off(watch, 'replies') && this.off(watch, 'errors')) return
    // Older history can be unreadable. A reply still alerts then, as on iPhone.
    let turn: { kind: 'reply' | 'failed' | 'none'; text: string } | undefined
    if (watch.source.verify) {
      const wait = this.acquireVerifySlot()
      if (wait) await wait
      try {
        if (this.watching.get(id) !== watch) return
        turn = await watch.source.verify(chat).catch(() => undefined)
      } finally {
        this.releaseVerifySlot()
      }
    }
    if (this.watching.get(id) !== watch || turn?.kind === 'none') return
    if (turn?.kind === 'failed')
      return this.send(watch, {
        profile,
        sid,
        category: 'errors',
        eventId: 'failed:' + sid + ':' + at,
        title: '',
        detail: watch.context.preferences?.showBody
          ? failureAlert(turn.text)
          : uiText('A turn needs attention'),
      })
    if (this.off(watch, 'replies')) return
    const current = () => this.watching.get(id) === watch
    const read = await watch.context.alreadyRead?.(chat, current).catch(() => false)
    if (!current() || read) return
    const detail = watch.context.preferences?.showBody
      ? notificationPreview(previewSource(turn?.text || preview))
      : ''
    this.send(watch, {
      profile,
      sid,
      category: 'replies',
      eventId: 'reply:' + sid + ':' + at,
      title: '',
      detail: detail || uiText('New reply'),
      ...(outside ? { outside } : {}),
    })
  }
  private off(watch: Watch, category: Category) {
    return watch.context.preferences?.disabledAlerts?.includes(category) ?? true
  }
  private send(watch: Watch, notice: Notice) {
    const { context } = watch
    const marker = context.markers.find((m) => m.profile === notice.profile)
    if (this.off(watch, notice.category!)) return
    const muted = !!marker && marker.mutedUntil > Date.now()
    // The gateway's push drops every alert of a muted Bot, so it cannot cover a request.
    if (muted ? quietable.includes(notice.category!) : context.covered(notice)) return
    context.send({ ...notice, title: watch.names.get(notice.profile) || notice.profile })
  }
}
/** The renderer sends these with its presence. Keep only what an alert reads. */
export function alertPreferences(value: unknown): AlertPreferences | undefined {
  if (!value || typeof value !== 'object') return
  const { notifications, showBody, outside, disabledAlerts, projectNotify } =
    value as Partial<AlertPreferences>
  if (typeof notifications !== 'boolean' || !Array.isArray(disabledAlerts)) return
  return {
    notifications,
    showBody: showBody === true,
    ...(outside === false ? { outside } : {}),
    disabledAlerts: disabledAlerts.filter((c) => typeof c === 'string').slice(0, 40),
    projectNotify: (Array.isArray(projectNotify) ? projectNotify : [])
      .slice(0, 5000)
      .filter((row) => typeof row?.profile === 'string' && typeof row.session === 'string')
      .map(({ profile, session }) => ({ profile, session })),
  }
}
