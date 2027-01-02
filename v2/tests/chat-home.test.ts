import test, { type TestContext } from 'node:test'
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, readdirSync, realpathSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { chatHome } from '../electron/chatHome'
import { Continuity } from '../electron/continuity'
import type { FileGrant, Files } from '../electron/files'
import { MemoTakes } from '../electron/memoTakes'
import { Outbox } from '../electron/outbox'
import { Recovery } from '../electron/recovery'
import { pendingReply, replyKey } from '../src/draftReply'
import { draftKey, draftTitleKey, readDraftTitle } from '../src/draftTitle'
import { draftInList, forgetMetadata } from '../src/sessionMetadata'
import { prepareTextDrafts } from '../src/shared/profileRename'
import { wav } from '../src/shared/voiceMemo'

const cipher = {
  isEncryptionAvailable: () => true,
  encryptString: (s: string) => Buffer.from(s).reverse(),
  decryptString: (b: Buffer) => Buffer.from(b).reverse().toString(),
}
const files = {
  draftGrant: (id: string): FileGrant => ({ file: { id, name: 'plan.txt', mime: 'text/plain', bytes: 4 }, fingerprint: 'one' }),
  prepareRecovery: async (grant: FileGrant) => () => grant.file,
} as unknown as Files

function setup(t: TestContext) {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), 'hq-chat-home-')))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const folder = (name: string) => {
    const path = join(dir, name)
    mkdirSync(path)
    return path
  }
  return { dir, root: folder('data'), first: folder('first'), second: folder('second') }
}

test('the first Hermes folder keeps the existing drafts; another one always gets the same separate name', (t) => {
  const { dir, root, first, second } = setup(t)
  assert.equal(chatHome(root, first), '')
  const other = chatHome(root, second)
  assert.match(other, /^[a-f0-9]{16}$/)
  assert.equal(chatHome(root, second), other)
  assert.equal(chatHome(root, first), '')
  assert.equal(chatHome(root, first + '/'), '')
  if (process.platform !== 'win32') {
    symlinkSync(first, join(dir, 'link'))
    assert.equal(chatHome(root, join(dir, 'link')), '')
  }
  assert.deepEqual(readdirSync(root), ['chat-home.json'])
})

test('a Hermes folder that is not there yet never claims the drafts', (t) => {
  const { dir, root, first } = setup(t)
  assert.equal(chatHome(root, join(dir, 'missing')), '')
  assert.deepEqual(readdirSync(root), [])
  assert.equal(chatHome(root, first), '')
  assert.deepEqual(readdirSync(root), ['chat-home.json'])
})

test('a moved Hermes folder takes its drafts along, and an unreadable record hides nothing', (t) => {
  const { root, first, second } = setup(t)
  assert.equal(chatHome(root, first), '')
  rmSync(first, { recursive: true })
  assert.equal(chatHome(root, second), '')
  assert.equal(chatHome(root, second), '')
  writeFileSync(join(root, 'chat-home.json'), '{')
  assert.equal(chatHome(root, second), '')
  const blocked = join(root, 'file')
  writeFileSync(blocked, '')
  assert.equal(chatHome(blocked, second), '')
})

test('two Hermes folders with a Bot of the same name never see or delete each other’s unsent work', async (t) => {
  const { root, first, second } = setup(t)
  const open = (folder: string) => {
    const name = chatHome(root, folder)
    const bot = (profile: string) => join(folder, profile)
    const recovery = new Recovery(root, cipher, bot)
    return {
      bot,
      recovery,
      outbox: (home: typeof bot | (() => undefined) = bot) => new Outbox(root, cipher, home, files, undefined, name),
      continuity: new Continuity(root, cipher, files, bot, undefined, name),
      takes: new MemoTakes(root, cipher, () => folder),
    }
  }
  const one = open(first),
    two = open(second)
  const fill = async (at: typeof one, label: string) => {
    await at.recovery.track(
      { id: 'sent-' + label, profile: 'otto', sid: 'main', text: 'Unconfirmed ' + label, files: [] },
      async (assign) => {
        assign('main', 'Unconfirmed ' + label)
        return { sid: 'main', run: '', status: 'unknown' }
      },
      () => assert.fail(),
    )
    const box = at.outbox()
    box.note(['otto'])
    box.perform({ action: 'add', id: 'queued-' + label, profile: 'otto', key: 'otto::', text: 'Queued ' + label, files: [] })
    at.continuity.remember({ profile: 'otto', key: 'otto::', ids: [label] })
    at.takes.perform({
      action: 'save',
      key: 'otto::',
      profile: 'otto',
      clip: { data: wav(new Float32Array(16000).fill(0.25)), seconds: 1, wave: [10, 40] },
    })
  }
  await fill(one, 'one')
  await fill(two, 'two')
  const left = (at: typeof one) => [
    at.recovery.list().map((row) => row.text),
    at.outbox().list().map((row) => [row.text, row.paused]),
    at.continuity.index().map((row) => row.labels[0].id),
    at.takes.list(false).length,
  ]
  assert.deepEqual(left(one), [['Unconfirmed one'], [['Queued one', true]], ['one'], 1])
  assert.deepEqual(left(two), [['Unconfirmed two'], [['Queued two', true]], ['two'], 1])
  // Before the roster loads, a queue goes by the last Bot seen in this folder.
  assert.deepEqual(one.outbox(() => undefined).list().map((row) => row.text), ['Queued one'])
  assert.deepEqual(two.outbox(() => undefined).list().map((row) => row.text), ['Queued two'])

  const gone = two.bot('otto')
  two.recovery.forget('otto', gone)
  two.outbox(() => undefined).forget('otto', gone)
  two.continuity.forget('otto', gone)
  two.takes.forget('otto')
  assert.deepEqual(left(two), [[], [], [], 0])
  assert.deepEqual(left(one), [['Unconfirmed one'], [['Queued one', true]], ['one'], 1])
})

test('each Hermes folder keeps its own offline copy of recent chats', (t) => {
  const { root, first, second } = setup(t)
  const open = (folder: string) =>
    new Continuity(root, cipher, files, (profile) => join(folder, profile), undefined, chatHome(root, folder))
  const shelf = (name: string) => ({
    selected: 'otto::',
    bots: [{ id: 'otto', name }] as never,
    chats: [{ key: 'otto::', profile: 'otto', title: name, rows: [], savedAt: 1 }],
  })
  open(first).keep(shelf('One'))
  assert.equal(open(second).recent(), undefined)
  open(second).keep(shelf('Two'))
  assert.equal(open(first).recent()?.chats[0].title, 'One')
  open(second).clear()
  assert.equal(open(first).recent()?.chats[0].title, 'One')
})

test('typed drafts keep their storage key for the first folder and never cross to another one', (t) => {
  const data = new Map<string, string>()
  const storage = new Proxy({} as Storage, {
    get: (_target, key) =>
      ({
        getItem: (k: string) => data.get(k) ?? null,
        setItem: (k: string, v: string) => void data.set(k, v),
        removeItem: (k: string) => void data.delete(k),
      })[key as string],
    ownKeys: () => [...data.keys()],
    getOwnPropertyDescriptor: () => ({ enumerable: true, configurable: true }),
  })
  const before = { window: Reflect.get(globalThis, 'window'), localStorage: Reflect.get(globalThis, 'localStorage') }
  t.after(() => {
    for (const [key, value] of Object.entries(before)) Object.defineProperty(globalThis, key, { value, configurable: true, writable: true })
  })
  const at = (draftHome?: string) => {
    Object.defineProperty(globalThis, 'window', { value: { hq: { draftHome } }, configurable: true, writable: true })
    forgetMetadata()
  }
  Object.defineProperty(globalThis, 'localStorage', { value: storage, configurable: true, writable: true })
  at()
  assert.equal(draftKey('otto::'), 'hq.draft:otto::')
  data.set(draftKey('otto::draft-new'), '"Lunch plan"')
  data.set(draftTitleKey('otto::draft-new'), '"Lunch"')
  assert.equal(replyKey('otto::'), 'hq.draft-reply:otto::')
  data.set(replyKey('otto::'), '{"id":"one"}')
  at('ab12')
  assert.equal(pendingReply('otto::'), undefined)
  assert.equal(draftInList('otto::draft-new'), false)
  assert.equal(readDraftTitle('otto::draft-new'), undefined)
  data.set(draftKey('otto::'), '"Garden plan"')
  data.set(replyKey('otto::'), '{"id":"two"}')
  assert.ok(pendingReply('otto::'))
  prepareTextDrafts(storage, 'otto', 'wren', [draftKey(''), replyKey('')])()
  assert.equal(data.get(draftKey('wren::')), '"Garden plan"')
  assert.ok(pendingReply('wren::'))
  at()
  assert.equal(draftInList('otto::draft-new'), true)
  assert.equal(readDraftTitle('otto::draft-new'), 'Lunch')
  assert.equal(draftInList('wren::'), false)
  assert.equal(pendingReply('wren::'), undefined)
  assert.equal(data.get(replyKey('otto::')), '{"id":"one"}')
})
