import type { CronJobRow } from '../../vendor/hermes/gateway-contract.generated'
import type { BlueprintReview, JobFields, JobModel, JobResponse } from './jobs'

// Jobs in a window showing All Gateways. Main keeps the gateway, Bot and job
// behind opaque tokens: the page never names another gateway's account, profile
// or job id, so a same-named Bot or job on two gateways cannot be confused.
// `id` only labels rows and local notes on this Mac. Main never reads it back.
export type JobSourceRow = { token: string; id: string; name: string; own: boolean; remote: boolean }
export type JobSourceStatus = 'offline' | 'closed' | 'sleeping' | 'unsupported' | 'unavailable' | 'busy' | 'slow'
export type OfferedJob = { ticket: string; job: CronJobRow }
export type JobSourceBot = {
  bot: string
  profile: string
  name: string
  jobs: OfferedJob[]
  warning?: string
  failed?: boolean
}
export type JobSourceSnapshot =
  | { state: 'online'; bots: JobSourceBot[]; writable: boolean }
  | { state: JobSourceStatus; bots?: never }
/** What the job editor may ask of the Bot it was opened for. */
export type JobEditorRequest =
  | { action: 'catalog' | 'builtins' | 'models' }
  | { action: 'blueprint'; key: string; values: Record<string, string>; revision?: string }
  | { action: 'instantiate'; review: BlueprintReview }
  | { action: 'create'; fields: JobFields; skills?: string[]; review?: BlueprintReview }
  | { action: 'add'; name: string; schedule: string; prompt: string; deliver: string }
  | { action: 'run'; id: string }
export type CombinedJobRequest =
  | { action: 'close' | 'sources' }
  | { action: 'read'; token: string }
  | { action: 'pause' | 'resume' | 'remove' | 'run' | 'get' | 'runs'; ticket: string }
  | { action: 'output' | 'chat'; ticket: string; run: string }
  | { action: 'update'; ticket: string; expected: string; fields: Partial<JobFields>; fallback?: JobModel | null }
  | { action: 'editor'; bot?: string; ticket?: string; request: JobEditorRequest }
export type CombinedJobReply = {
  sources?: JobSourceRow[]
  snapshot?: JobSourceSnapshot
  details?: JobResponse
  /** A newly created job, or a state change the scheduler acknowledged. */
  saved?: { id?: string; warning?: string; dispatch?: 'queued' | 'claimed' }
  models?: unknown
  /** A run chat of this window's own gateway: open it here. */
  local?: { profile: string; sid: string }
}
export type CombinedJobOps = { combinedJobs: [CombinedJobRequest, CombinedJobReply] }
export const jobSourceStatus: Record<JobSourceStatus, string> = {
  offline: 'Offline',
  closed: 'Window closed · Open this gateway to list its jobs',
  sleeping: 'Sleeping',
  unsupported: 'Jobs for this gateway open in its own window',
  unavailable: 'Gateway unavailable · Refresh jobs',
  busy: 'Waiting for other gateways',
  slow: 'Taking longer than expected',
}
