import assert from 'node:assert/strict'
import { test } from 'node:test'
import { clientCapabilities } from '../electron/openClawTransport'
import { decisionInfo } from '../electron/claw/decision'
import { McpAccounts } from '../electron/mcpAccounts'
import { OpenClawChat } from '../electron/openClawChat'
import {
  approvalCard,
  approvalNotes,
  approvalTitle,
  cardChoices,
  isProse,
} from '../src/shared/approvalCard'
import { canOpenAgent } from '../src/shared/availability'
import { emptyThread, eventIn, questionOf } from '../src/shared/messages'
import { speechOptionLabels, speechSuggestions } from '../src/shared/speechSettings'
import { liveApproval } from '../src/shared/voiceApproval'
import type { CanonicalPendingPrompt } from '../vendor/hermes/gateway-contract.generated'
import type { HostInfo, Thread } from '../src/shared/types'
import { workbench } from './support/claw-tools'

function mockOpenClawHost(overrides: Partial<NonNullable<HostInfo['clawCatalogs']>> = {}): HostInfo {
  return {
    engine: 'openclaw',
    name: 'OpenClaw Demo',
    attachmentLimitMB: 25,
    hardware: {},
    startupHardware: {},
    clawCatalogs: {
      skillSearch: true,
      skillTools: true,
      pluginBrowse: true,
      pluginPages: true,
      dreaming: false,
      portals: false,
      nodes: false,
      ...overrides,
    },
  } as HostInfo
}

test('Hermes v1.1.3 spend, file_diff, edit_changes, and optional approvals behave safely', () => {
  const spendPayload = {
    kind: 'approval',
    approval_kind: 'spend',
    title: 'Approve paid task',
    description: 'Estimated cost $1.25 for batch run.',
    choices: ['once', 'session', 'always', 'deny'],
  }
  const spendCard = approvalCard(spendPayload)
  assert.equal(spendCard.kind, 'spend')
  assert.equal(isProse(spendCard.kind), true)
  assert.equal(approvalTitle(spendCard), 'Approve paid task')
  assert.deepEqual(cardChoices(spendCard, ['once', 'session', 'always', 'deny']), ['once', 'deny'])

  const spendPrompt = questionOf({
    prompt_id: 'spend-1',
    kind: 'approval',
    approval_kind: 'spend',
    title: 'Approve paid task',
    description: 'Estimated cost $1.25 for batch run.',
    choices: ['once', 'session', 'always', 'deny'],
  } as unknown as CanonicalPendingPrompt)
  const spendThread: Thread = { ...emptyThread('otto', 's1'), sid: 's1', prompts: [spendPrompt] }
  assert.equal(liveApproval(spendThread)?.what, undefined)

  const diffPayload = {
    kind: 'approval',
    command: 'patch src/app.ts',
    description: 'Edit app entry point',
    choices: ['once', 'deny'],
    file_diff: { path: 'src/app.ts', diff: '@@ -1 +1 @@\n-old\n+new', partial: true },
    edit_changes: [['src/app.ts', 'old', 'new']],
    optional: true,
  }
  const diffCard = approvalCard(diffPayload)
  assert.equal(diffCard.fileDiff?.path, 'src/app.ts')
  assert.equal(diffCard.fileDiff?.partial, true)
  assert.equal(diffCard.editChanges?.length, 1)
  assert.equal(diffCard.optional, true)
  const notes = approvalNotes(diffCard)
  assert.ok(notes.includes('src/app.ts'))
  assert.ok(notes.includes('Middle of diff omitted'))

  const diffPrompt = questionOf({
    prompt_id: 'opt-1',
    kind: 'approval',
    command: 'patch src/app.ts',
    description: 'Edit app entry point',
    choices: ['once', 'deny'],
    file_diff: { path: 'src/app.ts', diff: '@@ -1 +1 @@\n-old\n+new', partial: true },
    optional: true,
  } as unknown as CanonicalPendingPrompt)
  let chat: Thread = { ...emptyThread('otto', 's1'), sid: 's1', prompts: [diffPrompt] }
  assert.equal(liveApproval(chat)?.what, undefined)
  assert.equal(chat.prompts.length, 1)
  // Optional approvals are dismissed when a new turn starts (message.start)
  chat = eventIn(chat, { kind: 'chat', profile: 'otto', sid: 's1', type: 'message.start', payload: {} })
  assert.equal(chat.prompts.length, 0)
})

test('Hermes v1.1.3 silent message.complete, reasoning.started, turn.finishing, STT defaults, and MCP path encoding', async () => {
  let chat: Thread = { ...emptyThread('otto', 's1'), sid: 's1' }
  chat = eventIn(chat, { kind: 'chat', profile: 'otto', sid: 's1', type: 'message.start', payload: {} })
  chat = eventIn(chat, { kind: 'chat', profile: 'otto', sid: 's1', type: 'reasoning.started', payload: {} })
  assert.equal(chat.running, true)
  chat = eventIn(chat, { kind: 'chat', profile: 'otto', sid: 's1', type: 'turn.finishing', payload: {} })
  chat = eventIn(chat, {
    kind: 'chat',
    profile: 'otto',
    sid: 's1',
    type: 'message.complete',
    payload: { text: 'Background silent check', silent: true },
  })
  assert.equal(chat.running, false)
  assert.equal(chat.rows.length, 0)

  assert.equal(speechSuggestions['stt.local.model'][0], 'tinyasr')
  assert.equal(speechOptionLabels['stt.local.model'].tinyasr, 'TinyASR')
  assert.equal(speechSuggestions['stt.openai.model'][0], 'gpt-transcribe')

  const httpPaths: string[] = []
  let enabledState = false
  const accounts = new McpAccounts(
    async (_profile, method) => {
      if (method === 'mcp.servers.list') {
        return {
          servers: [
            {
              name: 'org/calendar',
              enabled: enabledState,
              transport: 'http',
              url: 'https://mcp.example.com/calendar',
              configured: true,
              source: 'config',
            },
          ],
        }
      }
      return { ok: true }
    },
    async (req) => {
      httpPaths.push(`${req.method ?? 'GET'} ${req.path}`)
      enabledState = true
      return { ok: true }
    },
    () => 'owner-otto',
    async () => {},
  )
  const listed = await accounts.run({ profile: 'otto', action: 'list' })
  assert.ok(listed.index)
  await accounts.run({
    profile: 'otto',
    action: 'enable',
    name: 'org/calendar',
    revision: listed.index.revision,
  })
  assert.equal(httpPaths[0], 'PUT /api/mcp/servers/org/calendar/enabled')
})

test('OpenClaw 2026.12.27 approval capabilities, canDecide=false, Dreaming/Portals/Nodes gating, host updates, partial cost, and subagent notice', async () => {
  assert.ok(clientCapabilities.includes('approval-review-evidence'))

  const locked = decisionInfo(
    {
      id: 'apr-1',
      canDecide: false,
      allowedDecisions: ['allow-once', 'allow-always', 'deny'],
      request: {
        presentation: {
          title: 'Restricted',
          detail: 'Only the creator can approve this request.',
        },
      },
    },
    'plugin',
  )
  assert.deepEqual(locked.choices, [])
  assert.equal(locked.detail, 'Restricted\nOnly the creator can approve this request.')

  // Host capability gating on OpenClaw 2026.12.27 vs 2026.11.36
  const host20261227 = mockOpenClawHost({ dreaming: false, portals: false, nodes: false })
  assert.equal(canOpenAgent(host20261227, 'system', 'dreaming'), false)
  assert.equal(canOpenAgent(host20261227, 'system', 'portals'), false)
  assert.equal(canOpenAgent(host20261227, 'system', 'nodes'), false)
  assert.equal(canOpenAgent(mockOpenClawHost({ dreaming: true }), 'system', 'dreaming'), true)

  // Dreaming page degrades cleanly without calling doctor.memory.dreamDiary on 2026.12.27
  const dreamBench = workbench({
    'doctor.memory.status': () => ({ provider: 'memory-core', files: 3, chunks: 9 }),
    'config.get': () => ({ hash: 'h1', sourceConfig: {} }),
  })
  const dreamPanel = await dreamBench.open('dreaming')
  assert.ok(JSON.stringify(dreamPanel).includes('Dreaming is not available on this OpenClaw version.'))
  assert.equal(dreamBench.calls.some((c) => c.method === 'doctor.memory.dreamDiary'), false)

  // Updates page formats install.kind === 'host' with owner.displayName and owner.updateHint
  const updateBench = workbench({
    'update.status': () => ({
      effectiveChannel: 'stable',
      schedule: {
        install: {
          kind: 'host',
          owner: { displayName: 'Homebrew', updateHint: 'Run brew upgrade openclaw' },
        },
      },
    }),
    'update.runs.list': () => ({ runs: [] }),
    'config.get': () => ({ hash: 'h1', sourceConfig: {} }),
  })
  const updatePanel = await updateBench.open('updates')
  const updateJson = JSON.stringify(updatePanel)
  assert.ok(updateJson.includes('Managed by Homebrew'))
  assert.ok(updateJson.includes('Run brew upgrade openclaw'))

  // Usage page distinguishes partial / unavailable cost totals
  const usageBench = workbench({
    'usage.cost': () => ({
      cost: { status: 'partial' },
      totals: { input: 500, output: 200, totalTokens: 700, totalCost: 0.12 },
    }),
    'sessions.usage': () => ({ aggregates: { sessionCount: 1, byModel: [] } }),
  })
  const usagePanel = await usageBench.open('usageReport')
  assert.ok(JSON.stringify(usagePanel).includes('Partial ($0.12)'))

  // OpenClawChat omits cost_usd when cost.status is partial/unavailable and safely projects subagent-completion-notice
  const oc = new OpenClawChat(
    () => ({
      ready: true,
      connect: async () => ({
        features: { methods: ['agents.list', 'sessions.list', 'chat.history'] },
        auth: { scopes: ['operator.read', 'operator.write'] },
        server: { version: '2026.12.27' },
      }),
      request: async (method) => {
        if (method === 'agents.list') return { defaultId: 'main', mainKey: 'main', agents: [{ id: 'main', name: 'Otto' }] }
        if (method === 'sessions.list') {
          return {
            sessions: [
              {
                key: 'agent:main:main',
                agentId: 'main',
                sessionId: 'sess-1',
                usage: { cost: { status: 'unavailable', total: 0.05 }, input: 100, output: 50 },
              },
            ],
          }
        }
        if (method === 'chat.history') {
          return {
            sessionKey: 'agent:main:main',
            sessionId: 'sess-1',
            sessionInfo: {
              agentId: 'main',
              usage: { cost: { status: 'unavailable', total: 0.05 }, input: 100, output: 50 },
            },
            messages: [
              {
                role: 'custom',
                customType: 'subagent-completion-notice',
                display: true,
                content: 'Background helper completed.',
                details: { token: 'never-render-secret' },
                timestamp: 1_760_000_000_000,
              },
              {
                role: 'custom',
                customType: 'subagent-completion-notice',
                display: false,
                content: 'Hidden notice',
              },
            ],
          }
        }
        return {}
      },
      close: () => {},
    }),
    () => {},
  )
  await oc.roster({})
  const opened = await oc.open({ profile: 'main', sid: 'agent:main:main' })
  assert.equal(opened.usage?.cost_usd, undefined)
  assert.equal(opened.rows.length, 1)
  assert.equal(opened.rows[0].role, 'note')
  assert.equal(opened.rows[0].text, 'Background helper completed.')
  assert.ok(!JSON.stringify(opened.rows).includes('never-render-secret'))
})
