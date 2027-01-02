import test from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Recovery } from '../electron/recovery'
import { nativeGroups, workspaceURL } from '../src/shared/native'
import type { Outgoing } from '../src/shared/types'

const message: Outgoing = {
  id: 'test-turn',
  profile: 'jasper',
  text: 'Review the sample',
  files: [
    {
      id: 'test',
      name: 'sample.txt',
      path: '/home/never-restored/sample.txt',
      mime: 'text/plain',
      bytes: 20,
    },
  ],
}
const cipher = {
  isEncryptionAvailable: () => true,
  encryptString: (s: string) => Buffer.from(s).reverse(),
  decryptString: (b: Buffer) => Buffer.from(b).reverse().toString(),
}

test('an interrupted send survives restart and belongs to the original profile and home', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'hq-recovery-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  let home = '/one'
  const open = () => new Recovery(dir, cipher, () => home)
  const r = open()
  await assert.rejects(
    r.track(
      message,
      async (assign) => {
        assign('target')
        assert.deepEqual(r.list(), [])
        assert.throws(() => r.dismiss(message.id, message.profile), /still being sent/)
        assert.equal(open().list()[0].sid, 'target')
        throw new Error('Disconnected')
      },
      () => assert.fail(),
    ),
    /Disconnected/,
  )
  const path = join(dir, 'unconfirmed.bin')
  assert.equal(readFileSync(path).includes(message.text), false)
  assert.equal(cipher.decryptString(readFileSync(path)).includes('never-restored'), false)
  const restarted = open()
  home = '/two'
  assert.deepEqual(restarted.list(), [])
  restarted.dismiss(message.id, message.profile)
  home = '/one'
  restarted.dismiss(message.id, 'scout')
  assert.equal(restarted.list()[0].text, message.text)
  assert.deepEqual(restarted.list()[0].files, ['sample.txt'])
  await restarted.track(
    message,
    async () => ({ sid: 'target', run: 'receipt', status: 'unknown' }),
    () => assert.fail(),
  )
  assert.equal(restarted.list().length, 1)
  assert.equal(restarted.list()[0].admission, 'receipt')
  await assert.rejects(
    restarted.track(
      message,
      async () => {
        throw new Error('Retry interrupted')
      },
      () => assert.fail(),
    ),
    /Retry interrupted/,
  )
  assert.equal(restarted.list()[0].admission, 'receipt')
  assert.equal(restarted.list()[0].sid, 'target')
  await restarted.track(
    message,
    async () => ({ sid: 'target', run: 'receipt', status: 'queued' }),
    () => assert.fail(),
  )
  assert.equal(existsSync(path), false)
})
test('a restarted delivery check keeps its gateway timestamp private and reuses it on retry', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'hq-recovery-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const open = () => new Recovery(dir, cipher, () => '/one')
  const send = { ...message, sid: 'chat', files: [], after: 27, afterAt: 1717500000000 }
  await open().track(send, async () => ({ accepted: false }), () => assert.fail())
  const restored = open()
  assert.equal('afterAt' in restored.list()[0], false)
  const retry = await restored.draft(send.profile, send.id)
  assert.equal(retry.afterAt, send.afterAt)
  await restored.track({ ...retry, afterAt: undefined }, async () => ({ accepted: false }), () => assert.fail())
  assert.equal(open().evidence(send.profile, send.sid)[0].afterAt, send.afterAt)
})

test('removing a failed attachment edits the encrypted grants, invalidates a pending read and rejects a stale retry', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'hq-attachment-recovery-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  let home = '/one'
  const published: string[] = []
  const open = () => new Recovery(dir, cipher, () => home, {
    grant: (id) => ({ file: { ...message.files[0], id }, fingerprint: 'sample-' + id }),
    prepareRecovery: async (grant) => () => {
      published.push(grant.file.id)
      return grant.file
    },
  })
  const ids = ['keep-one', 'remove', 'keep-two']
  // All three names are identical. Only the selected capability may go.
  const send = { ...message, sid: 'chat', files: ids.map((id) => ({ ...message.files[0], id })) }
  const q = { id: send.id, profile: send.profile, sid: send.sid, files: ids, file: 'remove' }
  const journal = open()
  await assert.rejects(journal.track(send, async () => {
    assert.throws(() => journal.removeFile(q), /changed/)
    throw Error('Upload refused')
  }, () => assert.fail()), /Upload refused/)
  home = '/second'
  assert.throws(() => journal.removeFile(q), /changed/)
  home = '/one'
  for (const edit of [{ profile: 'ivy' }, { sid: 'other' }, { id: 'other' }, { file: 'absent' }, { files: [...ids].reverse() }])
    assert.throws(() => journal.removeFile({ ...q, ...edit }), /changed/)
  assert.deepEqual(journal.fileIds(), ids)
  const stale = journal.draft(send.profile, send.id)
  open().removeFile(q)
  await assert.rejects(stale, /changed/)
  assert.deepEqual(published, [])
  assert.throws(() => journal.removeFile(q), /changed/)
  let delivered = 0
  const submit = async () => { delivered++; return { accepted: true } }
  await assert.rejects(journal.track({ ...send, retryFiles: true }, submit, () => assert.fail()), /changed/)
  assert.equal(delivered, 0)
  const restarted = open()
  assert.deepEqual(restarted.fileIds(), ['keep-one', 'keep-two'])
  assert.deepEqual(restarted.list()[0].files, ['sample.txt', 'sample.txt'])
  const next = await restarted.draft(send.profile, send.id)
  assert.deepEqual(published, ['keep-one', 'keep-two'])
  assert.equal(next.text, send.text)
  await restarted.track({ ...next, retryFiles: true }, submit, () => assert.fail())
  assert.equal(delivered, 1)
  assert.deepEqual(open().list(), [])
  await assert.rejects(journal.track({ ...send, retryFiles: true }, submit, () => assert.fail()), /changed/)
  assert.equal(delivered, 1)
})

test('a failed removal write preserves the original. A confirmed last removal keeps only a nonempty message', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'hq-file-removal-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const files = {
    grant: () => ({ file: message.files[0], fingerprint: 'sample' }),
    prepareRecovery: async () => () => message.files[0],
  }
  const open = () => new Recovery(dir, cipher, () => '/one', files)
  const q = { profile: message.profile, id: message.id, file: 'test', files: ['test'] }
  const broken = new Recovery(dir, { ...cipher, encryptString: () => { throw Error('Write refused') } }, () => '/one', files)
  for (const text of [message.text, '']) {
    await assert.rejects(open().track({ ...message, fresh: true, text }, async (assign) => {
      assign('new-chat')
      throw Error('Upload refused')
    }, () => assert.fail()), /Upload refused/)
    if (text) {
      assert.throws(() => broken.removeFile(q), /encrypted offline copy/)
      assert.deepEqual(open().fileIds(), ['test'])
    }
    open().removeFile(q)
    assert.deepEqual(open().fileIds(), [])
    if (text) {
      const saved = await open().draft(message.profile, message.id)
      assert.equal(saved.sid, 'new-chat')
      assert.equal(saved.text, text)
      assert.deepEqual(saved.files, [])
      open().dismiss(message.id, message.profile)
    } else assert.deepEqual(open().list(), [])
  }
})

test('a new project draft is released only after Hermes assigns its session', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'hq-project-recovery-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const saved: string[] = []
  const recovery = new Recovery(dir, cipher, () => '/one', undefined, (id) => saved.push(id))
  const project = { id: 'doc', name: 'Work notes' }
  const draft = { ...message, files: [], fresh: true, project, draftTitle: 'Studio review' }
  await assert.rejects(
    recovery.track(draft, async () => { throw new Error('Unsupported project') }, () => assert.fail()),
    /Unsupported project/,
  )
  assert.deepEqual(saved, [])
  assert.deepEqual((await recovery.draft(draft.profile, draft.id)).project, project)
  assert.equal((await recovery.draft(draft.profile, draft.id)).draftTitle, draft.draftTitle)
  await recovery.track(
    draft,
    async (assign) => {
      assert.deepEqual(saved, [])
      assign('project-session')
      assert.deepEqual(saved, [draft.id])
      assign('project-session', draft.text)
      return { sid: 'project-session', run: 'receipt', status: 'queued' }
    },
    () => assert.fail(),
  )
  assert.deepEqual(saved, [draft.id])
  assert.deepEqual(recovery.list(), [])
})
test('unavailable encryption never stores plaintext or retries a delivered turn', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'hq-recovery-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const r = new Recovery(dir, { ...cipher, isEncryptionAvailable: () => false }, () => '/one')
  let warns = 0,
    sent = 0
  const result = await r.track(
    message,
    async () => {
      sent++
      return { accepted: true }
    },
    () => warns++,
  )
  assert.ok(result.accepted)
  assert.ok(warns)
  assert.equal(sent, 1)
  assert.equal(existsSync(join(dir, 'unconfirmed.bin')), false)
})
test('workspace can route only named destinations with no user data', () => {
  const ids = nativeGroups.flatMap((group) => group.entries.map((e) => e.id))
  assert.equal(new Set(ids).size, ids.length)
  for (const id of ids) assert.equal(workspaceURL(id), 'hqbot-workspace://open/' + id)
  for (const id of ['gateway?host=other', 'file:///example', '../settings', 'toString', 'gateway#x', ''])
    assert.throws(() => workspaceURL(id))
})
test('a missing working folder keeps both the unsent text and its recovery copy until a session exists', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'hq-folder-recovery-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const saved: string[] = []
  const recovery = new Recovery(dir, cipher, () => '/one', undefined, (id) => saved.push(id))
  for (const fresh of [true, false]) {
    const draft = { ...message, id: 'new-' + fresh, files: [], fresh, sid: undefined }
    await assert.rejects(
      recovery.track(draft, async () => { throw new Error('Choose the working folder again') }, () => assert.fail()),
      /working folder/,
    )
    assert.ok(!saved.includes(draft.id))
    assert.equal((await recovery.draft(draft.profile, draft.id)).text, draft.text)
    await recovery.track(draft, async (assign) => {
      assign('assigned')
      assert.ok(saved.includes(draft.id))
      return { accepted: true }
    }, () => assert.fail())
  }
  assert.deepEqual(recovery.list(), [])
})

for (const state of ['unavailable', 'basic_text', 'failing'])
  test(`a saved chat still sends its message once while secure storage is ${state}`, async (t) => {
    const dir = mkdtempSync(join(tmpdir(), 'hq-recovery-'))
    t.after(() => rmSync(dir, { recursive: true, force: true }))
    const vault = {
      ...cipher,
      isEncryptionAvailable: () => state !== 'unavailable',
      getSelectedStorageBackend: () => (state === 'basic_text' ? 'basic_text' : 'gnome_libsecret'),
      encryptString: (text: string) => {
        if (state === 'failing') throw Error('Encryption is not available.')
        return cipher.encryptString(text)
      },
    }
    let warned = 0,
      sent = 0
    const receipt = await new Recovery(dir, vault, () => '/one').track(
      { ...message, sid: 'main', files: [] },
      async (assign) => {
        assign('main', message.text)
        sent++
        return { sid: 'main', run: 'run', status: 'started' }
      },
      () => warned++,
    )
    assert.equal(receipt.status, 'started')
    assert.equal(sent, 1)
    assert.ok(warned)
    assert.equal(existsSync(join(dir, 'unconfirmed.bin')), false)
  })
