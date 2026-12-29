import test from 'node:test'
import assert from 'node:assert/strict'
import { chatLayout, isForeground } from '../src/shared/notifications'
import { panelColumns, taskLayout } from '../src/shared/taskPanel'

test('a task chat is in front only while the Tasks panel shows it', () => {
  const state = { key: 'jasper::task', panelChat: { key: 'jasper::task' }, workspace: { page: 'tasks' } }
  const front = (patch: object = {}, focused = true) => isForeground('jasper::task', { ...state, ...patch }, focused)
  assert.equal(front(), true)
  // The page behind it may still hold a hidden manage view or a narrow window's drawer.
  assert.equal(front({ manage: true, noChat: true, sidebarOpen: true }), true)
  assert.equal(front({}, false), false)
  assert.equal(front({ workspace: { page: 'jobs' } }), false)
  assert.equal(front({ panelChat: undefined }), false)
  assert.equal(front({ modal: 'search' }), false)
  assert.equal(front({ gatewayOpen: true }), false)
  // A thread takes the chat's place in the panel.
  assert.equal(chatLayout({ ...state, reply: { key: 'thread' } }, false, false).mainVisible, false)
})

test('three columns keep their minimum widths, or the task takes the page', () => {
  assert.deepEqual(panelColumns(1400, true), { panelOnly: false, panel: 560 })
  assert.deepEqual(panelColumns(1000, true), { panelOnly: false, panel: 440 })
  assert.deepEqual(panelColumns(850, true), { panelOnly: false, panel: 318 })
  assert.deepEqual(panelColumns(800, true), { panelOnly: true, panel: 0 })
  assert.deepEqual(panelColumns(700, false), { panelOnly: false, panel: 390 })
  assert.deepEqual(panelColumns(450, false), { panelOnly: true, panel: 0 })
})

test('list, details and chat stand side by side, folding the lists before giving up', () => {
  assert.deepEqual(taskLayout(1300, true, true), { view: 'columns', sidebar: true, panel: 0, detail: 300, chat: 484 })
  const folded = taskLayout(1050, true, true)
  assert.deepEqual([folded.view, folded.sidebar, folded.detail], ['columns', false, 300])
  assert.ok(folded.chat >= 340 && 1050 - folded.detail - folded.chat - 24 >= 260)
  // Extra room goes to the chat first.
  assert.deepEqual([taskLayout(924, false, true).chat, taskLayout(1000, false, true).chat, taskLayout(1000, false, true).detail], [340, 416, 300])
  assert.deepEqual([taskLayout(923, true, true).view, taskLayout(923, true, true).sidebar], ['panel', true])
  assert.equal(taskLayout(500, false, true).view, 'page')
  assert.equal(taskLayout(1300, true, false).view, 'panel')
})
