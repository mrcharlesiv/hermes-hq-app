import assert from 'node:assert/strict'
import test from 'node:test'
import { botCommand } from '../src/shared/gateways'

test('a Bot command takes only known chats modes and real section names', () => {
  for (const mode of ['', 'off', 'active', 'pinned', 'recent:3']) assert.doesNotThrow(() => botCommand({ kind: 'chats', mode }), mode)
  for (const mode of ['all', 'recent:4', 'Off']) assert.throws(() => botCommand({ kind: 'chats', mode }), /Bot action/, mode)
  for (const section of ['Work', 'Unassigned']) assert.doesNotThrow(() => botCommand({ kind: 'section', section }), section)
  for (const section of ['   ', 'Hidden Bots', 'group chats', ' Group chats '])
    assert.throws(() => botCommand({ kind: 'section', section }), /Bot action/, section)
})
