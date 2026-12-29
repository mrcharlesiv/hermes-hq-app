import assert from 'node:assert/strict'
import test from 'node:test'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Recovery } from '../electron/recovery'
import { transmit } from '../electron/transmit'
import { JsonRpcGatewayError } from '../vendor/hermes/json-rpc-channel'

const cipher = { isEncryptionAvailable: () => true, encryptString: (s: string) => Buffer.from(s).reverse(),
  decryptString: (b: Buffer) => Buffer.from(b).reverse().toString() }

test('structured pre-submit failures preserve the existing RPC wording without changing retry classification', async () => {
  for (const [error, expected] of [
    [new JsonRpcGatewayError('Error: Sample upload interrupted', { code: 4000 }), 'Sample upload interrupted'],
    [new JsonRpcGatewayError('Sample upload interrupted', { code: 4000 }), 'Sample upload interrupted'],
    [new Error('Error: Literal sample'), 'Error: Literal sample'],
  ] as const) {
    const root = mkdtempSync(join(tmpdir(), 'failure-copy-'))
    try {
      const journal = new Recovery(root, cipher, () => '/Users/me')
      const input = { profile: 'jasper', sid: 'main', text: 'Check the plan', files: [], id: 'one', voice: true }
      const result = await transmit(journal, input, async assigned => { assigned('main'); throw error }, () => assert.fail())
      assert.equal(result.status, 'unsent')
      assert.equal(result.failure?.retry, false)
      assert.equal(result.failure?.reason, expected)
    } finally { rmSync(root, { force: true, recursive: true }) }
  }
})
