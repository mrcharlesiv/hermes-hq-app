import assert from 'node:assert/strict'
import test from 'node:test'
import {captureSource, findQuoteSource, linkedQuoteRows, quoteKey, quotedWords, type QuoteRow} from '../src/shared/quoteTarget'
import {editQuoteRanges, quoteSubmission} from '../src/shared/quoteProvenance'

const row = (id: string, text: string, role = 'assistant'): QuoteRow => ({id, role, text})
const plan = '**Friday · Studio review**\n\n1. Compare the `brass` sample.\n2. See [the drawings](https://example.org/d).'

test('flattened Markdown and text selected on screen match their source', () => {
  const flat = plan.replace(/\s+/g, ' ')
  for (const quote of [flat, 'Compare the brass sample.\nSee the drawings.', 'Studio review'])
    assert.deepEqual(findQuoteSource([row('a', plan)], quote, undefined, true), {id: 'a'})
})

test('a whole reply cut at 1000 characters still matches', () => {
  const long = 'Studio note. ' + 'Compare the samples under [daylight](https://example.org/light) again. '.repeat(30)
  const cut = long.replace(/\s+/g, ' ').trim().slice(0, 999) + '…'
  assert.deepEqual(findQuoteSource([row('a', long)], cut, undefined, true), {id: 'a'})
  assert.ok(quotedWords(cut).length > 300)
})

test('repeated words take the nearest earlier message unless the source was saved', () => {
  const rows = [row('a', 'Use linen.'), row('b', 'Use linen.'), row('c', 'Unrelated')]
  assert.deepEqual(findQuoteSource(rows, 'Use linen.', undefined, true), {id: 'b'})
  const first = captureSource(rows, 'a')!
  assert.equal(first.later, 1)
  assert.deepEqual(findQuoteSource(rows, 'Use linen.', first, true), {id: 'a'})
  // A stored row ID replaces the streamed one: the checksum and position remain.
  const stored = rows.map((item, i) => ({...item, id: 'row:' + i}))
  assert.deepEqual(findQuoteSource(stored, 'Use linen.', first, true), {id: 'row:0'})
})

test('a source still streaming when quoted is found by its words', () => {
  const source = captureSource([{...row('s', 'The first half'), pending: true}], 's')!
  assert.equal(source.partial, true)
  assert.deepEqual(findQuoteSource([row('row:1', 'The first half and the rest.')], 'The first half', source, false), {id: 'row:1'})
})

test('a saved source asks for older pages before falling back to words', () => {
  const source = captureSource([row('row:1', 'Original words.')], 'row:1')!
  const later = [row('row:9', 'Original words. Repeated with more.')]
  assert.equal(findQuoteSource(later, 'Original words.', source, false), 'older')
  assert.deepEqual(findQuoteSource(later, 'Original words.', source, true), {id: 'row:9'})
  assert.equal(findQuoteSource(later, 'Never said', undefined, false), 'older')
  assert.equal(findQuoteSource(later, 'Never said', undefined, true), 'none')
})

test('only user and assistant words are sources, and own words come before quoted ones', () => {
  const rows = [row('a', 'Use linen.', 'user'), row('b', '> Use linen.\n\nAgreed.', 'user'), row('t', 'Use linen.', 'tool')]
  assert.deepEqual(findQuoteSource(rows, 'Use linen.', undefined, true), {id: 'a'})
  assert.equal(captureSource(rows, 't'), undefined)
})

test('linked rows use the IDs the transcript draws, including folded members', () => {
  const rows = linkedQuoteRows([{key: 'k1', role: 'assistant', text: 'Hello'},
    {key: 'g', role: 'assistant', text: '', activity: {title: 'With Nova', rows: [{key: 'm', role: 'assistant', text: 'Folded'}]}}])
  assert.deepEqual(rows.map(item => item.id), ['k1', '["g","m"]'])
})

test('draft edits keep a quote source and the hq-q1 ID stays unchanged', () => {
  const source = {id: 'a', print: '0123456789abcdef', later: 0}
  assert.deepEqual(editQuoteRanges('> x', 'A\n> x', [{start: 0, end: 3, source}]), [{start: 2, end: 5, source}])
  const id = quoteSubmission('00000000-0000-4000-8000-000000000001', '> x', [{start: 0, end: 3, source}])
  assert.match(id, /^hq-q1-[0-9a-f-]{36}\.1\.1\.[0-9a-f]{16}$/)
  // The sender and a later reader derive the same key, and it does not reveal the input ID.
  assert.equal(quoteKey(id), quoteKey('00000000-0000-4000-8000-000000000001'))
  assert.match(quoteKey(id)!, /^[0-9a-f]{32}$/)
  assert.equal(quoteKey('row:7'), undefined)
})
