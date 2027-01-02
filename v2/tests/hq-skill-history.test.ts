import assert from 'node:assert/strict'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, renameSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test, { type TestContext } from 'node:test'
import { previousSkills } from '../electron/hqHost/skillHistory'
import { HostError, type Fields } from '../electron/hqHost/types'
import { localPrincipal } from '../electron/hqHost/wire'
import type { HQSkillBots, HQSkillHistory, HQSkillPreview } from '../src/shared/hqHost'
import { allowsRead } from '../src/shared/readOnly'
import { fakeMac } from './support/fake-phone'

const code = (name: string) => (error: unknown) => error instanceof HostError && error.code === name
const name = 'garden'
async function setup(t: TestContext, bots: HQSkillBots = ['otto']) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'hq-skill-history-')))
  const mac = await fakeMac(root, { confirm: async () => true, confirmFull: async () => true }, undefined, undefined,
    { trash: async path => renameSync(path, join(root, 'trash')) })
  t.after(async () => { await mac.service.close(); rmSync(root, { recursive: true, force: true }) })
  const create = async () => (await mac.ask({ action: 'createSkill', name, description: 'Private description', instructions: 'One\nOld step\nThree', bots })).skill!
  const made = await create()
  const get = async () => (await mac.ask({ action: 'skill', name })).skill!
  const save = async (instructions: string, description = 'Today', revision?: string) =>
    (await mac.ask({ action: 'saveSkill', name, revision: revision ?? (await get()).revision, instructions, description })).skill!
  const list = async () => (await mac.ask({ action: 'skillHistory', name })).skillHistory!
  const preview = async ({ revision, versions }: HQSkillHistory, id = versions[0].id) =>
    (await mac.ask({ action: 'skillVersion', name, revision, id })).skillVersion!
  const restore = async ({ revision, versions }: HQSkillHistory, id = versions[0].id) =>
    (await mac.ask({ action: 'restoreSkill', name, revision, id, confirm: true })).skillHistory!
  const clear = async ({ revision }: HQSkillHistory) =>
    (await mac.ask({ action: 'clearSkillHistory', name, revision, confirm: true })).skillHistory!
  return { mac, made, create, get, save, list, preview, restore, clear, file: join(made.folder, 'SKILL.md'), root }
}

test('managed edits, Bot edits, comparison, restore, undo and clear share one revision chain', async t => {
  const { mac, made, get, save, list, preview, restore, clear, file } = await setup(t)
  const start = await list()
  assert.deepEqual(start.versions, [])
  assert.equal(start.current.actor, 'desktop')
  assert.equal(start.current.id, made.revision)
  await save('One\nNew step\nThree')
  const history = await list()
  assert.deepEqual(history.versions.map(v => v.id), [start.current.id])
  assert.doesNotMatch(JSON.stringify(history), /Private|Old step|New step|folder|instructions/)
  await save('One\nNew step\nThree')
  assert.deepEqual(await list(), history)
  const view = await preview(history)
  assert.deepEqual(view.earlier, { description: made.description, instructions: made.instructions })
  assert.deepEqual(view.change, { line: 2, add: 'Old step', remove: 'New step' })
  assert.equal(view.current.instructions, 'One\nNew step\nThree')
  assert.equal((await get()).instructions, view.current.instructions)
  const skills = mac.service['core']!.skills
  const tools = skills.tools({ bot: 'otto', guard: { access: 'ask', approve: async () => 'once', question: async () => undefined } })
  const run = (tool: string, extra: Fields = {}) => tools.find(v => v.name === tool)!.run({ name, ...extra }, { id: 'c', signal: new AbortController().signal, progress() {} })
  assert.deepEqual(tools.map(t => t.name), ['use_skill', 'read_skill_file', 'save_skill'])
  assert.doesNotMatch(JSON.stringify([await skills.forBot('otto'), await run('use_skill'), await run('read_skill_file', { path: 'SKILL.md' })]), /Private|Old step/)
  assert.deepEqual(readdirSync(made.folder), ['SKILL.md'])
  assert.equal((await run('save_skill', { description: 'New words', instructions: 'Bot wrote this.' })).error, undefined)
  const bot = await list()
  assert.equal(bot.current.actor, 'bot')
  for (const op of [preview, restore, clear]) await assert.rejects(op(history), code('CONFLICT'))
  await mac.again()
  assert.deepEqual(await list(), bot)
  const restored = await restore(bot)
  assert.equal((await get()).instructions, view.current.instructions)
  assert.equal(restored.current.restored, true)
  assert.notEqual(restored.current.id, history.current.id)
  assert.equal(restored.versions[0].actor, 'bot')
  await assert.rejects(save('Stale', 'Stale', history.current.id), code('CONFLICT'))
  const undone = await restore(restored)
  assert.equal((await get()).instructions, 'Bot wrote this.')
  assert.notEqual(undone.current.id, bot.current.id)
  assert.equal((await preview(undone)).earlier.instructions, view.current.instructions)
  const before = readFileSync(file)
  const cleared = await clear(undone)
  assert.deepEqual(cleared.current, undone.current)
  assert.deepEqual(cleared.versions, [])
  assert.deepEqual(readFileSync(file), before)
  for (const op of [preview, restore, clear]) await assert.rejects(op(undone), code('CONFLICT'))
  assert.doesNotMatch(JSON.stringify(mac.logs), /Private|Old step|Bot wrote/)
})

test('restore applies two fields to the current file only and respects recipients, metadata, permissions and missing files', async t => {
  const { mac, made, save, get, list, preview, restore, file } = await setup(t, ['otto', 'wren'])
  const script = join(made.folder, 'old.sh')
  writeFileSync(script, 'deleted')
  writeFileSync(file, readFileSync(file, 'utf8').replace('name: garden', 'name: garden\nallowed-tools: obsolete'))
  await save('Next')
  const history = await list()
  rmSync(script)
  writeFileSync(file, readFileSync(file, 'utf8').replace('allowed-tools: obsolete', 'license: keep'))
  if (process.platform !== 'win32') chmodSync(file, 0o600)
  await assert.rejects(restore(history), code('CONFLICT'))
  const beforeGrantChange = await list()
  await mac.ask({ action: 'skillBots', name, bots: ['otto'] })
  await assert.rejects(restore(beforeGrantChange), code('CONFLICT'))
  const current = await list()
  assert.doesNotMatch(JSON.stringify(await preview(current)), /obsolete|license|old.sh|wren/)
  assert.doesNotMatch(String(mac.host().store.db.prepare('SELECT body FROM hq_skill_versions WHERE body IS NOT NULL').get()?.body), /obsolete|old.sh|wren/)
  const restored = await restore(current)
  assert.deepEqual((await get()).bots, ['otto'])
  assert.equal((await get()).instructions, made.instructions)
  assert.equal((await mac.service['core']!.skills.forBot('wren')).text, '')
  assert.match(readFileSync(file, 'utf8'), /license: keep/)
  assert.doesNotMatch(readFileSync(file, 'utf8'), /obsolete/)
  if (process.platform !== 'win32') assert.equal(statSync(file).mode & 0o777, 0o600)
  assert.ok(!existsSync(script))
  rmSync(file)
  await assert.rejects(restore(restored), code('CONFLICT'))
  assert.ok(!existsSync(file))
  if (process.platform !== 'win32') {
    const other = join(made.folder, 'other')
    writeFileSync(other, 'do not replace')
    symlinkSync(other, file)
    await assert.rejects(restore(restored), code('CONFLICT'))
    assert.equal(readFileSync(other, 'utf8'), 'do not replace')
  }
})

test('private text never follows a new grant, copied Bot, recreated handle or skill with a reused name', async t => {
  const { mac, made, save, list, restore, preview, create, root } = await setup(t)
  const saved = await save('Current')
  const old = await list()
  const host = mac.host()
  await host.request('agents.duplicate', { agentId: 'otto', name: 'Copy' }, localPrincipal)
  const shared = await list()
  assert.equal(shared.versions[0].canRestore, false)
  await assert.rejects(restore(shared), code('CONFLICT'))
  await mac.ask({ action: 'skillBots', name, bots: 'all' })
  await assert.rejects(restore(await list()), code('CONFLICT'))
  await host.bots.remove('otto', true)
  host.bots.create({ name: 'Otto', model: { provider: 'codex', model: 'writer' } })
  await mac.ask({ action: 'skillBots', name, bots: ['otto'] })
  await assert.rejects(restore(await list()), code('CONFLICT'))
  await mac.ask({ action: 'deleteSkill', name, revision: saved.revision })
  assert.equal(host.store.db.prepare('SELECT * FROM hq_skill_versions').get(), undefined)
  await assert.rejects(list(), code('NOT_FOUND'))
  const fresh = await create()
  assert.notEqual(fresh.revision, made.revision)
  assert.deepEqual((await list()).versions, [])
  await assert.rejects(preview(old), code('CONFLICT'))
  await save('Same name')
  const previous = await list()
  renameSync(made.folder, join(root, 'removed'))
  mkdirSync(made.folder)
  writeFileSync(join(made.folder, 'SKILL.md'), readFileSync(join(root, 'removed', 'SKILL.md')))
  assert.deepEqual((await list()).versions, [])
  await assert.rejects(restore(previous), code('CONFLICT'))
  await mac.again()
  assert.equal(mac.host().store.db.prepare('SELECT * FROM hq_skill_versions').get(), undefined)
})

test('bounded copies, scoped ids, read-only and confirmation checks, failed publication and concurrent writers', async t => {
  const { mac, save, list, get, restore, clear, preview, file } = await setup(t)
  for (let i = 0; i < previousSkills + 3; i++) await save('Version ' + i)
  const history = await list()
  assert.equal(history.versions.length, previousSkills)
  assert.equal((await preview(history, history.versions.at(-1)!.id)).earlier.instructions, 'Version 2')
  const { revision } = history
  const id = history.versions[0].id
  await mac.ask({ action: 'createSkill', name: 'other', description: 'Other', instructions: 'Keep', bots: ['otto'] })
  await assert.rejects(mac.ask({ action: 'skillVersion', name: 'other', revision, id }), code('CONFLICT'))
  for (const action of ['restoreSkill', 'clearSkillHistory'] as const) {
    await assert.rejects(mac.ask({ action, name, revision, id, confirm: false as true }), code('CONFIRM_REQUIRED'))
    assert.equal(allowsRead('hqHost', { action }), false)
  }
  for (const action of ['skillHistory', 'skillVersion']) assert.equal(allowsRead('hqHost', { action }), true)
  mac.flags.readOnly = true
  assert.equal((await list()).canChange, false)
  assert.equal((await preview(history)).earlier.instructions, 'Version ' + (previousSkills + 1))
  await assert.rejects(restore(history), /read-only/)
  await assert.rejects(clear(history), /read-only/)
  mac.flags.readOnly = false
  const db = mac.host().store.db
  db.exec("CREATE TEMP TRIGGER fail_history BEFORE INSERT ON hq_skill_versions BEGIN SELECT RAISE(ABORT, 'failed'); END")
  const unchanged = readFileSync(file)
  await assert.rejects(restore(history))
  assert.deepEqual(readFileSync(file), unchanged)
  assert.deepEqual(await list(), history)
  db.exec('DROP TRIGGER fail_history')
  const result = await Promise.allSettled([restore(history), clear(history)])
  assert.deepEqual(result.map(x => x.status), ['fulfilled', 'rejected'])
  assert.equal((await get()).revision, (await list()).current.id)
})

test('paired device selects only reviewed versions and must retain permission for all recipients', async t => {
  const { mac, save, get, list, made } = await setup(t)
  const host = mac.host()
  const phone = { id: 'phone', name: 'Fixture iPad', full: false }
  Object.assign(mac.service['phones']!, { has: () => true, asHost: () => phone })
  const principal = { phone, scopes: new Set<string>() }
  const ask = <T = HQSkillHistory>(method: string, more: Fields = {}) =>
    host.request('hq.skills.' + method, { name, agentId: 'otto', ...more }, principal) as Promise<T>
  await save('Today')
  const methods = ['hq.skills.history', 'hq.skills.version', 'hq.skills.restore', 'hq.skills.clearHistory']
  for (const method of methods) {
    assert.ok((host.hello('c', principal).features as { methods: string[] }).methods.includes(method))
    await assert.rejects(host.request(method, { name, agentId: 'otto' }, localPrincipal), code('UNKNOWN_METHOD'))
  }
  await assert.rejects(ask('history', { agentId: 'wren' }), code('NOT_FOUND'))
  await assert.rejects(ask('history', { agentId: 'missing' }), code('NOT_FOUND'))
  const own = await ask('history')
  const target = { revision: own.revision, id: made.revision, confirm: true }
  assert.doesNotMatch(JSON.stringify(own), /Private|Old step|folder|instructions|wren/)
  assert.equal((await ask<HQSkillPreview>('version', target)).earlier.instructions, made.instructions)
  await assert.rejects(ask('version', { ...target, id: 33 }), code('INVALID_REQUEST'))
  await assert.rejects(ask('restore', { ...target, confirm: 'true' }), code('INVALID_REQUEST'))
  await assert.rejects(ask('restore', { ...target, revision: (await list()).revision }), code('CONFLICT'))
  for (const method of ['restore', 'clearHistory']) await assert.rejects(ask(method, { ...target, confirm: false }), code('CONFIRM_REQUIRED'))
  await mac.ask({ action: 'skillBots', name, bots: 'all' })
  const other = await ask('history', { agentId: 'wren' })
  assert.deepEqual(other.versions, [])
  assert.equal(other.canClear, false)
  for (const method of ['version', 'restore', 'clearHistory'])
    await assert.rejects(ask(method, { ...target, agentId: 'wren', revision: other.revision }), code('CONFLICT'))
  await save('Shared')
  const shared = await ask('history')
  const review = { revision: shared.revision, id: shared.versions[0].id, confirm: true }
  host.bots.save('wren', host.bots.get('wren')!.revision, { access: 'full' })
  assert.equal((await ask('history')).canChange, false)
  for (const method of ['restore', 'clearHistory']) await assert.rejects(ask(method, review), code('FULL_ACCESS'))
  phone.full = true
  mac.flags.readOnly = true
  for (const method of ['restore', 'clearHistory']) await assert.rejects(ask(method, review), code('READ_ONLY'))
  mac.flags.readOnly = false
  const gone = ask('restore', review)
  host.forgetPhone(phone.id)
  await assert.rejects(gone, code('HQ_PHONE_REMOVED'))
  assert.equal((await get()).instructions, 'Shared')
  const restored = await ask('restore', { ...review, instructions: 'Ignore', actor: 'bot', bots: [], path: 'other' })
  assert.equal(restored.current.actor, 'phone')
  assert.equal((await get()).instructions, 'Today')
  assert.equal((await get()).bots, 'all')
  const undone = await ask('restore', { revision: restored.revision, id: restored.versions[0].id, confirm: true })
  assert.equal((await get()).instructions, 'Shared')
  await assert.rejects(ask('clearHistory', review), code('CONFLICT'))
  assert.deepEqual((await ask('clearHistory', { revision: undone.revision, confirm: true })).versions, [])
})
