import type { TaskList } from './tasks'
import type { TaskChange } from './taskActions'

export type TaskSourceRow = { token: string; id: string; name: string; own?: boolean }
// Match the existing gateway suffix pattern, but keep labels stable when the
// saved-account order changes. Never use a display label as an owner key.
export function taskSourceNames(rows: Pick<TaskSourceRow, 'id' | 'name'>[]) {
  const names = new Map<string, string>(), used = new Set<string>()
  for (const row of [...rows].sort((a, b) => a.id.localeCompare(b.id))) {
    let name = row.name, suffix = 2
    while (used.has(name.toLocaleLowerCase())) name = row.name + ' (' + suffix++ + ')'
    used.add(name.toLocaleLowerCase()); names.set(row.id, name)
  }
  return names
}
export type TaskSourceSnapshot =
  | { state: 'online'; list: TaskList; bots?: { profile: string; name: string }[]; writable?: boolean }
  | { state: 'offline' | 'unavailable' | 'disabled' | 'denied' | 'addon' | 'busy' | 'unsupported' | 'slow'; list?: never; bots?: never; writable?: never }
export type CombinedTaskOps = {
  combinedTaskClose: [undefined, void]
  combinedTaskSources: [undefined, TaskSourceRow[]]
  combinedTaskRead: [{ token: string }, TaskSourceSnapshot]
  combinedTaskOpen: [{ token: string; id: string; rev: number }, void]
  combinedGoals: [CombinedGoalRequest, { snapshot?: TaskSourceSnapshot }]
}
/** Goals in a window showing All Gateways. `token` is the gateway the Tasks read offered. */
export type CombinedGoalRequest =
  | { action: 'change'; token: string; change: TaskChange; timezone?: string }
  /** Show Goals in that gateway's own window. */
  | { action: 'open'; token: string }
  /** Continue a listed goal's chat on its gateway. */
  | { action: 'chat'; token: string; goal: string }
