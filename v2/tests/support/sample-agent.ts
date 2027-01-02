// Persist the sample link across relaunches in the disposable fixture home.
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { agentOperations as operations } from '../../electron/agent'
import { normalizeTask, normalizeTaskList, type TaskOps } from '../../src/shared/tasks'
import type { StoreChatLink } from '../../electron/taskChat'

export * from '../../electron/agent'

const linkFile = () => join(process.env.HQ_BOT_TEST_HOME!, 'fixture-task-chat')
let saved: ReturnType<typeof normalizeTaskList> | undefined
function tasks() {
  return (saved ??= normalizeTaskList({
    rev: 1,
    goals: [],
    suggestions: [],
    settings: {},
    sections: [{ id: 'design', name: 'Design', color: 'purple' }],
    tasks: [
      ...(process.env.HQ_FIXTURE_LARGE_LIST === '1'
        ? Array.from({ length: 1200 }, (_, i) => ({
            id: 'archive-' + i,
            rev: 1,
            title: 'Archived fixture ' + i,
            status: 'done',
            done_at: '2020-01-01',
          }))
        : []),
      { id: '1', rev: 1, title: 'Print the review drawings', section: 'design', priority: 2 },
      {
        id: '2',
        rev: existsSync(linkFile()) ? 2 : 1,
        chat: existsSync(linkFile()) ? { profile: 'jasper', session_id: readFileSync(linkFile(), 'utf8') } : undefined,
        title: 'Choose the finish for the prototype',
        status: 'needs_you',
        who: 'together',
        bot: 'jasper',
        status_note: 'Brushed or satin brass?',
      },
      { id: '3', rev: 1, title: 'Pick up the samples', section: 'design' },
      { id: '4', rev: 1, title: 'Confirm the delivery date', who: 'bot', bot: 'atlas' },
      {
        id: '5',
        rev: 1,
        title: 'Review the lighting plan',
        status: 'done',
        done_at: new Date().toISOString(),
      },
    ],
  }))
}

// Lets a spec stand in for a slow gateway.
const slow = () => new Promise(done => setTimeout(done, Number((globalThis as { fixtureTaskDelay?: number }).fixtureTaskDelay || 0)))

function update(id: string, rev: number, fields: object) {
  const list = tasks()
  const row = list.tasks.find((t) => t.id === id)
  if (!row || row.rev !== rev) throw Error('Task changed in HQ.')
  Object.assign(row, fields, { rev: rev + 1 })
  list.rev++
  return row
}

export function chatLinkStore() {
  return async ({ id, rev, bot, session_id }: StoreChatLink) => {
    await slow()
    const result = update(id, rev, { chat: { profile: bot, session_id } })
    if (id === '2' && bot === 'jasper') writeFileSync(linkFile(), session_id)
    return result
  }
}

// A spec that is about Goals provides them, with proposals, and reads back what was written.
type GoalState = { goals: Record<string, unknown>[]; offers: Record<string, unknown>[]; writes: unknown[] }
const goalState = () => (globalThis as { fixtureGoals?: GoalState }).fixtureGoals
function withGoals() {
  const state = goalState()
  const list = tasks()
  if (!state) return list
  const extra = normalizeTaskList({ tasks: [], goals: state.goals, offers: state.offers, goal_bots: true })
  return { ...list, goals: extra.goals, offers: extra.offers, teams: true,
    tasks: list.tasks.map(task => task.id === '3' && !('goal' in task && task.goal) ? { ...task, goal: 'launch' } : task) }
}

export function agentOperations(...args: Parameters<typeof operations>) {
  const real = operations(...args)
  return {
    ...real,
    taskChange: async (request: TaskOps['taskChange'][0]) => {
      const state = goalState()
      if (!state) return real.taskChange(request)
      const change = request.change
      state.writes.push(change)
      if (change.kind === 'goal') {
        const goal = state.goals.find(row => row.id === change.task?.id)
        if (change.task && (!goal || goal.rev !== change.task.rev)) throw Error('This goal changed in HQ.')
        if (goal) Object.assign(goal, change.fields, { rev: Number(goal.rev) + 1 })
        else state.goals.push({ ...change.fields, id: 'goal-' + state.goals.length, rev: 1 })
      } else if (change.kind === 'batch') for (const item of change.items) update(item.id, item.rev, item.fields)
      else if (change.kind === 'offer') state.offers = state.offers.filter(row => row.id !== change.id)
      tasks().rev++
      return structuredClone(withGoals())
    },
    tasks: async () => {
      const reads = globalThis as { fixtureTaskReads?: number }
      reads.fixtureTaskReads = (reads.fixtureTaskReads ?? 0) + 1
      await slow()
      const list = structuredClone(withGoals())
      // Lets a spec say which other sample tasks already have a chat.
      const chats = (globalThis as { fixtureTaskChats?: Record<string, string> }).fixtureTaskChats
      for (const task of list.tasks) if (chats?.[task.id]) task.chat = { profile: 'jasper', session_id: chats[task.id] }
      return list
    },
    taskCreate: async ({ fields }: TaskOps['taskCreate'][0]) => {
      const list = tasks()
      const task = normalizeTask({ ...fields, id: 'sample-' + ++list.rev, rev: 1 })
      list.tasks.push(task)
      return task
    },
    taskUpdate: async ({ id, rev, fields }: TaskOps['taskUpdate'][0]) => update(id, rev, fields),
  }
}
