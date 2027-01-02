import type { Bot } from '../src/shared/types'
import type { TileBoard } from '../src/shared/tiles'
import type { HQChat } from './hqHost/chat'
import { listProjects, type ProjectOwner } from './combinedProjects'
import type { TileOwner } from './combinedTiles'
import { stalePage } from './combinedPages'

/** An already-running HQ account without a window. No start, sign-in or arbitrary operation. */
export function hqPageOwners(input: {
  id: string
  name: string
  incarnation: string
  current(): boolean
  bots(): { profile: string; name: string }[]
  client(check: () => void): Pick<HQChat, 'roster' | 'rpc' | 'close'>
  tiles(profiles: string[]): Promise<TileBoard>
  open(event: { action: 'project'; profile: string; project: string } | { action: 'tile'; profile?: string; tile?: string }): void
}): { projects: ProjectOwner; tiles: TileOwner } {
  const check = () => { if (!input.current()) throw Error(stalePage) }
  let readBots: { profile: string; name: string }[] | undefined
  const bots = () => readBots ?? input.bots()
  async function read<T>(alive: () => boolean, work: (chat: ReturnType<typeof input.client>, rows: Bot[], check: () => void) => Promise<T>) {
    const valid = () => { check(); if (!alive()) throw Error(stalePage) }
    valid()
    const chat = input.client(valid)
    try {
      const rows = (await chat.roster({}, true)).filter(bot => !bot.hidden && !bot.members)
      valid()
      const value = await work(chat, rows, valid)
      valid()
      // Only a completed owner read supplies card labels. Directory publication
      // can lag the board; it must not turn a nonempty board into an empty one.
      readBots = rows.map(bot => ({ profile: bot.id, name: bot.name }))
      return value
    } finally { chat.close() }
  }
  const base = { id: input.id, name: input.name, incarnation: input.incarnation,
    current: input.current, profiles: () => bots().map(bot => bot.profile) }
  return {
    projects: { ...base,
      read: alive => read(alive, (chat, rows, valid) => listProjects(rows.map(bot => ({ profile: bot.id, name: bot.name })),
        () => { valid(); return true }, async profile => {
          valid()
          const answer = await chat.rpc(profile, 'projects.list', {})
          valid()
          return answer as { projects?: import('../vendor/hermes/gateway-contract.generated').ProjectInfo[] }
        })),
      open: (profile, project) => { check(); input.open({ action: 'project', profile, project }) },
    },
    tiles: { ...base, profiles: () => ['default'], bots,
      read: alive => read(alive, async (_chat, rows, valid) => {
        valid()
        const answer = await input.tiles(rows.map(bot => bot.id))
        valid()
        return answer
      }),
      open: (profile, tile) => { check(); input.open({ action: 'tile', profile, tile }) },
      add: () => { check(); input.open({ action: 'tile' }) },
    },
  }
}
