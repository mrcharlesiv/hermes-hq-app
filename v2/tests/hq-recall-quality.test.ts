import assert from 'node:assert/strict'
import test from 'node:test'
import { excerpt, rankChats, type SearchRow } from '../electron/hqHost/chatSearch'

function message(text: string, seq: number, change: Partial<SearchRow> = {}): SearchRow {
  return { sid: 'travel', role: seq % 2 ? 'user' : 'assistant', at: seq * 1000, text, id: 'turn-' + seq, seq, ...change }
}

// A repeatable retrieval check. A hit at rank one must return the actual decision, not just a question on that topic.
const examples = [
  { query: 'sea glass', texts: ['Pick sea glass for the door.', 'Glass by the sea?'], expected: 1 },
  { query: 'sao paulo', texts: ['We chose São Paulo.'], expected: 1 },
  { query: 'cafe lunch', texts: ['Café lunch starts at noon.', 'We need lunch near a cafeteria.'], expected: 1 },
  { query: 'Orchid Thursday', texts: ['When is Orchid due?', 'Deliver on Thursday.'], expected: 2 },
  { query: '港口 金曜', texts: ['港口の予定は？', '金曜に出発。'], expected: 2 },
  { query: 'Mira approved estimate', texts: ['Mira approved it.'], expected: 1 },
  { query: 'tax 100%', texts: ['Tax is 100%.', 'Tax is 1000.'], expected: 1 },
  { query: 'пУтЬ', texts: ['ПУТЬ к дому'], expected: 1 },
  { query: 'tone', texts: ['Pick the warmer tone.', 'Try stone.'], expected: 1 },
  { query: 'rooms', texts: ['Two rooms.', 'Correction, three rooms.'], expected: 2 },
]
test('the best result answers each of ten fixed history lookups', (t) => {
  let literal = 0
  for (const { query, texts, expected } of examples) {
    const rows = texts.map((text, i) => message(text, i + 1))
    // A narrow, reproducible baseline only. This does not exercise another app or a model.
    const terms = query.toLowerCase().split(' ')
    const last = rows.findLast((row) => terms.every((term) => row.text.toLowerCase().includes(term)))
    if (last?.seq === expected) literal++
    const first = rankChats(rows, terms, 1, 'auto')[0]
    assert.equal(first?.row.seq, expected, query)
  }
  t.diagnostic('Correct first results out of ' + examples.length + ' — literal newest first ' + literal + ', HQ ' + examples.length)
})
test('a full hit wins over a pair, and a pair wins over a partial result', () => {
  const rows = [message('Orchid deadline is Thursday.', 1), message('Thursday.', 2), message('Orchid deadline?', 3)]
  const words = ['orchid', 'deadline', 'thursday']
  const best = rankChats(rows, words, 20, 'auto')
  assert.deepEqual(best.map((hit) => hit.row.seq), [1])
  const [pair] = rankChats(rows.slice(1), words, 20, 'auto')
  assert.equal(pair.paired?.seq, 2)
  assert.equal(pair.row.seq, 3)
  assert.equal(rankChats(rows.slice(2), words, 20, 'auto')[0]?.partial, 2)
  assert.deepEqual(rankChats(rows.slice(1), words, 20, 'all'), [])
  assert.deepEqual(rankChats(rows, words, 20, 'phrase'), [])
  assert.equal(rankChats([message('One\n  one!', 1)], ['one', 'one'], 20, 'phrase').length, 1)
  assert.equal(rankChats([message('One!', 1)], ['one', 'one'], 20, 'phrase').length, 0)
})
test('unrelated messages never make a pair', () => {
  for (const change of [{ sid: 'other' }, { seq: 3 }, { at: 999_999 }, { at: 0 }, { role: 'user' as const }]) {
    const rows = [message('Orchid?', 1), message('Thursday', 2, change)]
    assert.deepEqual(rankChats(rows, ['orchid', 'thursday'], 10, 'auto'), [])
  }
  assert.deepEqual(rankChats([message('Orchid', 1)], ['orchid', 'when', 'when'], 1, 'auto'), [])
})
test('a deeply buried accented phrase points to an offset in the original text', () => {
  const text = 'Cafe\u0301  '.repeat(2300) + 'At the Cafe\u0301 in Montréal, 7pm.'
  const result = excerpt(text, ['cafe', 'in', 'montreal'])
  assert.match(result, /Montréal, 7pm/)
  const start = Number(result.match(/offset (\d+)/)?.[1])
  assert.ok(start > 12_000 && text.slice(start, start + 400).includes('Montréal'))
})
test('an old match is still available behind 10,000 newer distractions', () => {
  function* many() {
    yield message('Blue moon at 7pm', 1)
    for (let i = 2; i < 10_002; i++) yield message('Moon sightings in the blue sky', i)
  }
  const found = rankChats(many(), ['blue', 'moon'], 5, 'auto')
  assert.deepEqual(found.map((hit) => hit.row.seq), [1, 10001, 10000, 9999, 9998])
})
