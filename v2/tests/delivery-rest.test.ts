import assert from 'node:assert/strict'
import test from 'node:test'
import { Delivery, delivered } from '../electron/delivery'
import { Recovery } from '../electron/recovery'
import { createHash } from 'node:crypto'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { settlingSend } from '../src/shared/settlingSend'
import type { Message } from '../src/shared/types'

const legacy = { id: 'legacy', profile: 'jasper', sid: 'main', text: 'Yes', time: 1000, files: [] }
test('an older journal never accepts identical text as delivery proof', () => {
  const row = { role: 'user', row_id: 1, row_kind: 'message' as const, text: 'Yes', timestamp: 2 }
  assert.equal(delivered([legacy], [row]).size, 0)
  assert.deepEqual([...delivered([legacy], [{ ...row, input_id: legacy.id }])], [legacy.id])
})
test('legacy unknown rows settle read-only, decisions never enter send settlement', () => {
  const row: Message = { id: 'old', role: 'user', text: 'Yes', time: 1, delivery: 'unknown' }
  assert.equal(settlingSend(row), true)
  assert.equal(settlingSend({ ...row, decision: {} as never }), false)
  assert.equal(settlingSend({ ...row, failure: { stage: 'unanswered', retry: false, exhausted: true } }), false)
})

for (const stage of ['before', 'receipt', 'history'] as const) test(`an account change ${stage} cannot start or publish a recovery read`, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'delivery-rest-owner-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const journal = new Recovery(dir, { isEncryptionAvailable: () => true, encryptString: (s: string) => Buffer.from(s), decryptString: (s: Buffer) => s.toString() }, () => '/Users/me')
  await journal.track(legacy, async () => ({ status: 'unknown', sid: legacy.sid, run: 'admission' }), () => assert.fail())
  let same = stage !== 'before'
  const calls: string[] = []
  const client = { request: async (method: string) => {
    calls.push(method)
    if (method === 'prompt.receipt') {
      if (stage === 'receipt') same = false
      return { status: 'unknown', admission_id: 'admission', ref: { session_id: legacy.sid, profile_id: legacy.profile } }
    }
    same = false
    return { session_id: legacy.sid, rows: [{ role: 'user', row_kind: 'message', row_id: 1, input_id: legacy.id }] }
  } } as never
  const delivery = new Delivery(journal, { client: () => client }, {} as never, () => same)
  await assert.rejects(delivery.check(legacy.profile, legacy.id), /changed|original gateway/)
  assert.deepEqual(calls, stage === 'before' ? [] : stage === 'receipt' ? ['prompt.receipt'] : ['prompt.receipt', 'session.transcript'])
  assert.equal(journal.list().length, 1)
})

for (const kind of ['hosted', 'app', 'foreign', 'changed-owner'] as const) test(`group delivery reads exact ${kind} evidence without submitting`, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'delivery-rest-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const cipher = { isEncryptionAvailable: () => true, encryptString: (s: string) => Buffer.from(s), decryptString: (s: Buffer) => s.toString() }
  const journal = new Recovery(dir, cipher, () => '/Users/me')
  const payload = { ...legacy, id: 'group-input', profile: 'room:studio', sid: 'studio' }
  await journal.track(payload, async () => ({ status: 'unknown', sid: 'studio' }), () => assert.fail())
  const client = {} as never
  let owner = client
  const calls: string[] = []
  const delivery = new Delivery(journal, { client: () => owner }, { rpc: async (_profile: string, method: string) => {
    calls.push(method)
    if (method === 'groups.state') return { room: { room_id: 'studio', latest_seq: 1 } }
    if (kind === 'changed-owner') owner = {} as never
    return { events: [{ room_id: 'studio', actor: { kind: 'user' }, kind: 'message.user',
      event_id: kind === 'app' ? payload.id : 'user:' + createHash('sha256').update(kind === 'foreign' ? 'other' : payload.id).digest('hex') }] }
  } } as never)
  if (kind === 'changed-owner') await assert.rejects(delivery.check(payload.profile, payload.id), /connection changed/)
  else assert.equal(await delivery.check(payload.profile, payload.id), kind === 'foreign' ? 'unconfirmed' : 'accepted')
  assert.deepEqual(calls, ['groups.state', 'groups.log'])
})
