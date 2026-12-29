import {test} from 'node:test'
import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {quoteSubmission,compactQuoteIndices,editQuoteRanges,quoteOrigin} from '../src/shared/quoteProvenance'
import {quoteCandidates,userQuoteBlocks} from '../src/shared/selectionQuotes'
import {toMessages} from '../src/shared/messages'
import {publicRows} from '../src/shared/continuity'
import {withLinks} from '../src/shared/draftLinks'

const source={role:'assistant',text:'Fictional studio: use the darker brass sample.'}
const text='> use the darker brass sample.\n\nMy answer.'
const ranges=quoteCandidates(text).map(({start,end})=>({start,end}))
const sent=(body=text,marked=ranges)=>({role:'user',text:body,id:quoteSubmission(randomUUID(),body,marked)})

test('new app quotes have bounded durable input identity without changing text',()=>{
  const message=sent()
  assert.equal(message.text,text)
  assert.ok(message.id.length<128)
  assert.deepEqual(compactQuoteIndices(message),[0])
  assert.deepEqual(compactQuoteIndices({...message,id:'row:12',quoteSubmission:message.id}),[0])
})
test('new handwritten > is literal even when its words match an earlier message',()=>{
  const message=sent(text,[])
  assert.deepEqual(compactQuoteIndices(message,[source]),[])
  assert.deepEqual(userQuoteBlocks(text,compactQuoteIndices(message,[source])),[{quote:false,text}])
})
test('mixed generated and handwritten quotes, including identical words, remain distinct',()=>{
  const body='> identical\n\nFirst answer\n\n> identical\n\nSecond answer'
  const [first]=quoteCandidates(body)
  const message=sent(body,[first])
  assert.deepEqual(compactQuoteIndices(message),[0])
  const blocks=userQuoteBlocks(body,compactQuoteIndices(message))
  assert.deepEqual(blocks.filter(b=>b.quote).map(b=>b.text),['identical'])
  assert.ok(blocks.some(b=>!b.quote && b.text.includes('> identical')))
})
test('legacy quotes match only earlier public rows supplied from their owning loaded chat',()=>{
  const message={role:'user',text}
  assert.deepEqual(compactQuoteIndices(message,[source]),[0])
  assert.deepEqual(compactQuoteIndices(message,[]),[])
  assert.deepEqual(compactQuoteIndices(message,[{role:'tool',text:source.text}]),[])
  assert.deepEqual(compactQuoteIndices(message,[{role:'assistant',text:'Unrelated sample.'}]),[])
  assert.equal('author' in message,false)
})
test('legacy whole-message shortening is matched conservatively, without inventing identity',()=>{
  const original='Fictional sample '.repeat(100)
  const quote='> '+original.slice(0,999)+'…'
  assert.deepEqual(compactQuoteIndices({text:quote},[{role:'assistant',text:original}]),[0])
  assert.deepEqual(compactQuoteIndices({text:'> not the same…'},[{role:'assistant',text:original}]),[])
})
test('history round trip on a device with no local record retains app and typed policies',()=>{
  for(const marked of [ranges,[]]){
    const message=sent(text,marked)
    const wire={role:'user',content:message.text,row_id:12,display_metadata:{submission_id:message.id}}
    const restored=toMessages(JSON.parse(JSON.stringify([wire])))[0]
    assert.equal(restored.text,text)
    assert.deepEqual(compactQuoteIndices(restored,[source]),marked.length?[0]:[])
    assert.equal(restored.author,undefined)
    assert.equal(restored.replyContext,undefined)
    const cached=publicRows([{...restored,time:1}])[0]
    assert.equal(cached.quoteSubmission,message.id)
    assert.deepEqual(compactQuoteIndices(cached,[source]),marked.length?[0]:[])
  }
})
test('metadata strings, input aliases, missing and merged provenance fail safely',()=>{
  const message=sent()
  for(const row of [{input_id:message.id},{display_metadata:JSON.stringify({submission_id:message.id})}]){
    const restored=toMessages([{role:'user',content:text,...row}])[0]
    assert.deepEqual(compactQuoteIndices(restored),[0])
  }
  const correction=toMessages([{role:'user',text,display_kind:'steer'}])[0]
  assert.deepEqual(compactQuoteIndices(correction,[source]),[])
  assert.equal(quoteOrigin({},{}),undefined)
  assert.deepEqual(compactQuoteIndices({text,quoteSubmission:quoteOrigin({},{submission_id:message.id,submission_ids:[message.id,'other']})},[source]),[])
})
test('corrupt, edited, oversized and unknown provenance never falls back to word matching',()=>{
  const message=sent()
  for(const id of [message.id+'x',message.id.replace('.1.1.','.1.2.'),'hq-q1-invalid',message.id.replace('hq-q1-','hq-q2-')])
    assert.deepEqual(compactQuoteIndices({...message,id},[source]),[])
  assert.deepEqual(compactQuoteIndices({...message,text:text.replace('brass','silver')},[source]),[])
  const body=Array.from({length:65},(_,i)=>'> sample '+i).join('\n\n')
  assert.deepEqual(compactQuoteIndices(sent(body,quoteCandidates(body)),[source]),[])
})
test('surrounding file and link projection does not authorize or lose a valid quote',()=>{
  const linked=withLinks(text,['https://example.com/studio'])
  const prefix=linked.length-text.length
  const message=sent(linked,ranges.map(r=>({start:r.start+prefix,end:r.end+prefix})))
  assert.deepEqual(compactQuoteIndices(message),[0])
  assert.deepEqual(compactQuoteIndices({...message,text:'Memo caption\n'+text+'\n@file:/fictional/sample.txt'}),[0])
})
test('editing ranges retains only untouched app insertion; deletion and redo are literal',()=>{
  assert.deepEqual(editQuoteRanges(text,text+'\nMore',ranges),ranges)
  assert.deepEqual(editQuoteRanges(text,'Intro\n'+text,ranges),ranges.map(r=>({start:r.start+6,end:r.end+6})))
  assert.deepEqual(editQuoteRanges(text,text.replace('brass','silver'),ranges),[])
  const deleted=editQuoteRanges(text,'My answer.',ranges)
  assert.deepEqual(deleted,[])
  assert.deepEqual(editQuoteRanges('My answer.',text,deleted),[])
})
