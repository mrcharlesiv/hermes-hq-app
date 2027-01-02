import {test} from 'node:test'
import assert from 'node:assert/strict'
import {toMessages} from '../src/shared/messages'
import {quotePreview,userQuoteBlocks} from '../src/shared/selectionQuotes'

test('compact preview cleans prose without interpreting HTML or losing URL words',()=>{
  assert.equal(quotePreview('> **Friday** · `Studio`\n\n- Bring [samples](https://example.com)\n1. Review'), 'Friday · Studio Bring samples Review')
  assert.equal(quotePreview('<script>literal</script>'), '<script>literal</script>')
  const url='https://example.com/'+ 'x'.repeat(1000)
  assert.equal(quotePreview(url),url)
})
test('code excerpts stay exact; previews never cap stored text',()=>{
  const code='```ts\nconst x = `literal`;\n> x\n```'
  assert.equal(quotePreview(code),code)
  assert.equal(quotePreview('const x = `literal`;\nx > 2'),'const x = `literal`;\nx > 2')
  const text='line '.repeat(1000)
  assert.equal(quotePreview(text),text)
  assert.equal(quotePreview('let    x = 1;\n\n  x += 2;'),'let    x = 1;\n\n  x += 2;')
})
test('splitting preserves every interleaved answer, quote-only and fenced comparisons',()=>{
  assert.deepEqual(userQuoteBlocks('> first\n\nanswer\n\n> second').map(b=>[b.quote,b.text]),[[true,'first'],[false,'\n\nanswer\n\n'],[true,'second']])
  assert.deepEqual(userQuoteBlocks('> only'),[{quote:true,text:'only'}])
  assert.deepEqual(userQuoteBlocks('a > b\n```\n> code\n```'),[{quote:false,text:'a > b\n```\n> code\n```'}])
})
test('non-quote leading operators, escaped markers and indented examples remain literal',()=>{
  for(const text of ['>not a quote','>= 20','\\> literal marker','    > indented example','threshold > 20','~~~txt\n> literal example\n~~~'])
    assert.deepEqual(userQuoteBlocks(text),[{quote:false,text}])
})
test('reply metadata retains the complete public quote without inventing an author',()=>{
  const text='Fictional detail. '.repeat(100)
  const [message]=toMessages([{role:'user',text:'My answer',row_id:2,display_metadata:{reply_to:{message_id:'proof',text}}}])
  assert.equal(message.replyContext?.text,text.trim())
  assert.equal(message.replyContext?.id,'proof')
  assert.equal(message.author,undefined)
})
