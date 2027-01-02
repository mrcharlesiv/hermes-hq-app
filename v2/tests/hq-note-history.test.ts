import assert from 'node:assert/strict'
import { mkdtempSync, realpathSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test, { type TestContext } from 'node:test'
import { previousNotes } from '../electron/hqHost/noteHistory'
import { memoryLimit } from '../electron/hqHost/prompt'
import { HostError, type Fields } from '../electron/hqHost/types'
import { localPrincipal } from '../electron/hqHost/wire'
import type { HQNoteHistory, HQNotePreview } from '../src/shared/hqHost'
import { allowsRead } from '../src/shared/readOnly'
import { fakeMac } from './support/fake-phone'

const code = (name: string) => (error: unknown) => error instanceof HostError && error.code === name
const profile = 'otto'

async function setup(t: TestContext) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'hq-note-versions-')))
  const mac = await fakeMac(root, { confirm: async () => true, confirmFull: async () => true })
  t.after(async () => {
    await mac.service.close()
    rmSync(root, { recursive: true, force: true })
  })
  const list = async (id = profile) => (await mac.ask({ action: 'noteHistory', profile: id })).noteHistory!
  const save = async (text: string, id = profile) => {
    const { notes } = await mac.ask({ action: 'notes', profile: id })
    return (await mac.ask({ action: 'saveNotes', profile: id, revision: notes!.revision, text })).notes!
  }
  const preview = async (history: HQNoteHistory, id = history.versions[0].id) =>
    (await mac.ask({ action: 'noteVersion', profile: history.agentId, revision: history.current.revision, id })).noteVersion!
  const restore = async (history: HQNoteHistory, id = history.versions[0].id) =>
    (await mac.ask({ action: 'restoreNotes', profile: history.agentId, revision: history.current.revision, id, confirm: true })).noteHistory!
  const clear = async (history: HQNoteHistory) =>
    (await mac.ask({ action: 'clearNoteHistory', profile: history.agentId, revision: history.current.revision, confirm: true })).noteHistory!
  return { mac, host: mac.host(), save, list, preview, restore, clear }
}

test('recover just one stored note without displacing newer notes or accepting stale or edited selections', async t => {
  const { mac, save, list, restore } = await setup(t)
  const old = await save('- Jasmine\n- Tea\n- Coffee')
  const now = await save('- Tea\n- Cocoa')
  const q = { action: 'recoverNote' as const, profile: (await list()).agentId, revision: now.revision, id: old.revision, index: 1, confirm: true as const }
  for (const index of [-1, 2, 0.5, NaN]) await assert.rejects(mac.ask({ ...q, index }), code('INVALID_REQUEST'))
  const history = (await mac.ask(q)).noteHistory!
  assert.equal(history.current.text, '- Tea\n- Cocoa\n- Coffee')
  assert.ok(history.current.restored)
  await assert.rejects(mac.ask(q), code('CONFLICT'))
  assert.equal((await restore(history)).current.text, now.text)
  const long = await save('x'.repeat(memoryLimit))
  await assert.rejects(mac.ask({ ...q, revision: long.revision }), /Make room/)
  assert.equal((await list()).current.text, long.text)
})

test('empty, edited and deleted notes compare exactly, including repeated lines. Restore and Undo always advance', async t => {
  const { mac, host, save, list, preview, restore, clear } = await setup(t)
  const events: Fields[] = []
  host.listen((event, payload) => { if (event === 'agents.changed') events.push(payload) })
  const start = await list()
  assert.deepEqual(start.versions, [])
  const before = await save('- Tea\r\n* Tea\n- Old garden secret\n')
  const after = await save('- Tea\n- Coffee')
  await save('- Tea\r\n- Coffee') // same normalized text
  const history = await list()
  assert.equal(history.current.actor, 'desktop')
  assert.deepEqual(history.versions.map(v => v.id), [before.revision, start.current.revision])
  assert.equal(JSON.stringify(history).includes('garden secret'), false)
  assert.deepEqual(await preview(history), {
    agentId: profile, text: before.text, revision: before.revision, limit: memoryLimit,
    added: ['Tea', 'Old garden secret'], removed: ['Coffee'],
  })
  assert.equal((await preview(history, history.versions[1].id)).text, '')
  assert.equal(events.length, 2)
  await assert.rejects(restore(history, after.revision), code('CONFLICT'))
  const restored = await restore(history)
  assert.equal(restored.current.text, before.text)
  assert.equal(restored.current.restored, true)
  assert.notEqual(restored.current.revision, before.revision)
  assert.equal(restored.versions[0].id, after.revision)
  await assert.rejects(mac.ask({ action: 'saveNotes', profile, revision: before.revision, text: 'late' }), code('CONFLICT'))
  const undone = await restore(restored)
  assert.equal(undone.current.text, after.text)
  assert.notEqual(undone.current.revision, after.revision)
  for (const stale of [preview, restore, clear]) await assert.rejects(stale(history), code('CONFLICT'))
  assert.equal(events.length, 4)
  assert.ok(events.every(row => row.agentId === profile && Object.keys(row).length === 2))
  assert.doesNotMatch(JSON.stringify(mac.logs), /garden secret/)
  await save('')
  const deleted = await list()
  assert.equal(deleted.current.text, '')
  assert.equal((await restore(deleted)).current.text, after.text)
})

test('stale, unconfirmed and read-only actions cannot change live notes or remove versions', async t => {
  const { mac, save, list, preview, restore, clear } = await setup(t)
  const one = await save('a')
  const { revision } = await save('b')
  const history = await list()
  const change = { profile, revision, id: one.revision, confirm: false as true }
  for (const action of ['restoreNotes', 'clearNoteHistory'] as const) {
    await assert.rejects(mac.ask({ action, ...change }), code('CONFIRM_REQUIRED'))
    assert.equal(allowsRead('hqHost', { action }), false)
  }
  for (const action of ['noteHistory', 'noteVersion']) assert.ok(allowsRead('hqHost', { action }))
  mac.flags.readOnly = true
  assert.equal((await preview(await list())).text, one.text)
  await assert.rejects(restore(history), /read-only/i)
  await assert.rejects(clear(history), /read-only/i)
  mac.flags.readOnly = false
  assert.deepEqual(await list(), history)
  const cleaned = await clear(history)
  assert.deepEqual(cleaned.versions, [])
  assert.deepEqual(cleaned.current, history.current)
  await assert.rejects(preview(history), code('CONFLICT'))
  await assert.rejects(restore(history), code('CONFLICT'))
  await save('after clearing')
  assert.deepEqual((await list()).versions.map(row => row.id), [revision])
})

test('history is private to a Bot incarnation across restarts, copies, erasure and handle reuse', async t => {
  const { mac, save, list, preview, restore, clear } = await setup(t)
  const first = await list()
  await save('Private entry')
  await save('')
  const old = await list()
  await save('Also private', 'wren')
  const other = await list('wren')
  await assert.rejects(preview(other, old.versions[0].id), code('CONFLICT'))
  await assert.rejects(restore(other, old.versions[0].id), code('CONFLICT'))
  await mac.host().request('agents.duplicate', { agentId: profile, name: 'Copy' }, localPrincipal)
  assert.deepEqual((await list('copy')).versions, [])
  assert.equal((await list('copy')).current.text, '')
  await mac.again()
  assert.deepEqual(await list(), old)
  await clear(other)
  assert.equal((await preview(old)).text, 'Private entry')
  const host = mac.host()
  const order = host.store.getBot(profile)!.order
  await host.bots.remove(profile, true)
  assert.equal(host.store.db.prepare('SELECT 1 FROM hq_note_versions WHERE bot=?').get(order), undefined)
  await assert.rejects(list(), code('NOT_FOUND'))
  const made = host.bots.create({ name: 'Otto', model: { provider: 'codex', model: 'writer' } })
  assert.equal(made.id, profile)
  const fresh = await list()
  assert.notEqual(fresh.current.revision, first.current.revision)
  assert.deepEqual(fresh.versions, [])
  await assert.rejects(restore(fresh, old.versions[0].id), code('CONFLICT'))
  assert.equal((await list('wren')).current.text, 'Also private')
  // An older app deletes the Bot directly. The next open must clean up its orphaned history.
  const wren = host.store.getBot('wren')!.order
  host.store.db.prepare('DELETE FROM bots WHERE id=?').run('wren')
  await mac.again()
  assert.equal(mac.host().store.db.prepare('SELECT 1 FROM hq_note_versions WHERE bot=?').get(wren), undefined)
})

test('the count stays bounded across clock changes. Rollback never publishes half a revision', async t => {
  const { host, list, preview, restore } = await setup(t)
  const { store } = host
  const first = await list()
  for (let n = 0; n <= previousNotes + 1; n++) store.saveMemory(profile, 'row ' + n, 90 - n)
  const history = await list()
  assert.equal(history.versions.length, previousNotes)
  assert.equal((await preview(history)).text, 'row ' + previousNotes)
  assert.equal((await preview(history, history.versions.at(-1)!.id)).text, 'row 1')
  await assert.rejects(restore(history, first.current.revision), code('CONFLICT'))
  store.db.exec("CREATE TEMP TRIGGER fail_save BEFORE UPDATE OF memory ON bots BEGIN SELECT RAISE(ABORT, 'failed'); END")
  assert.throws(() => host.notes.save(profile, history.current.revision, 'not written'))
  assert.deepEqual(await list(), history)
  store.db.exec('DROP TRIGGER fail_save')
  store.db.exec("CREATE TEMP TRIGGER fail_history BEFORE INSERT ON hq_note_versions BEGIN SELECT RAISE(ABORT, 'failed'); END")
  assert.throws(() => host.notes.restore(profile, history.current.revision, history.versions[0].id, true))
  assert.deepEqual(await list(), history)
})

test('a file save, an older app and an oversized legacy save obey the same boundaries', async t => {
  const { host, list, preview, restore } = await setup(t)
  const file = { name: 'MEMORY.md', agentId: profile }
  await host.request('agents.files.set', { ...file, content: 'one', expectedMissing: true }, localPrincipal)
  const read = await host.request('agents.files.get', file, localPrincipal) as { file: { hash: string } }
  const write = { ...file, content: 'two', expectedHash: read.file.hash }
  await host.request('agents.files.set', write, localPrincipal)
  await assert.rejects(host.request('agents.files.set', write, localPrincipal), code('CONFLICT'))
  const before = await list()
  assert.equal((await preview(before)).text, 'one')
  assert.equal(before.current.actor, 'desktop')
  assert.match(read.file.hash, /^[a-f0-9]{64}$/)
  const originalAgain = await restore(before)
  assert.equal(originalAgain.current.text, 'one')
  await assert.rejects(host.request('agents.files.set', write, localPrincipal), code('CONFLICT'))
  host.store.db.prepare('UPDATE bots SET memory=?, memory_at=? WHERE id=?').run('other app\r\nwith old line endings', 1, profile)
  const legacy = await list()
  assert.equal(legacy.current.actor, 'unknown')
  await assert.rejects(restore(before), code('CONFLICT'))
  host.notes.save(profile, legacy.current.revision, 'today')
  const back = await restore(await list())
  assert.equal(back.current.text, 'other app\r\nwith old line endings')
  assert.equal(back.versions[1].id, legacy.current.id)
  const long = 'x'.repeat(memoryLimit + 1)
  host.store.saveMemory(profile, long, 1)
  await assert.rejects(restore(await list()), code('CONFLICT'))
  host.notes.save(profile, (await list()).current.revision, 'short')
  assert.ok((await list()).versions.every(item => item.size <= memoryLimit))
})

test('paired history uses the phone allowlist and checks permissions and confirmation on every mutation', async t => {
  const { mac, host, save, list } = await setup(t)
  const phone = { id: 'p', name: 'Test iPad', full: false }
  let paired = true
  Object.assign(mac.service['phones']!, { has: () => paired, asHost: () => paired ? phone : undefined })
  const principal = { phone, scopes: new Set<string>() }
  const methods = ['hq.notes.history', 'hq.notes.version', 'hq.notes.recover', 'hq.notes.restore', 'hq.notes.clearHistory']
  for (const name of methods) {
    assert.ok((host.hello('c', principal).features as { methods: string[] }).methods.includes(name))
    await assert.rejects(host.request(name, { agentId: profile }, localPrincipal), code('UNKNOWN_METHOD'))
  }
  const ask = <T = HQNoteHistory>(name: string, params: Fields = {}) =>
    host.request('hq.notes.' + name, { agentId: profile, ...params }, principal) as Promise<T>
  const old = await save('Before')
  await ask('save', { revision: old.revision, text: 'After', actor: 'bot' })
  const history = await ask('history')
  assert.equal(history.current.actor, 'phone')
  const target = { revision: history.current.id, id: old.revision, index: 0, confirm: true }
  assert.equal((await ask<HQNotePreview>('version', target)).text, 'Before')
  await assert.rejects(ask('recover', { ...target, index: '0' }), code('INVALID_REQUEST'))
  await assert.rejects(ask('restore', { ...target, id: 1 }), code('INVALID_REQUEST'))
  await assert.rejects(ask('restore', { ...target, confirm: 'yes' }), code('INVALID_REQUEST'))
  await assert.rejects(ask('clearHistory', { revision: 1 }), code('INVALID_REQUEST'))
  for (const method of ['restore', 'recover', 'clearHistory']) await assert.rejects(ask(method, { ...target, confirm: false }), code('CONFIRM_REQUIRED'))
  host.bots.save(profile, host.bots.get(profile)!.revision, { access: 'full' })
  assert.equal((await ask<HQNotePreview>('version', target)).text, 'Before')
  for (const method of ['restore', 'recover', 'clearHistory']) await assert.rejects(ask(method, target), code('FULL_ACCESS'))
  phone.full = true
  mac.flags.readOnly = true
  for (const method of ['restore', 'recover', 'clearHistory']) await assert.rejects(ask(method, target), code('READ_ONLY'))
  mac.flags.readOnly = false
  const changed = await ask('restore', { ...target, text: 'ignore me', actor: 'bot' })
  assert.equal(changed.current.text, 'Before')
  assert.equal(changed.current.actor, 'phone')
  assert.ok(changed.current.restored)
  await assert.rejects(ask('clearHistory', target), code('CONFLICT'))
  const recovered = await ask('recover', { revision: changed.current.id, id: history.current.id, confirm: true, index: 0, text: 'ignore me' })
  assert.equal(recovered.current.text, 'Before\n- After')
  assert.equal(recovered.current.actor, 'phone')
  assert.deepEqual((await ask('clearHistory', { revision: recovered.current.id, confirm: true })).versions, [])
  assert.equal((await list()).current.text, 'Before\n- After')
  paired = false
  await assert.rejects(ask('history'), /removed|paired|connected/i)
})
