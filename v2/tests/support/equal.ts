// EQUAL numbers refer to the Mac All Gateways evidence register. A gap is an exact
// own/peer pair, never permission to ignore a category. Delete a row on convergence.
export const scenario = {
  '01.scope': 'source and destination window', '05.preview': 'main preview',
  '06.draft': 'draft indicator on leaving', '09.row': 'row menu',
  '20.text': 'formatted transcript', '20.time': 'inline times', '20.log': 'transcript accessibility label', '21.scroll': 'scroll recovered',
  '21.loading': 'warm return while resume is held', '21.requests': 'attach and page requests',
  '22.toolbar': 'header controls', '22.menu': 'chat menu', '22.layout': 'control rectangles',
  '25.tabs': 'inner strip', '29.draft': 'draft recovered', '30.composer': 'input controls',
  '30.menu': 'composer menu', '30.suggestion': 'Suggest next message (off by default, enabled for probe)',
  '34.send': 'submission', '55.focus': 'focus after Escape',
  '79.unread': 'manual unread', '80.read': 'unread while held and after resume',
}
export type Step = keyof typeof scenario
export type Gap = [Step, 3 | 4, unknown, unknown]
const menu = (...items: string[]) => items.map(i => 'menuitem:' + i + ':enabled')
const buttons = (...items: string[]) => items.map(i => 'button:' + i + ':enabled')
const row = menu('Edit Face', 'Edit Bot', 'Share', 'Copy Bot handle', 'Chat history')
const mark = menu('Mark as unread', 'Mute Bot', 'Pin Bot', 'Set as Main Bot', 'Chats under Atlas', 'Move to section')
const start = menu('Share', 'Find in chat\n⌘ F', 'Bot Info', 'Go to first message\n⌘ Home', 'New chat\n⌥ ⌘ N')
const end = menu('Mark Bot as unread', 'Mute Bot', 'Pin Bot', 'Bot actions')
const model = buttons('Model and controls for Atlas', 'Chats', 'Chat actions')
const open = 'session.resume', page = 'session.transcript'
const gaps = (mac: boolean): Gap[] => [
  ['09.row', 4,
    [...menu('Bot Info', 'New chat\n⌥ ⌘ N'), ...row, ...menu('Talk', 'Memo', 'Watch browser', 'View screen'), ...mark,
      ...menu('Add to Group Chat…', 'Add to Favorites', 'Duplicate Bot', 'Hide from Bots', 'Delete Bot…')],
    [...menu('Bot Info', 'New chat'), ...row, ...mark, ...menu('Hide from Bots')]],
  ['20.time', 3, 0, 37],
  ['20.log', 3, 'Messages', 'Conversation with Atlas'],
  ['21.loading', 3, { busy: false, editable: true, send: true, links: 1, spinner: 0 },
    { busy: true, editable: true, send: false, links: 0, spinner: 0 }],
  ['21.requests', 3, [[open, page], [open]], [[open, page], [open, page]]],
  ['22.toolbar', 3, [...buttons('Model · studio'), ...model, ...buttons('Browser', 'Inspector')],
    [...buttons(`Atlas · ${mac ? 'This Mac' : 'Studio'}\nStudio`), ...model]],
  ['22.menu', 3,
    [...start, ...menu('Branch chat', 'Threads'), 'menuitemcheckbox:Read Replies Aloud:enabled:false',
      ...menu('Files', 'Watch browser', 'View screen'), ...end], [...start, ...end]],
  ['22.layout', 3, [[333, 45, 770, 60], [333, 45, 770, 846], [424, 903, 553, 20]],
    [[333, 45, 1090, 60], [333, 45, 1090, 846], [478, 903, 800, 20]]],
  ['30.composer', 3, [...buttons('Composer actions'), 'textarea:Prompt:enabled', ...buttons('Start voice input', 'Start voice chat')],
    [...buttons('Composer actions', 'Attach files'), 'textarea:Message Atlas:enabled', ...buttons('Start voice input'), 'button:Send message:disabled']],
  ['30.menu', 3, menu('Add files\n⌘ O', ...(mac ? ['Add folder'] : []), 'Add link…', 'Voice memo', 'Phone call', 'Model',
    'Quick thinking', 'Chat commands\n/', 'Prompt library', 'Context & tokens'),
    [...menu('Voice memo', 'Add files', 'Add link…', 'Model', 'Chat commands\n/'), 'menuitem:Prompt library:disabled']],
  ['30.suggestion', 3, true, false],
]
export const expected: Record<string, Gap[]> = { mac: gaps(true), studio: gaps(false) }
