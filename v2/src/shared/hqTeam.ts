/** A team belongs to a single HQ conversation. Its lead is always the Bot that owns the chat. */
export const maxSpecialists = 4

/** Channel conversations and scheduled runs have a separate audience and authorization. */
export const canHaveTeam = (sid: string) => !!sid && !sid.includes(':cron:') && !sid.includes(':channel:')

export type HQTeamBot = {
  id: string
  name: string
  model: string
  available: boolean
}
export type HQAssignment = {
  id: string
  bot: string
  name: string
  goal: string
  status: 'review' | 'working' | 'done' | 'stopped' | 'failed' | 'declined'
  result?: string
}
export type HQTeam = {
  revision: string
  lead: string
  members: string[]
  bots: HQTeamBot[]
  tasks: HQAssignment[]
  editable: boolean
}
/** Member edits kept on this screen until they are reviewed. `base` is the team they started from. */
export type StagedTeam = { base: string[]; members: string[] }
export const sameTeam = (a: string[], b: string[]) => a.length === b.length && a.every(id => b.includes(id))
export function stageMember(team: HQTeam, staged: StagedTeam | undefined, id: string, on: boolean): StagedTeam | undefined {
  const base = staged?.base ?? team.members
  const kept = (staged?.members ?? base).filter(member => member !== id)
  const members = on ? [...kept, id] : kept
  return sameTeam(base, members) ? undefined : { base, members }
}
export const activeAssignments = (team: HQTeam) => team.tasks.filter(t => t.status === 'review' || t.status === 'working')
/** What the person is shown and agrees to. A later change on the host is refused instead of joining this. */
export function teamReview(team: HQTeam, { members }: StagedTeam) {
  const named = (ids: string[]) => ids.map(id => team.bots.find(bot => bot.id === id)?.name ?? id)
  return {
    revision: team.revision, members, active: activeAssignments(team),
    added: named(members.filter(id => !team.members.includes(id))),
    removed: named(team.members.filter(id => !members.includes(id))),
    lead: named([team.lead])[0],
  }
}
export type TeamReview = ReturnType<typeof teamReview>
export type HQTeamRequest =
  | { action: 'team'; sessionKey: string }
  | { action: 'teamMembers'; sessionKey: string; revision: string; members: string[]
      /** Assignments the person was told this change will stop. */
      active: string[] }
  | { action: 'teamStop'; sessionKey: string; id: string }
