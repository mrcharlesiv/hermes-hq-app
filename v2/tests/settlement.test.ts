import assert from 'node:assert/strict'
import test from 'node:test'
import { Recovery } from '../electron/recovery'
import { Delivery } from '../electron/delivery'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const cipher = { isEncryptionAvailable: () => true, encryptString: (s: string) => Buffer.from(s).reverse(),
  decryptString: (b: Buffer) => Buffer.from(b).reverse().toString() }
const input = { profile: 'jasper', sid: 'main', text: 'Check the plan', files: [], id: 'one' }

test('a pre-submit failure is never checked against history after restart', async t => {
  const root = mkdtempSync(join(tmpdir(), 'delivery-'))
  t.after(() => rmSync(root, { force: true, recursive: true }))
  const open = () => new Recovery(root, cipher, () => '/Users/me')
  await open().track(input, async assign => {
    assign('main')
    return { sid: 'main', run: '', status: 'unknown', failure: { stage: 'unsent', retry: true } }
  }, () => assert.fail())
  let calls = 0
  const client = { request() { calls++; throw Error('offline') } } as never
  const delivery = new Delivery(open(), { client: () => client }, {} as never)
  const result = await delivery.review('jasper', 'main')
  assert.equal(calls, 0)
  assert.equal(result.waiting.length, 1)
  assert.equal((result.waiting[0] as any).failure.stage, 'unsent')
})

import { GatewayTransportError } from '../vendor/hermes/gateway-failure'
import { JsonRpcGatewayError } from '../vendor/hermes/json-rpc-channel'
import { transmit } from '../electron/transmit'
import type { Outgoing, Receipt } from '../src/shared/types'

for (const kind of ['no_reply', 'disconnected'] as const) {
  test(`${kind} before submit survives restart, one retry owner and exactly one submit`, async t => {
    const root = mkdtempSync(join(tmpdir(), 'delivery-'))
    t.after(() => rmSync(root, { force: true, recursive: true }))
    const open = () => new Recovery(root, cipher, () => '/Users/me')
    let submissions = 0
    const send = (payload: Outgoing) => transmit(open(), payload, async assigned => {
      assigned('main')
      if (!payload.retryToken) throw new GatewayTransportError(kind, 'opaque')
      assigned('main', payload.text)
      submissions++
      await new Promise(resolve => setImmediate(resolve))
      return { status: 'accepted', sid: 'main', run: 'a' }
    }, () => assert.fail())
    const lost = await send(input)
    assert.equal(lost.failure?.stage, 'unsent')
    assert.ok(lost.failure?.retry)
    const draft = await open().draft(input.profile, input.id)
    assert.ok(draft.retryToken)
    const results = await Promise.allSettled([send(draft), send(draft)])
    assert.equal(results.filter(r => r.status === 'fulfilled' && r.value.status === 'accepted').length, 1)
    assert.equal(submissions, 1)
    assert.deepEqual(open().list(), [])
    await assert.rejects(send(draft))
    assert.equal(submissions, 1)
  })
}

test('lost submit answer and lost check never cause a second submit; restart proves one stored input', async t => {
  const root = mkdtempSync(join(tmpdir(), 'delivery-'))
  t.after(() => rmSync(root, { force: true, recursive: true }))
  const open = () => new Recovery(root, cipher, () => '/Users/me')
  const stored: unknown[] = []
  const result: Receipt = await transmit(open(), input, async assign => {
    assign('main', input.text)
    stored.push({ role: 'user', row_id: 1, input_id: input.id, text: input.text })
    throw new GatewayTransportError('disconnected','opaque')
  }, () => assert.fail())
  assert.equal(result.failure?.stage, 'unanswered')
  assert.equal((await open().draft(input.profile, input.id)).retryToken, undefined)
  let offline = true
  const client = { request() {
    if (offline) throw new GatewayTransportError('disconnected','opaque')
    return { session_id: input.sid, rows: stored }
  } } as never
  const check = () => new Delivery(open(), { client: () => client }, {} as never).check(input.profile, input.id)
  await assert.rejects(check())
  assert.equal(open().list()[0].failure?.stage, 'unanswered')
  offline = false
  assert.equal(await check(), 'accepted')
  assert.deepEqual(open().list(), [])
  assert.equal(stored.length, 1)
})

test('a file refusal, even one containing timeout words, is not transient', async t => {
  const root = mkdtempSync(join(tmpdir(), 'delivery-'))
  t.after(() => rmSync(root, { force: true, recursive: true }))
  const r = new Recovery(root, cipher, () => '/Users/me')
  const result = await transmit(r, input, async assign => {
    assign('main')
    throw new JsonRpcGatewayError('connection closed.png is damaged', {code: 4000})
  }, () => assert.fail())
  assert.equal(result.failure?.stage, 'unsent')
  assert.equal(result.failure?.retry, false)
})

test('an open snapshot yields the admission for a receipt check without reading history', async t => {
  const root = mkdtempSync(join(tmpdir(), 'delivery-'))
  t.after(() => rmSync(root, { force: true, recursive: true }))
  const journal = new Recovery(root, cipher, () => '/Users/me')
  await transmit(journal, input, async assign => {
    assign('main', input.text)
    throw new GatewayTransportError('no_reply', 'opaque')
  }, () => assert.fail())
  const ref = { session_id: 'main', profile_id: input.profile }
  const methods: string[] = []
  const client = { request(method: string, params: { admission_id: string }) {
    methods.push(method)
    assert.equal(params.admission_id, 'accepted')
    return { ref, status: 'started', admission_id: 'accepted' }
  } } as never
  const delivery = new Delivery(journal, {client: () => client}, {} as never)
  delivery.observe(input.profile, 'main', [{ ref, input_id: input.id, admission_id: 'accepted' } as never])
  assert.equal(await delivery.check(input.profile, input.id), 'accepted')
  assert.deepEqual(methods, ['prompt.receipt'])
})

test('a replacement window cannot take an in-flight upload from main', async t => {
  const root = mkdtempSync(join(tmpdir(), 'delivery-'))
  t.after(() => rmSync(root, { force: true, recursive: true }))
  const open = () => new Recovery(root, cipher, () => '/Users/me')
  let release!: () => void
  const held = new Promise<void>(resolve => { release = resolve })
  const working = transmit(open(), input, async assign => {
    assign('main')
    await held
    assign('main', input.text)
    return { sid: 'main', status: 'started', run: 'a' }
  }, () => assert.fail())
  assert.deepEqual(open().list(), [])
  await assert.rejects(transmit(open(), input, async () => assert.fail(), () => assert.fail()))
  release()
  await working
  assert.deepEqual(open().list(), [])
})
