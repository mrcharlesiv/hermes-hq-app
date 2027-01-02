import { randomUUID } from 'node:crypto'
import { GatewayConfigurationError } from '../vendor/hermes/node/gateway-client'
import { GatewayHttpError } from './gatewayHttp'
import type { TaskList } from '../src/shared/tasks'
import type { TaskChange } from '../src/shared/taskActions'
import { readOnlyMessage } from '../src/shared/readOnly'
import { taskSourceNames, type TaskSourceRow, type TaskSourceSnapshot } from '../src/shared/combinedTasks'

// One read-only lease per gateway, not a TasksStore (no reminders, writes or
// socket ownership). Replace the lease supplier with the source broker later.
export type TaskSource = {
  id: string; name: string; incarnation: string; unsupported?: boolean; status?: 'offline' | 'denied'
  current: () => boolean
  read: () => Promise<TaskList>
  open: (id: string) => Promise<void>
  // Goals. Every call runs as the owning window's own operation.
  writable?: () => boolean
  bots?: () => { profile: string; name: string }[]
  change?: (change: TaskChange, timezone?: string) => Promise<TaskList>
  openGoals?: () => Promise<void>
  openChat?: (profile: string, sid: string) => Promise<void>
}
type Offer = { source: TaskSource; list?: TaskList }
const changed = 'This goal or proposal changed in HQ. Refresh and review it again.'
/** Goals may change a listed goal, the state of a task linked to one, or answer a listed proposal. */
function goalChange(list: TaskList, change: TaskChange) {
  const goal = (id: unknown) => list.goals?.find(row => row.id === id)
  if (list.settings?.goals === false || !list.goals) return false
  if (change?.kind === 'goal') return !change.task || goal(change.task.id)?.rev === change.task.rev
  if (change?.kind === 'offer') return list.offers?.filter(offer => offer.id === change.id).length === 1
  return change?.kind === 'batch' && Array.isArray(change.items) && change.items.length === 1 && change.items.every(item => {
    const task = list.tasks.find(row => row.id === item.id)
    return !!task && task.rev === item.rev && !!goal(task.goal) && Object.keys(item.fields ?? {}).join() === 'status' &&
      (item.fields.status === 'open' || item.fields.status === 'done')
  })
}
const slow = 'Tasks are taking longer than expected. Try this gateway again.'
export class CombinedTaskReads {
  constructor(private deadlineMs = 8000) {}
  private flights = new Map<string, { result: Promise<TaskList>; needed: Set<() => boolean> }>()
  private active = 0
  private queue: (() => void)[] = []
  private read(source: TaskSource, needed: () => boolean) {
    const key = JSON.stringify([source.id, source.incarnation, 'tasks:primary'])
    const prior = this.flights.get(key)
    if (prior) { prior.needed.add(needed); return prior.result }
    if (this.active >= 4 && this.queue.length >= 32) return Promise.reject(new Error('busy'))
    const waiters = new Set([needed])
    const result = new Promise<TaskList>((resolve, reject) => {
      const run = () => {
        this.active++
        Promise.resolve().then(() => {
          if (!source.current() || ![...waiters].some(check => check())) throw Error('unavailable')
          return source.read()
        }).then(resolve, reject).finally(() => {
          this.active--
          this.queue.shift()?.()
        })
      }
      if (this.active < 4) run()
      else this.queue.push(run)
    }).finally(() => { if (this.flights.get(key)?.result === result) this.flights.delete(key) })
    this.flights.set(key, { result, needed: waiters })
    return result
  }
  // A UI deadline does not release a transport permit or forget its flight.
  // Retrying a slow gateway joins the same request until the wire settles.
  private async bounded(source: TaskSource, needed: () => boolean) {
    let timer: ReturnType<typeof setTimeout> | undefined
    try {
      return await Promise.race([
        this.read(source, needed),
        new Promise<never>((_, reject) => { timer = setTimeout(() => reject(Error(slow)), this.deadlineMs) }),
      ])
    } finally { clearTimeout(timer) }
  }
  view(sources: () => TaskSource[], own = '') {
    const offers = new Map<string, Offer>()
    // `generation` renews with every catalog; `lifetime` only when the view ends.
    let generation = 0, lifetime = 0
    const writing = new Set<string>()
    const online = (source: TaskSource, list: TaskList): TaskSourceSnapshot => ({ state: 'online', list,
      ...(source.bots && { bots: source.bots() }), ...(source.writable && { writable: source.writable() }) })
    /** One request on one gateway: the same view and the same sign-in, after every await. */
    const fence = (token: string) => {
      const first = offered(token), life = lifetime
      return { source: first.source, check: (message = 'Refresh Task sources before continuing.') => {
        const offer = offers.get(token)
        if (life !== lifetime || !offer || offer.source.id !== first.source.id ||
            offer.source.incarnation !== first.source.incarnation || !live(offer)) throw Error(message)
        return offer
      } }
    }
    const live = (offer: Offer) => offer.source.current() && sources().some(source =>
      source.id === offer.source.id && source.incarnation === offer.source.incarnation && source.current())
    const offered = (token: string) => {
      const offer = offers.get(token)
      if (!offer || !live(offer)) throw Error('Refresh Task sources before continuing.')
      return offer
    }
    return {
      clear: () => { lifetime++; generation++; offers.clear() },
      catalog: (): TaskSourceRow[] => {
        generation++
        const previous = new Map(offers)
        offers.clear()
        const catalog = sources()
        const names = taskSourceNames(catalog)
        return catalog.map(source => {
          const retained = [...previous].find(([, offer]) => offer.source.id === source.id &&
            offer.source.incarnation === source.incarnation)
          const token = retained?.[0] ?? randomUUID()
          offers.set(token, { source, ...(retained && !source.status && { list: retained[1].list }) })
          return { token, id: source.id, name: names.get(source.id)!, own: source.id === own }
        })
      },
      read: async (token: string): Promise<TaskSourceSnapshot> => {
        const offer = offers.get(token), tick = generation
        if (!offer) throw Error('Refresh Task sources before continuing.')
        offer.list = undefined
        if (!live(offer)) return { state: offer.source.status ?? 'unavailable' }
        if (offer.source.status) return { state: offer.source.status }
        try {
          if (offer.source.unsupported) return { state: 'unsupported' }
          const list = await this.bounded(offer.source, () => tick === generation && live(offer))
          if (tick !== generation || !live(offer)) return { state: 'unavailable' }
          if (list.offline) return { state: 'offline' }
          if (list.enabled === false) return { state: 'disabled' }
          if (new Set(list.tasks.map(task => task.id)).size !== list.tasks.length) return { state: 'unavailable' }
          offer.list = list
          return online(offer.source, list)
        } catch (error) {
          if (tick !== generation || !live(offer)) return { state: 'unavailable' }
          if (error instanceof GatewayConfigurationError) return { state: 'denied' }
          if (error instanceof GatewayHttpError) {
            if (error.status === 401 || error.status === 403) return { state: 'denied' }
            if (error.status === 404) return { state: 'addon' }
            if (error.status !== 0) return { state: 'unavailable' }
          }
          if (error instanceof Error && error.message === slow) return { state: 'slow' }
          if (error instanceof Error && error.message === 'unavailable') return { state: 'unavailable' }
          return { state: error instanceof Error && error.message === 'busy' ? 'busy' : 'offline' }
        }
      },
      open: async (token: string, id: string, rev: number) => {
        const offer = offered(token), tick = generation
        if (!/^[a-zA-Z0-9_-]{1,128}$/.test(id) || !Number.isSafeInteger(rev) ||
            !offer.list?.tasks.some(task => task.id === id && task.rev === rev))
          throw Error('Refresh the task before opening it.')
        // Refresh the revision on the actual owner before opening its page.
        const list = await this.bounded(offer.source, () => tick === generation && live(offer)).catch(error => { offer.list = undefined; throw error })
        if (tick !== generation || !live(offer) || list.offline || list.enabled === false ||
            new Set(list.tasks.map(task => task.id)).size !== list.tasks.length ||
            !list.tasks.some(task => task.id === id && task.rev === rev)) {
          offer.list = undefined
          throw Error('The task changed. Refresh before opening it.')
        }
        await offer.source.open(id)
      },
      change: async (token: string, change: TaskChange, timezone?: string): Promise<TaskSourceSnapshot> => {
        const { source, check } = fence(token)
        const listed = check().list
        if (!source.change || !listed || !goalChange(listed, change)) throw Error(changed)
        if (!source.writable?.()) throw Error(readOnlyMessage)
        const key = JSON.stringify([source.id, source.incarnation])
        if (writing.has(key)) throw Error('A change is being saved on this gateway.')
        writing.add(key)
        try {
          // The owner lists again; a goal or proposal that moved on is refused.
          const latest = await this.bounded(source, () => { try { check(); return true } catch { return false } })
          check()
          const offer = (list: TaskList) => change.kind === 'offer' &&
            JSON.stringify(list.offers?.find(row => row.id === change.id))
          if (latest.offline || latest.enabled === false || !goalChange(latest, change) || offer(latest) !== offer(listed))
            throw Error(changed)
          if (!source.writable()) throw Error(readOnlyMessage)
          const next = await source.change(change, timezone)
          const held = check('This gateway changed. Your change may have been saved; refresh before trying again.')
          held.list = next
          return online(source, next)
        } finally { writing.delete(key) }
      },
      openGoals: async (token: string) => {
        const { source } = fence(token)
        await source.openGoals?.()
      },
      openChat: async (token: string, goal: string) => {
        const offer = offered(token)
        const chat = offer.list?.goals?.find(row => row.id === goal)?.chat
        if (!chat || !offer.source.openChat || !offer.source.bots?.().some(bot => bot.profile === chat.profile))
          throw Error('This goal chat is no longer available.')
        await offer.source.openChat(chat.profile, chat.session_id)
      },
    }
  }
}
