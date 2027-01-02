import assert from 'node:assert/strict'
import test from 'node:test'

// The store reads these at import time. Every name and folder is fictional.
const saved = new Map<string, string>()
const storage = {
  getItem: (k: string) => saved.get(k) ?? null,
  setItem(k: string, v: string) {
    saved.set(k, String(v))
    Object.defineProperty(storage, k, { value: String(v), enumerable: true, configurable: true })
  },
  removeItem(k: string) {
    saved.delete(k)
    delete (storage as Record<string, unknown>)[k]
  },
}
for (const k of Object.keys(storage)) Object.defineProperty(storage, k, { enumerable: false })
type Reply = (method: string, params: never) => Promise<unknown>
let call: Reply = async () => undefined
let rpc: (profile: string, method: string, params: never) => Promise<unknown> = async () => ({})
const page = Object.assign(globalThis, {
  localStorage: storage as unknown as Storage,
  hq: {
    call: (method: string, params: never) => call(method, params),
    rpc: (profile: string, method: string, params: never) => rpc(profile, method, params),
    windowAction: async () => undefined,
  },
  innerWidth: 1280,
  matchMedia: () => ({ matches: false, addEventListener() {} }),
  requestAnimationFrame: (f: () => void) => setTimeout(f, 0),
  document: {
    querySelector: () => null,
    querySelectorAll: () => [],
    getElementById: () => null,
    activeElement: null,
    hasFocus: () => true,
    visibilityState: 'visible',
    addEventListener() {},
    documentElement: { dataset: {}, style: {} },
  },
})
Object.assign(page, { window: page })
const { addFiles, chooseFiles, openSessionDraft, newChatFor, setDraft, pref, useHQ } =
  await import('../src/store')
const { changeDraftBot, chooseDraftProject, newChatProjects, noteNewChatProject } =
  await import('../src/newChatProjects')
const { prepareFiles, preparingFiles } = await import('../src/preparingFiles')
type State = ReturnType<typeof useHQ.getState>

const settle = (ms = 20) => new Promise((done) => setTimeout(done, ms))
const state = () => useHQ.getState()
const thread = () => state().threads[state().key]
const project = () => thread()?.draftProject?.name
const site = '/Users/me/site',
  ledger = '/Users/me/ledger',
  press = '/Users/me/press'
const listed = (id: string, name: string, path: string, more = {}) => ({
  id,
  slug: id,
  name,
  created_at: 1,
  primary_path: path,
  folders: [{ path }],
  ...more,
})
let projects: Record<string, unknown[]> = {}
let folders: unknown[] = []

function reset(newChatsIn?: 'last') {
  for (const k of [...saved.keys()]) storage.removeItem(k)
  projects = {
    atlas: [listed('site-a', 'Site', site), listed('ledger', 'Ledger', ledger)],
    ivy: [listed('site-i', 'Site', site)],
  }
  folders = []
  call = async (method) => (method === 'foundFolders' ? folders : undefined)
  rpc = async (profile, method) => (method === 'projects.list' ? { projects: projects[profile] ?? [] } : {})
  useHQ.setState({
    status: 'online',
    host: { engine: 'hermes' } as unknown as State['host'],
    bots: ['atlas', 'ivy', 'wren'].map((id) => ({ id, name: id })) as unknown as State['bots'],
    threads: {},
    key: '',
    windowTabs: [],
    sessionPanel: 'open',
    sessionOrigin: undefined,
    sessionPrompt: undefined,
    workspace: undefined,
    noChat: false,
    notice: undefined,
  } as Partial<State>)
  pref({
    newChatsIn,
    newChatKey: { mode: 'session', profile: 'atlas' },
    sessionPrefs: {},
    hideSessionProjects: false,
  })
}
async function open() {
  openSessionDraft()
  await settle()
}

test('a new chat starts in no project until Last used is chosen', async () => {
  reset()
  noteNewChatProject('atlas', ledger)
  await open()
  assert.equal(thread().profile, 'atlas')
  assert.equal(project(), undefined)
})

test('Last used opens with the Bot’s last project, and another Bot with its own', async () => {
  reset('last')
  noteNewChatProject('atlas', ledger)
  noteNewChatProject('ivy', site)
  await open()
  assert.deepEqual(thread().draftProject, { id: 'ledger', name: 'Ledger', key: ledger })
  await changeDraftBot(state().key, 'ivy')
  assert.equal(thread().profile, 'ivy')
  assert.equal(thread().draftProject?.id, 'site-i')
  await changeDraftBot(state().key, 'atlas')
  assert.equal(project(), 'Ledger')
  // Wren has no last project, so the one on screen would stay only if Wren had it.
  await changeDraftBot(state().key, 'wren')
  assert.equal(thread().profile, 'wren')
  assert.equal(project(), undefined)
})

test('a chat started from a Bot’s row also selects it, but only where the project can be seen', async () => {
  reset('last')
  noteNewChatProject('ivy', site)
  newChatFor('ivy')
  await settle()
  assert.equal(project(), 'Site')
  reset('last')
  noteNewChatProject('ivy', site)
  useHQ.setState({ sessionPanel: undefined })
  newChatFor('ivy')
  await settle()
  assert.equal(project(), undefined)
})

test('a folder nobody saved is a last project too', async () => {
  reset('last')
  noteNewChatProject('atlas', press)
  folders = [{ path: press, name: 'press' }]
  await open()
  assert.deepEqual(thread().draftProject, { id: 'folder:' + press, name: 'press', key: press, folder: true })
})

test('an archived, hidden, deleted or unreadable project leaves the chat in no project', async () => {
  const cases: (() => void)[] = [
    () => (projects.atlas = [listed('ledger', 'Ledger', ledger, { archived: true })]),
    () => pref({ sessionPrefs: { archivedProjects: [ledger] } }),
    () => (projects.atlas = []),
    () => (rpc = async () => Promise.reject(Error('offline'))),
  ]
  for (const break_ of cases) {
    reset('last')
    noteNewChatProject('atlas', ledger)
    break_()
    await open()
    assert.equal(thread().profile, 'atlas')
    assert.equal(project(), undefined)
    assert.equal(state().notice, undefined)
  }
})

test('No project is one step away and is then the last choice', async () => {
  reset('last')
  noteNewChatProject('atlas', ledger)
  await open()
  setDraft('Plan the stand', state().key)
  chooseDraftProject(state().key, 'atlas')
  assert.equal(project(), undefined)
  assert.equal(thread().draft, 'Plan the stand')
  assert.equal(newChatProjects('atlas').last, '')
  setDraft('', state().key)
  await open()
  assert.equal(project(), undefined)
})

test('Home’s own New chat stays in no project', async () => {
  reset('last')
  noteNewChatProject('atlas', ledger)
  openSessionDraft(true)
  await settle()
  assert.equal(project(), undefined)
})

test('text typed while the project is read goes along, and an earlier draft stays where it was', async () => {
  reset('last')
  noteNewChatProject('atlas', ledger)
  openSessionDraft()
  setDraft('Check the totals', state().key)
  await settle()
  assert.equal(project(), 'Ledger')
  assert.equal(thread().draft, 'Check the totals')
  reset()
  noteNewChatProject('atlas', ledger)
  await open()
  setDraft('From before', state().key)
  pref({ newChatsIn: 'last' })
  await open()
  assert.equal(project(), undefined)
  assert.equal(thread().draft, 'From before')
})

test('a late answer never overrides a choice made meanwhile', async () => {
  reset('last')
  noteNewChatProject('atlas', ledger)
  let release = () => {}
  const read = rpc
  rpc = async (...ask) => {
    await new Promise<void>((done) => (release = done))
    return read(...ask)
  }
  openSessionDraft()
  await settle()
  chooseDraftProject(state().key, 'atlas')
  release()
  await settle()
  assert.equal(project(), undefined)
})

test('leaving an untouched chat leaves no tab behind, as without a project', async () => {
  reset('last')
  noteNewChatProject('atlas', ledger)
  useHQ.setState({ key: 'somewhere', threads: {} })
  await open()
  assert.equal(project(), 'Ledger')
  const before = state().windowTabs.filter((tab) => tab.draftKey).length
  await open()
  assert.equal(state().windowTabs.filter((tab) => tab.draftKey).length, before)
  assert.equal(before <= 1, true)
})

test('Ask Every Time keeps the first message and selects the chosen Bot’s project', async () => {
  reset('last')
  pref({ newChatKey: { mode: 'session', profile: '' } })
  noteNewChatProject('ivy', site)
  openSessionDraft()
  useHQ.setState({ sessionPrompt: 'Sketch the cover' })
  await changeDraftBot(state().key, 'ivy')
  assert.equal(thread().profile, 'ivy')
  assert.equal(project(), 'Site')
  assert.equal(thread().draft, 'Sketch the cover')
})

test('a file picked while the project is read lands in the chat on screen', async () => {
  reset('last')
  noteNewChatProject('atlas', ledger)
  const file = { id: 'f1', name: 'totals.csv', bytes: 12, mime: 'text/csv' }
  let pick = (_: unknown) => {}
  call = (method) =>
    method === 'pick'
      ? new Promise((done) => (pick = done))
      : Promise.resolve(method === 'foundFolders' ? [] : undefined)
  openSessionDraft()
  const picking = chooseFiles()
  await settle()
  assert.equal(project(), 'Ledger')
  pick([file])
  await picking
  assert.deepEqual(
    thread().files.map((item) => item.name),
    ['totals.csv'],
  )
})

test('a file dropped while the project is read goes along, and the chat waits for it', async () => {
  reset('last')
  noteNewChatProject('atlas', ledger)
  let staged = (_: unknown) => {}
  openSessionDraft()
  const first = state().key
  const dropping = prepareFiles(first, [{ name: 'totals.csv' } as File], () =>
    new Promise((done) => (staged = done as typeof staged)))
  await settle()
  assert.equal(project(), 'Ledger')
  assert.equal(preparingFiles(first), false)
  assert.equal(preparingFiles(state().key), true)
  staged({ id: 'f1', name: 'totals.csv', bytes: 12, mime: 'text/csv' })
  await dropping
  assert.deepEqual(thread().files.map((item) => item.name), ['totals.csv'])
  assert.equal(preparingFiles(state().key), false)
  assert.equal(state().notice, undefined)
})

test('a late answer leaves the keyboard where the person put it', async () => {
  const doc = document as unknown as { activeElement: unknown; querySelector: (q: string) => unknown }
  const { activeElement, querySelector } = doc
  let focused = 0
  doc.querySelector = (query) => (query === '#composer' ? { focus: () => focused++ } : null)
  try {
    for (const [id, more] of [
      ['session-search', 0],
      ['composer', 1],
    ] as const) {
      reset('last')
      noteNewChatProject('atlas', ledger)
      openSessionDraft()
      focused = 0
      doc.activeElement = { id }
      await settle()
      assert.equal(project(), 'Ledger')
      assert.equal(focused, more)
    }
  } finally {
    Object.assign(doc, { activeElement, querySelector })
  }
})

test('Ask Every Time selects the chosen Bot’s project after an earlier chat in another', async () => {
  reset('last')
  noteNewChatProject('atlas', ledger)
  noteNewChatProject('ivy', site)
  await open()
  assert.equal(project(), 'Ledger')
  pref({ newChatKey: { mode: 'session', profile: '' } })
  openSessionDraft()
  assert.equal(state().noChat, true)
  await changeDraftBot(state().key, 'ivy')
  assert.equal(thread().profile, 'ivy')
  assert.equal(project(), 'Site')
})

test('of two quick Bot choices the second one counts', async () => {
  reset('last')
  noteNewChatProject('atlas', ledger)
  noteNewChatProject('ivy', site)
  noteNewChatProject('wren', press)
  projects.wren = [listed('press-w', 'Press', press)]
  await open()
  const first = changeDraftBot(state().key, 'ivy')
  await changeDraftBot(state().key, 'wren')
  await first
  assert.equal(thread().profile, 'wren')
  assert.equal(project(), 'Press')
})

test('another Bot’s unsent message opens where it was written', async () => {
  reset()
  noteNewChatProject('atlas', ledger)
  noteNewChatProject('ivy', site)
  newChatFor('ivy')
  setDraft('From before', state().key)
  pref({ newChatsIn: 'last' })
  await open()
  assert.equal(project(), 'Ledger')
  await changeDraftBot(state().key, 'ivy')
  assert.equal(thread().profile, 'ivy')
  assert.equal(project(), undefined)
  assert.equal(thread().draft, 'From before')
})

test('another Bot’s attached file is not hidden behind its last project', async () => {
  reset()
  noteNewChatProject('atlas', ledger)
  noteNewChatProject('ivy', site)
  newChatFor('ivy')
  await addFiles([{ id: 'f1', name: 'cover.png', bytes: 12, mime: 'image/png' }])
  pref({ newChatsIn: 'last' })
  await open()
  assert.equal(project(), 'Ledger')
  await changeDraftBot(state().key, 'ivy')
  assert.equal(project(), undefined)
  assert.equal(thread().files.length, 1)
})

test('Ask Every Time from Home stays in no project, and only that time', async () => {
  reset('last')
  pref({ newChatKey: { mode: 'session', profile: '' } })
  noteNewChatProject('ivy', site)
  openSessionDraft(true)
  await changeDraftBot(state().key, 'ivy')
  assert.equal(thread().profile, 'ivy')
  assert.equal(project(), undefined)
  openSessionDraft()
  await changeDraftBot(state().key, 'ivy')
  assert.equal(project(), 'Site')
})
