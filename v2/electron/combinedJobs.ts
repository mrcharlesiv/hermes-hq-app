import { randomUUID } from 'node:crypto'
import type { CronJobRow, CronManageResult } from '../vendor/hermes/gateway-contract.generated'
import { unchangedJob, type JobRequest, type JobResponse } from '../src/shared/jobs'
import { readOnlyMessage } from '../src/shared/readOnly'
import { taskSourceNames } from '../src/shared/combinedTasks'
import type {
  CombinedJobReply, CombinedJobRequest, JobEditorRequest, JobSourceBot, JobSourceRow, JobSourceSnapshot,
} from '../src/shared/combinedJobs'
import { ReadBudget } from './gatewaySourceBroker'
import { OwnerReads, type ReadOwner } from './ownerReads'

// One gateway's Jobs as its own open window can reach them. Main builds this
// from the owning window; nothing here is chosen by a renderer.
export type JobOwner = {
  id: string
  name: string
  incarnation: string
  status?: 'offline' | 'closed' | 'sleeping' | 'unsupported'
  current: () => boolean
  writable: () => boolean
  bots: () => { profile: string; name: string }[]
  list: (profile: string) => Promise<CronManageResult>
  manage: (profile: string, params: Record<string, unknown>) => Promise<CronManageResult>
  details: (request: JobRequest) => Promise<JobResponse>
  models: (profile: string) => Promise<unknown>
}
type Listed = { profile: string; name: string; jobs: CronJobRow[]; warning?: string; failed?: boolean }
type Offer = { owner: JobOwner }
type BotOffer = { token: string; profile: string; created: Set<string> }
type Ticket = { token: string; profile: string; job: CronJobRow; runs?: Map<string, boolean> }
const stale = 'Jobs changed. Refresh Jobs and try again.'
const slow = 'slow'
const validId = (id: unknown): id is string => typeof id === 'string' && /^[\w.-]{1,150}$/.test(id)

export class CombinedJobs {
  constructor(private budget = new ReadBudget(), private deadlineMs = 8000) {}

  /** One view per asking window. `own` is that window's gateway. */
  view(sources: () => JobOwner[], own: string) {
    const offers = new Map<string, Offer>()
    const bots = new Map<string, BotOffer>()
    const tickets = new Map<string, Ticket>()
    // `generation` renews with every catalog; `lifetime` only when the view ends.
    let generation = 0, lifetime = 0
    const live = (offer: Offer) => offer.owner.current() && sources().some(source =>
      source.id === offer.owner.id && source.incarnation === offer.owner.incarnation && source.current())
    const forget = (token: string, keepBots = false) => {
      for (const [ticket, entry] of tickets) if (entry.token === token) tickets.delete(ticket)
      if (!keepBots) for (const [bot, entry] of bots) if (entry.token === token) bots.delete(bot)
    }
    const offered = (token: string) => {
      const offer = offers.get(token)
      if (!offer || !live(offer)) throw Error(stale)
      return offer
    }
    /** Fences one request: the same view, the same signed-in owner, after every await. */
    const fence = (token: string) => {
      const offer = offered(token), life = lifetime
      return { owner: offer.owner, check: () => {
        if (life !== lifetime || offers.get(token) !== offer || !live(offer)) throw Error(stale)
      } }
    }
    const ticketed = (ticket: unknown) => {
      const entry = typeof ticket === 'string' ? tickets.get(ticket) : undefined
      if (!entry) throw Error(stale)
      return { entry, ...fence(entry.token) }
    }
    const reader = new OwnerReads<Listed[]>(id => {
      const owner = sources().find(source => source.id === id)
      if (!owner || owner.status || !owner.current()) return
      const roster = owner.bots()
      const reading: ReadOwner<Listed[]> = {
        id, incarnation: owner.incarnation,
        permits: profile => roster.some(bot => bot.profile === profile),
        read: async current => {
          const listed: Listed[] = []
          // One Bot at a time: a gateway with many Bots holds a single permit.
          for (const bot of roster) {
            if (!current()) throw Error(stale)
            try {
              const reply = await owner.list(bot.profile)
              if (reply.success === false || reply.error) throw Error('failed')
              listed.push({ ...bot, jobs: Array.isArray(reply.jobs) ? reply.jobs : [],
                ...((reply.warning || reply.gateway_running === false) &&
                  { warning: String(reply.warning || 'Start the gateway to run jobs.').slice(0, 300) }) })
            } catch { listed.push({ ...bot, jobs: [], failed: true }) }
          }
          return listed
        },
      }
      return reading
    }, this.budget, 'jobs')
    // A display deadline never releases the transport permit or its flight.
    const bounded = async <T>(work: Promise<T>) => {
      let timer: ReturnType<typeof setTimeout> | undefined
      try {
        return await Promise.race([work,
          new Promise<never>((_, reject) => { timer = setTimeout(() => reject(Error(slow)), this.deadlineMs) })])
      } finally { clearTimeout(timer) }
    }
    const catalog = (): JobSourceRow[] => {
      generation++
      const previous = new Map(offers)
      offers.clear()
      const rows = sources()
      const names = taskSourceNames(rows)
      const result = rows.map(owner => {
        const retained = [...previous].find(([, offer]) => offer.owner.id === owner.id &&
          offer.owner.incarnation === owner.incarnation)
        const token = retained?.[0] ?? randomUUID()
        // The same sign-in keeps its offer, so a request in flight survives a list refresh.
        offers.set(token, retained?.[1] ?? { owner })
        return { token, id: owner.id, name: names.get(owner.id)!, own: owner.id === own, remote: !!owner.id }
      })
      for (const token of previous.keys()) if (!offers.has(token)) forget(token)
      return result
    }
    const read = async (token: string): Promise<JobSourceSnapshot> => {
      const offer = offers.get(token), tick = generation, life = lifetime
      if (!offer) throw Error(stale)
      const { owner } = offer
      const kept = () => life === lifetime && offers.get(token) === offer
      if (owner.status || !live(offer)) { forget(token); return { state: owner.status ?? 'unavailable' } }
      const roster = owner.bots().map(bot => bot.profile)
      if (!roster.length) { forget(token, true); return { state: 'online', bots: [], writable: owner.writable() } }
      try {
        const { value, current } = await bounded(reader.read(owner.id, roster,
          () => life === lifetime && tick === generation && offers.get(token) === offer && live(offer)))
        if (!kept() || !current() || !live(offer)) { if (kept()) forget(token); return { state: 'unavailable' } }
        // Keep a ticket while its row is exactly as offered; a changed row gets a new one.
        const before = [...tickets].filter(([, entry]) => entry.token === token)
        const known = [...bots].filter(([, entry]) => entry.token === token)
        forget(token)
        const result: JobSourceBot[] = value.map(row => {
          const bot = known.find(([, entry]) => entry.profile === row.profile)
          const botToken = bot?.[0] ?? randomUUID()
          bots.set(botToken, bot?.[1] ?? { token, profile: row.profile, created: new Set() })
          const seen = new Set<string>()
          const jobs = row.jobs.flatMap(job => {
            // A list that repeats an id cannot name one job: offer neither copy.
            if (!validId(job?.job_id) || row.jobs.filter(other => other?.job_id === job.job_id).length !== 1) return []
            seen.add(job.job_id)
            const same = before.find(([, entry]) => entry.profile === row.profile &&
              JSON.stringify(entry.job) === JSON.stringify(job))
            const ticket = same?.[0] ?? randomUUID()
            tickets.set(ticket, same?.[1] ?? { token, profile: row.profile, job })
            return [{ ticket, job }]
          })
          return { bot: botToken, profile: row.profile, name: row.name, jobs,
            ...(row.warning && { warning: row.warning }), ...(row.failed && { failed: true }) }
        })
        return { state: 'online', bots: result, writable: owner.writable() }
      } catch (error) {
        if (kept()) forget(token)
        if (!kept() || !live(offer)) return { state: 'unavailable' }
        const text = error instanceof Error ? error.message : ''
        return { state: text === slow ? 'slow' : text.startsWith('Gateway reads are busy') ? 'busy' :
          text === stale || text.startsWith('This gateway changed') ? 'unavailable' : 'offline' }
      }
    }
    async function act(ticket: string, action: 'pause' | 'resume' | 'remove' | 'run'): Promise<CombinedJobReply> {
      const { entry, owner, check } = ticketed(ticket)
      if (!owner.writable()) throw Error(readOnlyMessage)
      const id = entry.job.job_id
      // The owner lists the Bot's jobs again; a row that moved on is refused.
      const latest = await owner.list(entry.profile)
      check()
      if (tickets.get(ticket) !== entry || latest.success === false || latest.error) throw Error(stale)
      unchangedJob(entry.job, latest.jobs ?? [])
      if (!owner.writable()) throw Error(readOnlyMessage)
      // Spent before the write leaves: a second click cannot repeat it.
      tickets.delete(ticket)
      if (action === 'run') {
        const result = await owner.details({ profile: entry.profile, id, action: 'run' })
        return { saved: { id, dispatch: result.dispatch } }
      }
      const result = await owner.manage(entry.profile, { action, name: id })
      if (result.success === false || result.error) throw Error(String(result.error || 'Hermes could not save this job.'))
      return { saved: { id, ...(result.warning && { warning: String(result.warning) }) } }
    }
    async function editor(q: Extract<CombinedJobRequest, { action: 'editor' }>): Promise<CombinedJobReply> {
      const bot = q.ticket === undefined && typeof q.bot === 'string' ? bots.get(q.bot) : undefined
      const held = q.ticket !== undefined ? ticketed(q.ticket) : undefined
      const token = held?.entry.token ?? bot?.token
      if (!token) throw Error(stale)
      const { owner, check } = held ?? fence(token)
      const profile = held?.entry.profile ?? bot!.profile
      const request: JobEditorRequest = q.request
      const reply = async <T>(work: Promise<T>) => { const value = await work; check(); return value }
      switch (request?.action) {
        case 'catalog': case 'builtins':
          return { details: await reply(owner.details({ profile, action: request.action })) }
        case 'models':
          return { models: await reply(owner.models(profile)) }
        case 'blueprint':
          return { details: await reply(owner.details({ profile, action: 'blueprint', key: request.key,
            values: request.values, revision: request.revision })) }
      }
      // Everything below creates or starts something on the chosen Bot.
      if (held || !bot) throw Error(stale)
      if (!owner.writable()) throw Error(readOnlyMessage)
      const remember = (id?: string) => { if (validId(id)) bot.created.add(id) }
      switch (request?.action) {
        case 'instantiate': {
          const details = await owner.details({ profile, action: 'instantiate', review: request.review })
          remember(details.id)
          return { details }
        }
        case 'create': {
          const details = await owner.details({ profile, action: 'create', fields: request.fields,
            skills: request.skills, review: request.review })
          remember(details.id)
          return { details }
        }
        case 'add': {
          const result = await owner.manage(profile, { action: 'add', name: request.name,
            schedule: request.schedule, prompt: request.prompt, deliver: request.deliver })
          if (result.success === false || result.error) throw Error(String(result.error || 'Hermes could not save this job.'))
          const id = result.job_id ?? result.job?.job_id ?? undefined
          remember(id)
          return { saved: { id, ...(result.warning && { warning: String(result.warning) }) } }
        }
        case 'run': {
          // Only a job this same editor just created on this Bot.
          if (!bot.created.delete(request.id)) throw Error(stale)
          const result = await owner.details({ profile, id: request.id, action: 'run' })
          return { saved: { id: request.id, dispatch: result.dispatch } }
        }
      }
      throw Error(stale)
    }
    return {
      clear: () => { lifetime++; generation++; offers.clear(); bots.clear(); tickets.clear() },
      catalog,
      read,
      async request(q: CombinedJobRequest): Promise<CombinedJobReply & { open?: { id: string; profile: string; sid: string } }> {
        switch (q?.action) {
          case 'sources': return { sources: catalog() }
          case 'read': return { snapshot: await read(q.token) }
          case 'pause': case 'resume': case 'remove': case 'run': return act(q.ticket, q.action)
          case 'get': case 'runs': {
            const { entry, owner, check } = ticketed(q.ticket)
            const details = await owner.details({ profile: entry.profile, id: entry.job.job_id, action: q.action })
            check()
            if (q.action === 'runs')
              entry.runs = new Map((details.runs ?? []).map(run => [run.id, run.session]))
            return { details }
          }
          case 'output': case 'chat': {
            const { entry, owner, check } = ticketed(q.ticket)
            // Only a run this job's history listed for this view.
            const session = typeof q.run === 'string' ? entry.runs?.get(q.run) : undefined
            if (session === undefined) throw Error(stale)
            if (q.action === 'chat') {
              if (!session) throw Error(stale)
              // Main opens it: here for this window's gateway, else in the owner's window.
              return { open: { id: owner.id, profile: entry.profile, sid: q.run } }
            }
            const details = await owner.details({ profile: entry.profile, id: entry.job.job_id, action: 'output', run: q.run })
            check()
            return { details }
          }
          case 'update': {
            // The owner compares `expected` with the job as it is now, so a repeat cannot apply twice.
            const { entry, owner } = ticketed(q.ticket)
            if (!owner.writable()) throw Error(readOnlyMessage)
            if (typeof q.expected !== 'string' || !q.expected) throw Error(stale)
            return { details: await owner.details({ profile: entry.profile, id: entry.job.job_id, action: 'update',
              expected: q.expected, fields: q.fields, fallback: q.fallback }) }
          }
          case 'editor': return editor(q)
        }
        throw Error(stale)
      },
    }
  }
}
