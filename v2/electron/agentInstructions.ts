import { createHash } from 'node:crypto'
import pins from '../src/shared/agentInstructions.json'
import { responseBytes } from './gatewayHttp'

function pin(id: string) {
  return Object.hasOwn(pins.agents, id) ? pins.agents[id as keyof typeof pins.agents] : undefined
}

// Check the publisher's raw fields, before display defaults, trimming or truncation.
export function pinnedInstructions(id: string, row: Record<string, unknown>) {
  const expected = pin(id)
  return (
    !!expected &&
    row.bundled === true &&
    row.version === expected.version &&
    row.tier === expected.tier &&
    (row.sha == null || row.sha === '') &&
    (row.repo == null || row.repo === '') &&
    (row.subdir == null || row.subdir === '') &&
    !row.locked && !row.managed && !row.read_only && !row.readonly &&
    !row.recalled &&
    row.published !== false
  )
}

export async function readAgentInstructions(id: string) {
  try {
    const expected = pin(id)
    if (!expected) throw Error()
    const url = `https://raw.githubusercontent.com/NousResearch/hermes-agent/${pins.revision}/agent-catalog/bundled/${id}/SOUL.md`
    const response = await fetch(url, {
      credentials: 'omit',
      redirect: 'error',
      referrerPolicy: 'no-referrer',
      signal: AbortSignal.timeout(20000),
    })
    const bytes = await responseBytes(response, 64 * 1024)
    if (response.status !== 200 || createHash('sha256').update(bytes).digest('hex') !== expected.sha256)
      throw Error()
    const soul = new TextDecoder('utf-8', { fatal: true }).decode(bytes)
    if (!soul.trim() || /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\u202a-\u202e\u2066-\u2069]/.test(soul)) throw Error()
    return soul
  } catch {
    throw Error('Couldn’t verify the agent’s instructions. No Bot was created.')
  }
}
