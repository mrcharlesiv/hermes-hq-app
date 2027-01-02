import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import { setImmediate } from 'node:timers/promises'
import test from 'node:test'
import { followPage, recoverPage } from '../electron/pageLifecycle'

function fixture() {
  const events: string[] = []
  const state = { crashed: false, closed: false, quitting: false }
  const web = Object.assign(new EventEmitter(), {
    isDestroyed: () => state.closed,
    isCrashed: () => state.crashed,
    reload: () => { events.push('reload'); state.crashed = false },
  })
  const window = Object.assign(new EventEmitter(), {
    webContents: web,
    isDestroyed: () => state.closed,
    close: () => { events.push('close'); state.closed = true },
  })
  let choose!: (response: number) => void
  followPage(window as never, undefined, {
    navigating() {}, leave: () => events.push('leave'), closed() {},
  })
  recoverPage(window as never, {
    stopping: () => state.quitting,
    notify: detail => { assert.match(detail, /Bots may still be working/); events.push('notice') },
    ask: options => {
      assert.deepEqual(options.buttons, ['Close Window', 'Try Again'])
      assert.equal(options.cancelId, 0)
      events.push('ask')
      return new Promise(resolve => { choose = response => resolve({ response }) })
    },
  })
  return {
    events, state,
    gone(reason = 'crashed') {
      state.crashed = true
      web.emit('render-process-gone', {}, { reason })
    },
    ready() { web.emit('did-finish-load') },
    async answer(response: number) { choose(response); await setImmediate() },
  }
}

test('one reload follows page cleanup, then a repeated crash waits for an explicit choice', async () => {
  const f = fixture()
  f.ready()
  f.gone('killed')
  assert.deepEqual(f.events, ['leave', 'reload'])
  f.ready()
  f.ready()
  f.gone('oom')
  assert.deepEqual(f.events, ['leave', 'reload', 'notice', 'leave', 'ask'])
  await f.answer(1)
  assert.equal(f.events.at(-1), 'reload')
  f.gone()
  await f.answer(0)
  assert.deepEqual(f.events.slice(-3), ['leave', 'ask', 'close'])
  assert.equal(f.events.filter(event => event === 'reload').length, 2)
})

test('clean exit, quitting and a window closed during the prompt never restart it', async () => {
  const f = fixture()
  f.gone('clean-exit')
  f.state.quitting = true
  f.gone()
  assert.deepEqual(f.events, ['leave', 'leave'])
  f.state.quitting = false
  f.gone()
  f.gone()
  f.state.closed = true
  await f.answer(1)
  assert.deepEqual(f.events.slice(-3), ['reload', 'leave', 'ask'])
})
