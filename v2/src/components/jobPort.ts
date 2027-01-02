import type { CronManageResult, ModelOptionsResult } from '../../vendor/hermes/gateway-contract.generated'
import type { JobRequest, JobResponse } from '../shared/jobs'
import type { CombinedJobReply, CombinedJobRequest, JobEditorRequest } from '../shared/combinedJobs'
import { selectBot } from '../store'

type Ask<T> = T extends unknown ? Omit<T, 'profile'> : never
export type JobAsk = Ask<JobRequest>
type NewJob = { name: string; schedule: string; prompt: string; deliver: string }
/** How the job editor and history reach one Bot's jobs. */
export type JobPort = {
  remote: boolean
  /** This window's own gateway: it also offers paused and delayed jobs. */
  own: boolean
  details: (ask: JobAsk) => Promise<JobResponse>
  add: (job: NewJob) => Promise<CronManageResult>
  models: () => Promise<ModelOptionsResult>
  openRun: (run: string) => void | Promise<unknown>
}
/** This window's own gateway: the calls the Jobs page has always made. */
export function ownJobs(profile: string, remote: boolean): JobPort {
  return {
    remote,
    own: true,
    details: ask => window.hq.call('jobDetails', { profile, ...ask } as JobRequest),
    add: job => window.hq.rpc(profile, 'cron.manage', { action: 'add', ...job }),
    models: () => window.hq.rpc(profile, 'model.options', { include_unconfigured: false, picker_usage: false }),
    openRun: run => { void selectBot(profile, run) },
  }
}
const ask = (request: CombinedJobRequest) => window.hq.call('combinedJobs', request)
const detail = (reply: CombinedJobReply) => reply.details ?? {}
/** A Bot or job of any gateway in All Gateways. Main holds who it belongs to. */
export function gatewayJobs(remote: boolean, held: { bot: string } | { ticket: string }): JobPort {
  const ticket = 'ticket' in held ? held.ticket : undefined
  const editor = (request: JobEditorRequest) => ask({ action: 'editor', ...held, request })
  return {
    remote,
    own: false,
    details: async q => {
      switch (q.action) {
        case 'get': case 'runs':
          if (ticket) return detail(await ask({ action: q.action, ticket }))
          break
        case 'output':
          if (ticket) return detail(await ask({ action: 'output', ticket, run: q.run }))
          break
        case 'update':
          if (ticket) return detail(await ask({ action: 'update', ticket, expected: q.expected, fields: q.fields, fallback: q.fallback }))
          break
        case 'run': {
          const reply = await editor({ action: 'run', id: q.id })
          return { dispatch: reply.saved?.dispatch }
        }
        case 'catalog': case 'builtins': return detail(await editor({ action: q.action }))
        case 'blueprint': return detail(await editor({ action: 'blueprint', key: q.key, values: q.values, revision: q.revision }))
        case 'instantiate': return detail(await editor({ action: 'instantiate', review: q.review }))
        case 'create': return detail(await editor({ action: 'create', fields: q.fields, skills: q.skills, review: q.review }))
      }
      throw Error('Jobs changed. Refresh Jobs and try again.')
    },
    add: async job => {
      const { saved } = await editor({ action: 'add', ...job })
      return { success: true, job_id: saved?.id, ...(saved?.warning && { warning: saved.warning }) }
    },
    models: async () => (await editor({ action: 'models' })).models as ModelOptionsResult,
    openRun: async run => {
      if (!ticket) return
      const { local } = await ask({ action: 'chat', ticket, run })
      if (local) await selectBot(local.profile, local.sid)
    },
  }
}
