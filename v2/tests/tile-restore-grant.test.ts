import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { mkdtemp, realpath, rename, rm, symlink, unlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test, { type TestContext } from 'node:test'
import { ArtifactGrants } from '../electron/artifactGrants'
import { Files } from '../electron/files'
import { tileOperations } from '../electron/tiles'
import { tileReference, type Tile } from '../src/shared/tiles'
import type { GatewayClient } from '../vendor/hermes/node/gateway-client'

// A restore replaces the tile file. These cases cover what may and may not move
// the approval that is bound to the replaced file's identity.
const early = '<h2>Early plan</h2>'
const second = '<h2>Second plan</h2>'
const changed = /This file changed/
const sha = (text: string) => createHash('sha256').update(text).digest('hex')
const cipher = {
  isEncryptionAvailable: () => true,
  encryptString: (value: string) => Buffer.from(value),
  decryptString: (value: Buffer) => value.toString(),
}
const tile = (path: string, profile = 'studio'): Tile => ({
  id: profile + '\u001f' + path,
  profile,
  pinnedAt: 1,
  label: 'Workshop',
  kind: 'file',
  size: 'small',
  value: path,
  sessionId: profile + '-main',
  sessionTitle: 'Workshop',
})
async function swap(path: string, text: string) {
  await writeFile(path + '.new', text)
  await rename(path + '.new', path)
}
async function pointAt(path: string, text: string) {
  await writeFile(path + '.other', text)
  await unlink(path)
  await symlink(path + '.other', path)
}

async function setup(t: TestContext) {
  const dir = await realpath(await mkdtemp(join(tmpdir(), 'hq-restore-grant-')))
  const host = globalThis as { require?: unknown }
  const original = host.require
  const owner = { response: 1, during: async () => {} }
  host.require = () => ({
    dialog: {
      showMessageBox: async () => {
        await owner.during()
        return { response: owner.response }
      },
    },
  })
  t.after(() => {
    host.require = original
    return rm(dir, { recursive: true, force: true })
  })
  const path = join(dir, 'Workshop.html')
  await writeFile(path, early)
  const pins = [tile(path), tile(path, 'default')]
  const document = { v: 1, at: 20, data: { pins, pages: [{ id: 'main', name: 'Main' }] } }
  const client = {
    async request() {
      return { profiles: [{ name: 'default', ui_meta: { 'hermes-hq-sync.pins': structuredClone(document) } },
        { name: 'studio' }] }
    },
  } as unknown as GatewayClient
  const grants = new ArtifactGrants(dir, cipher, () => 'Studio')
  const approvals: string[] = []
  const connect = (store?: ArtifactGrants) =>
    tileOperations({ client: () => client }, new Files(''), store,
      () => ({ isDestroyed: () => false }) as never, undefined, undefined, undefined,
      // The owner approves each tile once. Any further request is refused.
      async (pin) => {
        if (approvals.includes(pin.profile)) return false
        approvals.push(pin.profile)
        return true
      })
  const ops = connect(grants)
  await ops.tiles({ action: 'list' })
  const ref = tileReference(pins[0])
  const read = async (pin = pins[0]) => (await ops.tilePreview(tileReference(pin))).data
  assert.equal(await read(), early)
  // Version 1 is the early plan, version 2 the current one.
  const list = () => ops.tileVersions({ ...ref, action: 'list' })
  await ops.tileVersions({ ...ref, action: 'save', expected: (await list()).revision })
  await writeFile(path, second)
  await ops.tileVersions({ ...ref, action: 'save', expected: (await list()).revision })
  const chosen = async (with_ = ops) => {
    const expected = (await list()).revision
    const preview = await with_.tileVersions({ ...ref, action: 'preview', number: 1, expected })
    return { ...ref, action: 'restore' as const, number: 1, expected, digest: preview.digest! }
  }
  return { dir, path, pins, ref, ops, connect, grants, owner, approvals, read, chosen }
}

test('a confirmed restore renews only the tile it was made from', async (t) => {
  const { pins, ops, read, chosen, approvals } = await setup(t)
  assert.equal(await read(pins[1]), second)
  await ops.tileVersions(await chosen())
  assert.equal(await read(), early)
  // Another Bot's tile of the same file keeps its old approval.
  await assert.rejects(read(pins[1]), changed)
  assert.deepEqual(approvals, ['studio', 'default'])
})

test('a declined or outdated restore renews nothing', async (t) => {
  const { path, ops, read, chosen, owner } = await setup(t)
  const restore = await chosen()
  owner.response = 0
  assert.equal((await ops.tileVersions(restore)).cancelled, true)
  owner.response = 1
  await assert.rejects(ops.tileVersions({ ...restore, digest: sha('<h2>Other</h2>') }), /changed/)
  await assert.rejects(ops.tileVersions({ ...restore, expected: sha('old') }), /changed/)
  assert.equal(await read(), second)
  await swap(path, second)
  await assert.rejects(read(), changed)
})

test('a file or link put in place while the owner is asked is never approved', async (t) => {
  for (const intrude of [
    (path: string) => swap(path, '<h2>Swapped</h2>'),
    (path: string) => pointAt(path, second),
  ]) {
    await t.test('refused', async (t) => {
      const { path, ops, read, chosen, owner } = await setup(t)
      const restore = await chosen()
      owner.during = () => intrude(path)
      await assert.rejects(ops.tileVersions(restore))
      await assert.rejects(read(), /This file changed|regular local tile file/)
    })
  }
})

test('a file or link swapped in after a restore is refused', async (t) => {
  for (const intrude of [(path: string) => swap(path, early), (path: string) => pointAt(path, early)]) {
    await t.test('refused', async (t) => {
      const { path, ops, read, chosen } = await setup(t)
      await ops.tileVersions(await chosen())
      await intrude(path)
      await assert.rejects(read(), /This file changed|regular local tile file/)
    })
  }
})

test('an unpin made while the owner is asked is not undone', async (t) => {
  const { pins, ops, read, chosen, owner, grants } = await setup(t)
  const restore = await chosen()
  owner.during = async () => grants.forget(pins[0].id)
  await ops.tileVersions(restore)
  await assert.rejects(read(), /Select the file/)
})

test('a restore from a window without approvals leaves the approval as it was', async (t) => {
  const { connect, read, chosen } = await setup(t)
  const other = connect()
  await other.tiles({ action: 'list' })
  // That window has to ask for itself, and the owner declines.
  await assert.rejects(other.tileVersions(await chosen()), /Select the file/)
  assert.equal(await read(), second)
})
