import { randomUUID } from 'node:crypto'
import type { ProjectInfo } from '../vendor/hermes/gateway-contract.generated'
import { projectKey } from '../src/shared/projectChats'
import type { CombinedProjectReply, CombinedProjectRequest, ProjectSourceSnapshot } from '../src/shared/combinedPages'
import { CombinedPage, stalePage, type PageOwner } from './combinedPages'
import { ReadBudget } from './gatewaySourceBroker'

type Listed = { profile: string; name: string; projects: ProjectInfo[]; failed?: boolean }
export type ProjectOwner = PageOwner<Listed[]> & {
  /** Shows the project in this gateway's own window. */
  open: (profile: string, project: string) => void
}
type Ticket = { token: string; key: string; profile: string; name: string }
const text = (value: unknown, limit: number) => typeof value === 'string' ? value.slice(0, limit) : ''

/** Reads one gateway's projects, one Bot at a time inside the owner's single permit. */
export async function listProjects(bots: { profile: string; name: string }[], current: () => boolean,
  list: (profile: string) => Promise<{ projects?: ProjectInfo[] }>): Promise<Listed[]> {
  const listed: Listed[] = []
  for (const bot of bots) {
    if (!current()) throw Error(stalePage)
    try {
      const reply = await list(bot.profile)
      listed.push({ ...bot, projects: Array.isArray(reply?.projects) ? reply.projects : [] })
    } catch { listed.push({ ...bot, projects: [], failed: true }) }
  }
  return listed
}

export class CombinedProjects {
  private pages: CombinedPage<Listed[], ProjectOwner>
  constructor(budget = new ReadBudget(), deadlineMs = 8000) { this.pages = new CombinedPage('projects', budget, deadlineMs) }

  /** One view per asking window. Its own gateway keeps its ordinary Projects list and is not offered here. */
  view(sources: () => ProjectOwner[], own: string) {
    const tickets = new Map<string, Ticket>()
    const forget = (token: string) => { for (const [ticket, entry] of tickets) if (entry.token === token) tickets.delete(ticket) }
    const page = this.pages.view(() => sources().filter(source => source.id !== own), own, forget)
    const read = async (token: string, refresh = false): Promise<ProjectSourceSnapshot> => {
      const result = await page.read(token, refresh)
      if (result.state !== 'online') return result
      const before = [...tickets].filter(([, entry]) => entry.token === token)
      forget(token)
      // The same folder held by several Bots is one project, as in the gateway's own list.
      const groups = new Map<string, { item: ProjectInfo; profile: string; bots: string[] }>()
      for (const bot of result.value) for (const item of bot.projects) {
        if (!item || item.archived || typeof item.id !== 'string' || !item.id) continue
        const key = projectKey(item, bot.profile)
        const group = groups.get(key)
        if (group) group.bots.push(bot.name)
        else groups.set(key, { item, profile: bot.profile, bots: [bot.name] })
      }
      return { state: 'online', failed: result.value.filter(bot => bot.failed).map(bot => bot.name),
        projects: [...groups].map(([key, { item, profile, bots }]) => {
          const name = text(item.name, 200) || 'Untitled project'
          const same = before.find(([, entry]) => entry.key === key && entry.profile === profile && entry.name === name)
          const ticket = same?.[0] ?? randomUUID()
          tickets.set(ticket, same?.[1] ?? { token, key, profile, name })
          const description = text(item.description, 300)
          return { ticket, name, bots, ...(description && { description }) }
        }) }
    }
    return {
      clear: page.clear,
      catalog: page.catalog,
      read,
      async request(q: CombinedProjectRequest): Promise<CombinedProjectReply> {
        switch (q?.action) {
          case 'sources': return { sources: page.catalog() }
          case 'read': return { snapshot: await read(q.token, q.refresh === true) }
          case 'open': {
            const entry = typeof q.ticket === 'string' ? tickets.get(q.ticket) : undefined
            if (!entry) throw Error(stalePage)
            const { owner } = page.fence(entry.token)
            owner.open(entry.profile, entry.key)
            return {}
          }
        }
        throw Error(stalePage)
      },
    }
  }
}
