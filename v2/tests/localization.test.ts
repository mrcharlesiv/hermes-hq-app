import { test } from 'node:test'
import assert from 'node:assert/strict'
import { forThisComputer, interfaceLanguage, uiText } from '../src/shared/localization'
import { dockCommands, menuState } from '../electron/desktopMenu'
import catalog from '../src/shared/chinese.json'
import { destinations } from '../src/workspace'

test('the preferred supported language and explicit Chinese script take precedence', () => {
  for (const tag of ['zh', 'zh-CN', 'zh_SG', 'zh-Hans-HK'])
    assert.equal(interfaceLanguage([tag]), 'zh-Hans')
  for (const tag of ['zh-TW', 'zh-HK', 'zh-MO', 'zh-Hant-CN'])
    assert.equal(interfaceLanguage([tag]), 'zh-Hant')
  assert.equal(interfaceLanguage(['fr', 'zh-TW', 'en']), 'zh-Hant')
  assert.equal(interfaceLanguage(['en-GB', 'zh-CN']), 'en')
  assert.equal(interfaceLanguage(['?', 'de']), 'en')
  assert.equal(interfaceLanguage([]), 'en')
})

test('each Chinese script covers the workspace and preserves placeholders and English fallback', () => {
  for (const [key, pair] of Object.entries(catalog)) {
    assert.equal(pair.length, 2)
    assert.equal(uiText(key, 'en'), process.platform === 'darwin' ? key : forThisComputer(key))
    for (const value of pair) {
      assert.ok(value.trim(), key)
      assert.deepEqual(value.match(/%@/g), key.match(/%@/g), key)
    }
  }
  for (const lang of ['zh-Hans', 'zh-Hant'] as const) {
    for (const { label } of Object.values(destinations)) assert.notEqual(uiText(label, lang), label)
    assert.equal(uiText('Unknown label', lang), 'Unknown label')
    assert.equal(uiText('constructor', lang), 'constructor')
  }
})

test('read-owner admission errors have both Chinese variants without changing English', () => {
  for (const key of ['Choose a visible conversation.', 'Choose one linked conversation.', 'Read sync is not enabled for this source.']) {
    assert.ok(Object.hasOwn(catalog, key), key)
    for (const lang of ['zh-Hans', 'zh-Hant'] as const) assert.notEqual(uiText(key, lang), key)
    assert.equal(uiText(key, 'en'), key)
  }
})

test('All Gateways presentation copy is registered in both scripts and keeps inserted data verbatim', () => {
  const keys = [
    '%@ of %@ online',
    '%@ unread chats',
    'Choose how speech becomes text first.',
    'Set up voice input',
    'Share Sessions sources and offer the All Gateways view. Each window keeps its own tabs and history.',
    'Choose a Bot in All Gateways.',
    'Choose an available conversation.',
    'Draft: %@',
    'Manage in Hermes Cloud',
    'Refresh Bots',
    'This conversation is unavailable.',
    'Unread chats',
    'Use Chats in this conversation to start a chat on %@.',
  ]
  for (const key of keys) {
    assert.ok(Object.hasOwn(catalog, key), key)
    for (const lang of ['zh-Hans', 'zh-Hant'] as const) assert.notEqual(uiText(key, lang), key)
    assert.equal(uiText(key, 'en'), key)
  }
  for (const lang of ['en', 'zh-Hans', 'zh-Hant'] as const) {
    const data = 'Settings $&'
    assert.ok(
      uiText('Draft: %@', lang)
        .replace('%@', () => data)
        .endsWith(data),
    )
    assert.ok(
      uiText('Use Chats in this conversation to start a chat on %@.', lang)
        .replace('%@', () => data)
        .includes(data),
    )
  }
})

test('All Gateways list and new-chat controls reuse paired catalog entries', () => {
  const keys = [
    'Sort by',
    'Group by',
    'Recent activity',
    'Manual',
    'Pinned Bots',
    'Sections',
    'None',
    'Filter and sort Bots',
    'New chat',
    'New Chat',
    'New Chat With…',
    'Choose a Bot',
    'Cancel',
    'No Bots',
    'Offline',
    'Connecting…',
    'Sleeping',
    'Retry',
    'Read-only gateway.',
  ]
  for (const key of keys) {
    assert.ok(Object.hasOwn(catalog, key), key)
    for (const lang of ['zh-Hans', 'zh-Hant'] as const) assert.notEqual(uiText(key, lang), key)
  }
})

test('Dock commands keep names that look like labels or replacement patterns', () => {
  const menu = menuState({ ready: true, places: [], canMemo: true, recent: [{ id: 'sample', label: 'Settings $&' }] })
  const labels = dockCommands(menu, () => {}, key => uiText(key, 'zh-Hant')).map(item => item.label)
  assert.ok(labels.includes('開啟 Settings $&'))
  assert.ok(labels.includes('為 Settings $& 錄製語音備忘錄'))
})

test('Linux names its own keyring and file manager, and a gateway’s Mac keeps its words', () => {
  const linux = (text: string) => forThisComputer(text, false, true)
  for (const [mac, here] of [
    ['HQ couldn’t open your saved gateways. Unlock Keychain and reopen HQ.', 'HQ couldn’t open your saved gateways. Unlock the keyring and reopen HQ.'],
    ['Could not save this account securely. Check Keychain access.', 'Could not save this account securely. Check keyring access.'],
    ['HQ keeps your device key and sign-in details in the %@ Keychain.', 'HQ keeps your device key and sign-in details in the %@ keyring.'],
    ['Show in Finder', 'Show in File Manager'],
    ['Preview unavailable. Open this item in Finder.', 'Preview unavailable. Open this item in your file manager.'],
    ['Enter code on Mac…', 'Enter code on this computer…'],
    [
      'Open the guide and copy the macOS command under “Without Hermes Desktop”. Press ⌘ Space, open Terminal, paste the command and press Return.',
      'Open the guide and copy the Linux command under “Without Hermes Desktop”. Open a terminal, paste the command and press Enter.',
    ],
  ])
    assert.equal(linux(mac), here)
  for (const [key, pair] of Object.entries(catalog))
    for (const text of [key, ...pair]) {
      const said = linux(text)
      if (!/\bMac\b/.test(said)) assert.doesNotMatch(said, /Keychain|Finder|访达|钥匙串|鑰匙圈/, text)
      else assert.equal(said, forThisComputer(text, false, false), text)
    }
  const gateway = 'Unlock the Mac and resume sharing in Hermes HQ Screen.'
  assert.equal(linux(gateway), gateway)
  // The Windows wording is not touched by the Linux names.
  assert.equal(forThisComputer('Show in Finder', true), 'Show in File Explorer')
})
