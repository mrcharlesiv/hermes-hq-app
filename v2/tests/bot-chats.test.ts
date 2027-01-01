import test from 'node:test'
import assert from 'node:assert/strict'
import { botChatRow, botChatsMode, splitBotChats } from '../src/shared/botChats'
import { safePresence } from '../src/shared/gateways'
import { emptyGuiSession } from '../src/shared/sessionVisibility'
import { inOtherApps } from '../src/shared/chatSource'

test('Bot chats stay out of Sessions unless a known choice was saved', () => {
  for (const saved of [undefined, null, '', 'off', 'other', true]) assert.equal(botChatsMode(saved), 'off')
  assert.equal(botChatsMode('mixed'), 'mixed')
  assert.equal(botChatsMode('section'), 'section')
})

test('only the section takes Bot chats out of the list, newest first', () => {
  const list = [{ id: 'side', time: 9 }, { id: 'new', time: 0, botChat: true }, { id: 'otto', time: 5, botChat: true }]
  for (const mode of ['off', 'mixed'] as const)
    assert.deepEqual(splitBotChats(list, mode), { chats: list, botChats: [] })
  const { chats, botChats } = splitBotChats(list, 'section')
  assert.deepEqual([chats.map((c) => c.id), botChats.map((c) => c.id)], [['side'], ['otto', 'new']])
})

test('a Bot chat row belongs to no other app and is no empty placeholder', () => {
  const row = botChatRow('otto-main')
  assert.equal(inOtherApps(row), false)
  assert.equal(emptyGuiSession(row, false), false)
})

test('the main chat’s own state crosses windows only with the shared list’s words', () => {
  const bot = { profile: 'otto', name: 'Otto', unread: 1, working: true, chatUnread: true, chatWorking: true }
  const value = { state: 'online' as const, bots: [bot] }
  const [shared] = safePresence(value, true, true).bots
  assert.deepEqual([shared.chatUnread, shared.chatWorking], [true, true])
  const [plain] = safePresence(value, true, false).bots
  assert.deepEqual([plain.chatUnread, plain.chatWorking], [undefined, undefined])
})
